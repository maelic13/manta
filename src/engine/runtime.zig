//! Controller-owned search workers, immutable jobs, and joined lifecycle.
const std = @import("std");
const chess = @import("../chess/root.zig");
const eval = @import("../eval/root.zig");
const search = @import("../search/root.zig");
const bench = @import("bench.zig");
const options = @import("options.zig");
const syzygy = @import("syzygy.zig");
const time = @import("time.zig");

pub const worker_stack_bytes = 4 * 1024 * 1024;
pub const default_hash_mb: u64 = options.get(.hash).kind.spin.default;
pub const default_threads: u16 = @intCast(options.get(.threads).kind.spin.default);
pub const default_move_overhead_ms: u64 = options.get(.move_overhead).kind.spin.default;
pub const default_syzygy_probe_depth: u16 = options.get(.syzygy_probe_depth).kind.spin.default;
pub const max_syzygy_probe_depth: u16 = options.get(.syzygy_probe_depth).kind.spin.max;
pub const default_multi_pv: u16 = @intCast(options.get(.multi_pv).kind.spin.default);
pub const default_show_wdl: bool = options.get(.uci_show_wdl).kind.check;

pub const GameState = struct {
    position: chess.position.Position,
    states: []chess.position.PositionState,
    moves: []chess.move.Move,

    pub fn initial(allocator: std.mem.Allocator) !GameState {
        const states = try allocator.alloc(chess.position.PositionState, 1);
        errdefer allocator.free(states);
        const moves = try allocator.alloc(chess.move.Move, 0);
        errdefer allocator.free(moves);
        return .{
            .position = try chess.fen.parse(chess.fen.start_position, &states[0]),
            .states = states,
            .moves = moves,
        };
    }

    pub fn deinit(self: *GameState, allocator: std.mem.Allocator) void {
        allocator.free(self.states);
        allocator.free(self.moves);
        self.* = undefined;
    }
};

pub const HashResource = struct {
    storage: []search.tt.Cluster,
    table: search.tt.Table,

    pub fn init(allocator: std.mem.Allocator, megabytes: u64) !HashResource {
        const bytes = try std.math.mul(u64, megabytes, 1024 * 1024);
        const cluster_count_u64 = @max(bytes / @sizeOf(search.tt.Cluster), 1);
        if (cluster_count_u64 > std.math.maxInt(usize)) return error.OutOfMemory;
        const storage = try allocator.alloc(search.tt.Cluster, @intCast(cluster_count_u64));
        return .{ .storage = storage, .table = search.tt.Table.init(storage) };
    }

    pub fn deinit(self: *HashResource, allocator: std.mem.Allocator) void {
        allocator.free(self.storage);
        self.* = undefined;
    }
};

pub const SearchSpec = struct {
    limits: search.types.Limits,
    root_moves: chess.position.MoveList,
    legal_root_move_count: u16 = 0,
    restricted: bool,
    time_input: ?time.Input,
    received_ns: u64,
    ponder: bool = false,
    /// `go infinite`. The search still ends when nothing is left to search --
    /// a proven mate, or the ply ceiling -- but the result is published only
    /// when the interface asks for it.
    infinite: bool = false,
    /// Root non-king material sum frozen at `go` receipt for optional WDL output.
    wdl_material: u16 = 0,
};
pub const SearchResult = search.types.Result;

pub const RootMoveProgress = struct {
    depth: u16,
    chess_move: chess.move.Move,
    number: u16,
    nodes: u64,
    observed_ns: u64,
};

pub const IterationProgress = struct {
    completed: search.types.CompletedIteration,
    tablebase_hits: u64,
    observed_ns: u64,
    /// Work of every searching thread at the moment this iteration completed.
    /// `completed.nodes` stays worker zero's own count, which the search and
    /// the clock policy reason about; this is what the interface is shown.
    aggregate_nodes: u64,
};

pub const SearchProgress = union(enum) {
    root_move: RootMoveProgress,
    iteration: IterationProgress,
};

/// One completed bench position, on its way from the worker to the presenter.
pub const BenchProgress = struct {
    index: u16 = 0,
    record: bench.PositionRecord = .{},
};

/// Bounded worker-to-controller bench progress. Unlike `ProgressSlot` this one
/// never coalesces: a bench line is a running report of distinct positions
/// rather than a superseding sample of one search, so dropping an entry would
/// lose a row of the report. The corpus is a fixed size and one pass fills the
/// queue at most once, so `offer` cannot fail in practice; it still reports
/// failure rather than overwriting.
pub const BenchProgressQueue = struct {
    mutex: std.Io.Mutex = .init,
    entries: [bench.position_count]BenchProgress = @splat(.{}),
    count: usize = 0,

    pub fn offer(self: *BenchProgressQueue, io: std.Io, entry: BenchProgress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.count == self.entries.len) return false;
        const needs_wake = self.count == 0;
        self.entries[self.count] = entry;
        self.count += 1;
        return needs_wake;
    }

    /// Moves every queued entry to the caller and empties the queue.
    pub fn take(self: *BenchProgressQueue, io: std.Io, out: []BenchProgress) usize {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const taken = @min(out.len, self.count);
        @memcpy(out[0..taken], self.entries[0..taken]);
        const remaining = self.count - taken;
        if (remaining != 0)
            std.mem.copyForwards(BenchProgress, self.entries[0..remaining], self.entries[taken..self.count]);
        self.count = remaining;
        return taken;
    }
};

/// Bounded worker-to-controller search information. Search completion has its
/// separate non-droppable event and is never stored here.
///
/// The two kinds are kept apart because they have different lifetimes. A root
/// move is a superseding sample: one slot, last writer wins. A completed
/// iteration carries the depth's score and principal variation, and a later
/// root move must never overwrite it before the controller drains it, so
/// iterations queue in arrival order. Several shallow depths can finish between
/// two controller wakes; if more than the ring holds arrive, the oldest is
/// dropped so the newest result always survives.
pub const ProgressSlot = struct {
    pub const iteration_capacity = 16;

    mutex: std.Io.Mutex = .init,
    root_move: ?RootMoveProgress = null,
    // SAFETY: only the `iteration_count` ring positions starting at
    // `iteration_head` are read, and `offer` writes each before it is counted.
    iterations: [iteration_capacity]IterationProgress = undefined,
    /// Optional larger ring pre-allocated in `start` when `MultiPV > 1` so
    /// multi-line depths do not drop earlier lines before the controller drains.
    extra_iterations: ?[]IterationProgress = null,
    iteration_head: usize = 0,
    iteration_count: usize = 0,

    fn iterationBuffer(self: *ProgressSlot) []IterationProgress {
        return self.extra_iterations orelse &self.iterations;
    }

    /// Returns true only on the empty-to-non-empty transition across both
    /// kinds, so one wake permit covers everything queued until the next
    /// complete drain.
    pub fn offer(self: *ProgressSlot, io: std.Io, progress: SearchProgress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const needs_wake = self.root_move == null and self.iteration_count == 0;
        switch (progress) {
            .root_move => |root_move| self.root_move = root_move,
            .iteration => |iteration| {
                const ring = self.iterationBuffer();
                if (self.iteration_count == ring.len) {
                    self.iteration_head = (self.iteration_head + 1) % ring.len;
                    self.iteration_count -= 1;
                }
                ring[(self.iteration_head + self.iteration_count) % ring.len] = iteration;
                self.iteration_count += 1;
            },
        }
        return needs_wake;
    }

    /// Completed iterations first, oldest first, then the latest root move.
    /// A caller drains until this returns null.
    pub fn take(self: *ProgressSlot, io: std.Io) ?SearchProgress {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.iteration_count != 0) {
            const ring = self.iterationBuffer();
            const iteration = ring[self.iteration_head];
            self.iteration_head = (self.iteration_head + 1) % ring.len;
            self.iteration_count -= 1;
            return .{ .iteration = iteration };
        }
        const root_move = self.root_move orelse return null;
        self.root_move = null;
        return .{ .root_move = root_move };
    }
};

pub const Job = union(enum) {
    normal: SearchSpec,
    perft: u16,
    bench: bench.Spec,
};

pub const Completion = union(enum) {
    normal: search.types.Result,
    perft: chess.perft.Divide,
    perft_failed,
    bench: bench.Report,
};

pub const Finished = struct {
    job: Job,
    completion: Completion,
    time_telemetry: ?time.Telemetry,
};

pub const WorkerState = struct {
    search: search.types.ThreadState = search.types.ThreadState.init(),
    /// Worker-owned evaluator state (`8,192`-entry `1.0 MiB` `align(64)` heap
    /// pawn table initialized once in worker setup; zero per-node allocation).
    eval_state: eval.hce.Hce.State = .{},
    /// A mirror of `search.nodes` that other threads may read. The search
    /// counts nodes in an ordinary field on its own hot path; this copy is
    /// refreshed while the search polls, so the controller can report the work
    /// of every thread while they are still running. It lags by at most one
    /// poll interval, which is a display detail, never search evidence.
    published_nodes: std.atomic.Value(u64) = .init(0),
    // SAFETY: perft initializes a state slot before each transition reads it;
    // ordinary search never accesses this array.
    perft_states: [chess.types.max_ply]chess.position.PositionState = undefined,
};

const Helper = struct {
    index: usize,
    worker: WorkerState = .{},
    heuristics: search.ordering.State = .{},
    wake: std.Io.Semaphore = .{},
    shutdown: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
};

pub const Active = struct {
    epoch: u64,
    io: std.Io,
    cancel_epoch: *const std.atomic.Value(u64),
    ponderhit_epoch: *const std.atomic.Value(u64),
    ponderhit_received_ns: *const std.atomic.Value(u64),
    table: *search.tt.Table,
    bench_storage: ?[]search.tt.Cluster = null,
    bench_table: ?search.tt.Table = null,
    heuristics: *search.ordering.State,
    /// Borrowed for the lifetime of this search. Replacement is confined to
    /// the no-active-search path, so probing needs no synchronization.
    tablebase: *syzygy.Handle,
    move_overhead_ms: u64,
    search_params: search.params.Values,
    time_params: time.Params,
    job: Job,
    position: chess.position.Position,
    root_states: []chess.position.PositionState,
    worker: *WorkerState,
    helper_positions: []chess.position.Position,
    helper_root_states: []chess.position.PositionState,
    helper_count: usize,
    /// Pre-allocated per-worker MultiPV scratch (`(helper_count + 1) * stride`)
    /// when `MultiPV > 1`, keeping search execution allocation-free.
    multi_pv_storage: ?[]search.types.MultiPvLine = null,
    multi_pv_stride: usize = 0,
    /// Controller-owned helper storage, borrowed for this search so worker
    /// zero can total the published node counts when it publishes a line.
    helpers: []Helper = &.{},
    helper_stop: std.atomic.Value(bool) = .init(false),
    /// Helpers publish only a bounded count of completed ordinary root
    /// instability events. No move, score, PV or result crosses this boundary.
    helper_instability_events: std.atomic.Value(u64) = .init(0),
    remaining_workers: std.atomic.Value(usize),
    aggregate_nodes: std.atomic.Value(u64) = .init(0),
    controller_wake: *std.Io.Semaphore,
    progress: ProgressSlot = .{},
    bench_progress: BenchProgressQueue = .{},
    /// Set once the presenter has emitted the blank line that opens a streamed
    /// bench report, so the summary block does not repeat it.
    bench_header_published: bool = false,
    last_published_iteration_nodes: ?u64 = null,
    /// Set once a finished search that must not publish yet -- a ponder
    /// without its `ponderhit`, or `go infinite` without its `stop` -- has
    /// emitted its final information line.
    completion_waiting: bool = false,
    /// Controller-owned storage keeps this event alive until every persistent
    /// worker has returned from its completion signal.
    done: *std.Io.Event,
    completion: Completion = .perft_failed,
    /// Final worker-zero timing snapshot; absent in production/default builds.
    time_telemetry: ?time.Telemetry = null,
};

pub const Controller = struct {
    allocator: std.mem.Allocator,
    game: GameState,
    hash: HashResource,
    ordering: search.ordering.State = .{},
    worker: *WorkerState,
    helpers: []Helper,
    /// Tablebase handle. It follows the same resource-generation rule as the
    /// transposition table: replaced only while no search is active, because
    /// Fathom's initialization is not thread safe.
    tablebase: syzygy.Handle = .{},
    hash_mb: u64 = default_hash_mb,
    threads: u16 = default_threads,
    move_overhead_ms: u64 = default_move_overhead_ms,
    ponder_enabled: bool = options.get(.ponder).kind.check,
    search_params: search.params.Values = .{},
    time_params: time.Params = .{},
    syzygy_probe_depth: u16 = default_syzygy_probe_depth,
    syzygy_probe_limit: u8 = search.tablebase.max_probe_limit,
    syzygy_fifty_move_rule: bool = true,
    multi_pv: u16 = default_multi_pv,
    show_wdl: bool = default_show_wdl,
    next_epoch: u64 = 1,
    fail_next_hash_allocation: bool = false,
    fail_next_thread_allocation: bool = false,
    active: ?Active = null,
    /// Stable across active-search replacement. A completion event embedded in
    /// `Active` can be freed by the waiting controller while the last worker is
    /// still returning from `Event.set`.
    completion_done: std.Io.Event = .unset,
    worker_io: ?std.Io = null,
    worker_wake: std.Io.Semaphore = .{},
    worker_shutdown: std.atomic.Value(bool) = .init(false),
    worker_thread: ?std.Thread = null,

    pub fn init(allocator: std.mem.Allocator) !Controller {
        var game = try GameState.initial(allocator);
        errdefer game.deinit(allocator);
        const worker = try allocator.create(WorkerState);
        errdefer allocator.destroy(worker);
        worker.* = .{};
        try worker.eval_state.initHeap(allocator);
        errdefer worker.eval_state.deinit(allocator);
        const helpers = try allocator.alloc(Helper, 0);
        errdefer allocator.free(helpers);
        return .{
            .allocator = allocator,
            .game = game,
            .hash = try HashResource.init(allocator, default_hash_mb),
            .worker = worker,
            .helpers = helpers,
        };
    }

    pub fn deinit(self: *Controller) void {
        std.debug.assert(self.active == null);
        self.stopWorker();
        self.game.deinit(self.allocator);
        self.hash.deinit(self.allocator);
        self.tablebase.deinit();
        self.worker.eval_state.deinit(self.allocator);
        self.allocator.destroy(self.worker);
        for (self.helpers) |*helper| helper.worker.eval_state.deinit(self.allocator);
        self.allocator.free(self.helpers);
    }

    pub fn startWorker(self: *Controller, io: std.Io) !void {
        std.debug.assert(self.worker_thread == null);
        self.worker_io = io;
        self.worker_shutdown.store(false, .release);
        self.worker_thread = std.Thread.spawn(
            .{ .stack_size = worker_stack_bytes },
            workerLoop,
            .{self},
        ) catch |err| {
            self.worker_io = null;
            return err;
        };
    }

    fn stopWorker(self: *Controller) void {
        self.stopHelpers(self.helpers);
        const thread = self.worker_thread orelse return;
        const io = self.worker_io.?;
        self.worker_shutdown.store(true, .release);
        self.worker_wake.post(io);
        thread.join();
        self.worker_thread = null;
        self.worker_io = null;
    }

    pub fn resizeThreads(self: *Controller, count: u16) !void {
        std.debug.assert(self.active == null);
        std.debug.assert(self.worker_io != null);
        std.debug.assert(count >= 1);
        if (count == self.threads) return;
        if (self.fail_next_thread_allocation) {
            self.fail_next_thread_allocation = false;
            return error.OutOfMemory;
        }

        const helper_count: usize = @as(usize, count) - 1;
        const replacement = try self.allocator.alloc(Helper, helper_count);
        var initialized: usize = 0;
        errdefer {
            self.stopHelpers(replacement[0..initialized]);
            for (replacement[0..initialized]) |*helper| helper.worker.eval_state.deinit(self.allocator);
            self.allocator.free(replacement);
        }
        for (replacement, 0..) |*helper, index| {
            helper.* = .{ .index = index };
            try helper.worker.eval_state.initHeap(self.allocator);
            errdefer helper.worker.eval_state.deinit(self.allocator);
            helper.thread = try std.Thread.spawn(
                .{ .stack_size = worker_stack_bytes },
                helperLoop,
                .{ self, helper },
            );
            initialized += 1;
        }

        const previous = self.helpers;
        self.helpers = replacement;
        self.threads = count;
        self.stopHelpers(previous);
        for (previous) |*helper| helper.worker.eval_state.deinit(self.allocator);
        self.allocator.free(previous);
    }

    pub fn clearSearchState(self: *Controller) void {
        self.ordering.clear();
        self.worker.eval_state.clear();
        for (self.helpers) |*helper| {
            helper.heuristics.clear();
            helper.worker.eval_state.clear();
        }
    }

    fn stopHelpers(self: *Controller, helpers: []Helper) void {
        const io = self.worker_io orelse return;
        for (helpers) |*helper| {
            helper.shutdown.store(true, .release);
            helper.wake.post(io);
        }
        for (helpers) |*helper| {
            if (helper.thread) |thread| thread.join();
            helper.thread = null;
        }
    }
};

pub fn start(
    controller: *Controller,
    io: std.Io,
    cancel_epoch: *const std.atomic.Value(u64),
    ponderhit_epoch: *const std.atomic.Value(u64),
    ponderhit_received_ns: *const std.atomic.Value(u64),
    controller_wake: *std.Io.Semaphore,
    job: Job,
) !u64 {
    std.debug.assert(controller.active == null);
    std.debug.assert(controller.worker_thread != null);
    controller.completion_done.reset();
    const context = repetitionContext(&controller.game);
    const states = try controller.allocator.alloc(chess.position.PositionState, context.len);
    errdefer controller.allocator.free(states);
    const helper_count = switch (job) {
        .normal => controller.helpers.len,
        .perft, .bench => 0,
    };
    const helper_positions = try controller.allocator.alloc(chess.position.Position, helper_count);
    errdefer controller.allocator.free(helper_positions);
    const helper_state_count = try std.math.mul(usize, context.len, helper_count);
    const helper_states = try controller.allocator.alloc(chess.position.PositionState, helper_state_count);
    errdefer controller.allocator.free(helper_states);
    const bench_storage = switch (job) {
        .bench => try controller.allocator.alloc(
            search.tt.Cluster,
            bench.hash_bytes / @sizeOf(search.tt.Cluster),
        ),
        .normal, .perft => null,
    };
    errdefer if (bench_storage) |storage| controller.allocator.free(storage);
    const multi_pv_stride: usize = if (job == .normal and controller.multi_pv > 1)
        controller.multi_pv
    else
        0;
    const multi_pv_storage = if (multi_pv_stride != 0)
        try controller.allocator.alloc(
            search.types.MultiPvLine,
            try std.math.mul(usize, helper_count + 1, multi_pv_stride),
        )
    else
        null;
    errdefer if (multi_pv_storage) |storage| controller.allocator.free(storage);
    const extra_iterations = if (multi_pv_stride != 0)
        try controller.allocator.alloc(
            IterationProgress,
            @max(ProgressSlot.iteration_capacity, multi_pv_stride * 4),
        )
    else
        null;
    errdefer if (extra_iterations) |extra| controller.allocator.free(extra);
    @memcpy(states, context);
    for (states, 0..) |*item, index| item.previous = if (index == 0) null else &states[index - 1];
    var position = controller.game.position;
    position.current = &states[states.len - 1];
    for (helper_positions, 0..) |*helper_position, index| {
        const helper_context = helper_states[index * context.len ..][0..context.len];
        @memcpy(helper_context, context);
        for (helper_context, 0..) |*item, state_index|
            item.previous = if (state_index == 0) null else &helper_context[state_index - 1];
        helper_position.* = controller.game.position;
        helper_position.current = &helper_context[helper_context.len - 1];
    }
    const epoch = controller.next_epoch;
    controller.next_epoch +%= 1;
    if (controller.next_epoch == 0) controller.next_epoch = 1;
    controller.active = .{
        .epoch = epoch,
        .io = io,
        .cancel_epoch = cancel_epoch,
        .ponderhit_epoch = ponderhit_epoch,
        .ponderhit_received_ns = ponderhit_received_ns,
        .table = &controller.hash.table,
        .bench_storage = bench_storage,
        .heuristics = &controller.ordering,
        .tablebase = &controller.tablebase,
        .move_overhead_ms = controller.move_overhead_ms,
        .search_params = controller.search_params,
        .time_params = controller.time_params,
        .job = job,
        .position = position,
        .root_states = states,
        .worker = controller.worker,
        .helper_positions = helper_positions,
        .helper_root_states = helper_states,
        .helper_count = helper_count,
        .multi_pv_storage = multi_pv_storage,
        .multi_pv_stride = multi_pv_stride,
        .helpers = controller.helpers[0..helper_count],
        .remaining_workers = .init(helper_count + 1),
        .controller_wake = controller_wake,
        .progress = .{ .extra_iterations = extra_iterations },
        .done = &controller.completion_done,
    };
    if (bench_storage) |storage| {
        controller.active.?.bench_table = search.tt.Table.init(storage);
        controller.active.?.table = &controller.active.?.bench_table.?;
    }
    // The configured probe floor is a controller-owned resource setting, so it
    // is applied here rather than by the pure `go` parser, which has no access
    // to controller state. Bench keeps its own frozen limits untouched.
    if (controller.active.?.job == .normal) {
        controller.active.?.job.normal.limits.multi_pv = controller.multi_pv;
        controller.active.?.job.normal.limits.tablebase_probe_depth = controller.syzygy_probe_depth;
        controller.active.?.job.normal.limits.tablebase_probe_limit = controller.syzygy_probe_limit;
        controller.active.?.job.normal.limits.tablebase_use_rule_fifty = controller.syzygy_fifty_move_rule;
        if (helper_count != 0) controller.active.?.table.nextGeneration();
    }
    // The mirrors still hold the previous search's totals. Clear them before
    // the wakes: a helper refreshes its own only on its first poll, so until
    // then worker zero would add stale work to the depth-1 and depth-2 lines.
    for (controller.helpers[0..helper_count]) |*helper| {
        helper.worker.published_nodes.store(0, .monotonic);
    }
    for (controller.helpers[0..helper_count]) |*helper| helper.wake.post(io);
    controller.worker_wake.post(io);
    return epoch;
}

pub fn cancel(controller: *const Controller, cancel_epoch: *std.atomic.Value(u64)) void {
    if (controller.active) |active| cancel_epoch.store(active.epoch, .release);
}

pub fn finish(controller: *Controller, io: std.Io) Finished {
    const active = &controller.active.?;
    if (!active.done.isSet()) active.done.waitUncancelable(io);
    if (active.job == .normal and active.helper_count != 0) {
        var nodes = active.worker.search.nodes;
        var tablebase_hits = active.worker.search.tablebase_hits;
        var selective_depth = active.worker.search.selective_depth;
        for (controller.helpers[0..active.helper_count]) |*helper| {
            nodes +|= helper.worker.search.nodes;
            tablebase_hits +|= helper.worker.search.tablebase_hits;
            selective_depth = @max(selective_depth, helper.worker.search.selective_depth);
        }
        var result = &active.completion.normal;
        result.nodes = nodes;
        result.tablebase_hits = tablebase_hits;
        result.selective_depth = selective_depth;
        if (result.completed) |*completed| {
            completed.nodes = nodes;
            completed.selective_depth = selective_depth;
        }
    }
    const result = Finished{
        .job = active.job,
        .completion = active.completion,
        .time_telemetry = active.time_telemetry,
    };
    controller.allocator.free(active.root_states);
    controller.allocator.free(active.helper_positions);
    controller.allocator.free(active.helper_root_states);
    if (active.multi_pv_storage) |storage| controller.allocator.free(storage);
    if (active.progress.extra_iterations) |extra| controller.allocator.free(extra);
    if (active.bench_storage) |storage| controller.allocator.free(storage);
    controller.active = null;
    return result;
}

fn workerLoop(controller: *Controller) void {
    const io = controller.worker_io.?;
    while (true) {
        controller.worker_wake.waitUncancelable(io);
        if (controller.worker_shutdown.load(.acquire)) return;
        const active = &controller.active.?;
        runJob(active);
        if (active.helper_count != 0) active.helper_stop.store(true, .release);
        workerFinished(active);
    }
}

fn helperLoop(controller: *Controller, helper: *Helper) void {
    const io = controller.worker_io.?;
    while (true) {
        helper.wake.waitUncancelable(io);
        if (helper.shutdown.load(.acquire)) return;
        const active = &controller.active.?;
        runHelper(active, helper);
        // The last poll can be up to one interval short of the work actually
        // done. Publishing here, before the completion is visible, makes the
        // aggregate exact for every line drawn once `done` is set.
        helper.worker.published_nodes.store(helper.worker.search.nodes, .monotonic);
        workerFinished(active);
    }
}

/// How often a helper refreshes its readable node count. The interval matches
/// the clock poll, so publishing costs one relaxed store per poll.
const node_publish_interval: u16 = time.poll_interval_nodes;

fn workerFinished(active: *Active) void {
    if (active.remaining_workers.fetchSub(1, .acq_rel) == 1) {
        // `done` may immediately let the controller release `Active`. Copy
        // every stable dependency before signaling and never dereference
        // `active` afterwards.
        const io = active.io;
        const done = active.done;
        const controller_wake = active.controller_wake;
        done.set(io);
        controller_wake.post(io);
    }
}

fn runJob(active: *Active) void {
    switch (active.job) {
        .normal => |spec| {
            const Clock = struct {
                io: std.Io,
                pub fn nowNs(self: *@This()) u64 {
                    return monotonicNs(self.io);
                }
            };
            var clock = Clock{ .io = active.io };
            const maybe_budget = if (spec.time_input) |input_value|
                // Keep Manta's simple Phase-4 allocation, but give ordinary
                // clocks a separate scheduling/publication reserve. Using the
                // configured Move Overhead for both reserves matches the UCI
                // operator's latency choice without adding a hidden constant.
                time.budgetWithParams(
                    input_value,
                    active.move_overhead_ms,
                    active.move_overhead_ms,
                    active.time_params,
                )
            else
                null;
            const integrated_budget = if (spec.time_input) |input_value| switch (input_value) {
                .clock => maybe_budget,
                .movetime_ms => null,
            } else null;
            const timing = time.Control(Clock, false, true){
                .clock = &clock,
                .cancel_epoch = active.cancel_epoch,
                .ponderhit_epoch = active.ponderhit_epoch,
                .ponderhit_received_ns = active.ponderhit_received_ns,
                .epoch = active.epoch,
                .pondering = spec.ponder,
                .received_ns = spec.received_ns,
                .initial_budget = maybe_budget,
                .integrated_budget = integrated_budget,
                .params = active.time_params,
                .legal_root_move_count = spec.legal_root_move_count,
                .on_game_clock = spec.time_input != null and spec.time_input.? == .clock,
                .soft_deadline_ns = if (maybe_budget) |budget_value|
                    time.deadline(spec.received_ns, budget_value.optimum_ms)
                else
                    null,
                .hard_deadline_ns = if (maybe_budget) |budget_value|
                    time.deadline(spec.received_ns, budget_value.maximum_ms)
                else
                    null,
            };
            const main_multi_pv = if (active.multi_pv_storage) |storage|
                storage[0..active.multi_pv_stride]
            else
                null;
            if (active.helper_count == 0) {
                const Control = SearchControl(Clock, false, true);
                var control = Control{ .active = active, .timing = timing };
                const result = executeSearch(
                    active,
                    spec,
                    &active.position,
                    active.worker,
                    active.heuristics,
                    &control,
                    if (main_multi_pv != null) .{ .multi_pv_lines = main_multi_pv } else null,
                );
                control.timing.finish(result.termination, .{});
                active.time_telemetry = control.timing.telemetry();
                active.completion = .{ .normal = result };
            } else {
                const Control = SmpMainControl(Clock, false, true);
                var control = Control{
                    .main = .{ .active = active, .timing = timing },
                    .node_limit = spec.limits.nodes,
                };
                const result = executeSearch(
                    active,
                    spec,
                    &active.position,
                    active.worker,
                    active.heuristics,
                    &control,
                    .{
                        .advance_table_generation = false,
                        .multi_pv_lines = main_multi_pv,
                    },
                );
                const final_smp: time.SmpEvidence = .{
                    .helper_instability_events = active.helper_instability_events.swap(0, .acq_rel),
                    .helper_count = @intCast(active.helper_count),
                };
                control.main.timing.finish(result.termination, final_smp);
                active.time_telemetry = control.main.timing.telemetry();
                active.completion = .{ .normal = result };
            }
        },
        .perft => |depth| {
            const Cancel = struct {
                cancel_epoch: *const std.atomic.Value(u64),
                epoch: u64,
                pub fn shouldStop(self: *@This()) bool {
                    return self.cancel_epoch.load(.acquire) == self.epoch;
                }
            };
            var control = Cancel{ .cancel_epoch = active.cancel_epoch, .epoch = active.epoch };
            const result = chess.perft.divideControlled(
                &active.position,
                depth,
                &active.worker.perft_states,
                &control,
            ) catch {
                active.completion = .perft_failed;
                return;
            };
            active.completion = .{ .perft = result };
        },
        .bench => |spec| runBench(active, spec),
    }
}

fn runHelper(active: *Active, helper: *Helper) void {
    const spec = active.job.normal;
    const Clock = struct {
        io: std.Io,
        pub fn nowNs(self: *@This()) u64 {
            return monotonicNs(self.io);
        }
    };
    var clock = Clock{ .io = active.io };
    const maybe_budget = if (spec.time_input) |input_value|
        time.budgetWithParams(
            input_value,
            active.move_overhead_ms,
            active.move_overhead_ms,
            active.time_params,
        )
    else
        null;
    const integrated_budget = if (spec.time_input) |input_value| switch (input_value) {
        .clock => maybe_budget,
        .movetime_ms => null,
    } else null;
    const Control = HelperSearchControl(Clock, false, true);
    var control = Control{
        .active = active,
        .node_limit = spec.limits.nodes,
        .worker = &helper.worker,
        .timing = .{
            .clock = &clock,
            .cancel_epoch = active.cancel_epoch,
            .ponderhit_epoch = active.ponderhit_epoch,
            .ponderhit_received_ns = active.ponderhit_received_ns,
            .epoch = active.epoch,
            .pondering = spec.ponder,
            .received_ns = spec.received_ns,
            .initial_budget = maybe_budget,
            .integrated_budget = integrated_budget,
            .params = active.time_params,
            .legal_root_move_count = spec.legal_root_move_count,
            .on_game_clock = spec.time_input != null and spec.time_input.? == .clock,
            .soft_deadline_ns = if (maybe_budget) |budget_value|
                time.deadline(spec.received_ns, budget_value.optimum_ms)
            else
                null,
            .hard_deadline_ns = if (maybe_budget) |budget_value|
                time.deadline(spec.received_ns, budget_value.maximum_ms)
            else
                null,
        },
    };
    const helper_multi_pv = if (active.multi_pv_storage) |storage|
        storage[(helper.index + 1) * active.multi_pv_stride ..][0..active.multi_pv_stride]
    else
        null;
    _ = executeSearch(
        active,
        spec,
        &active.helper_positions[helper.index],
        &helper.worker,
        &helper.heuristics,
        &control,
        .{
            .start_depth = 2 + @as(u16, @intCast(helper.index % 2)),
            .advance_table_generation = false,
            .multi_pv_lines = helper_multi_pv,
        },
    );
}

fn executeSearch(
    active: *Active,
    spec: SearchSpec,
    position: *chess.position.Position,
    worker: *WorkerState,
    heuristics: *search.ordering.State,
    control: anytype,
    execution: ?search.baseline.WorkerExecution,
) search.types.Result {
    var evaluator: eval.hce.Hce = .{};
    var sink: eval.trace.Disabled = .{};
    const Binding = eval.contract.Binding(eval.hce.Hce, eval.trace.Disabled);
    const binding = Binding{ .evaluator = &evaluator, .state = &worker.eval_state, .sink = &sink };
    var observer: search.diagnostics.Disabled = .{};
    const features: search.types.Features = .{};
    if (execution) |worker_execution| return search.baseline.runRestrictedWorkerWithTablebaseAndParams(
        features,
        position,
        binding,
        spec.limits,
        control,
        &worker.search,
        active.table,
        heuristics,
        &observer,
        if (spec.restricted) spec.root_moves.slice() else null,
        active.tablebase,
        active.search_params,
        worker_execution,
    );
    return search.baseline.runRestrictedWithTablebaseAndParams(
        features,
        position,
        binding,
        spec.limits,
        control,
        &worker.search,
        active.table,
        heuristics,
        &observer,
        if (spec.restricted) spec.root_moves.slice() else null,
        active.tablebase,
        active.search_params,
    );
}

fn SearchControl(
    comptime Clock: type,
    comptime root_confidence_time: bool,
    comptime integrated_time: bool,
) type {
    return struct {
        active: *Active,
        timing: time.Control(Clock, root_confidence_time, integrated_time),

        pub inline fn shouldStop(self: *@This()) bool {
            return self.timing.shouldStop();
        }

        pub inline fn shouldStopAfterIteration(
            self: *@This(),
            completed: search.types.CompletedIteration,
        ) bool {
            return self.timing.shouldStopAfterIteration(completed, .{});
        }

        pub inline fn terminationReason(self: *const @This()) search.types.Termination {
            return self.timing.terminationReason();
        }

        /// Exact receipt-to-hit interval available to the later integrated
        /// time policy. It is observational in Step 6.0.4.
        pub inline fn ponderCreditNs(self: *const @This()) ?u64 {
            return self.timing.ponderCreditNs();
        }

        pub fn rootMove(
            self: *@This(),
            depth: u16,
            chess_move: chess.move.Move,
            number: usize,
            nodes: u64,
        ) void {
            self.publish(.{ .root_move = .{
                .depth = depth,
                .chess_move = chess_move,
                .number = @intCast(number),
                .nodes = nodes,
                .observed_ns = monotonicNs(self.active.io),
            } });
        }

        pub fn completedIteration(
            self: *@This(),
            completed: search.types.CompletedIteration,
        ) void {
            self.publish(.{ .iteration = .{
                .completed = completed,
                .tablebase_hits = self.active.worker.search.tablebase_hits,
                .observed_ns = monotonicNs(self.active.io),
                .aggregate_nodes = aggregateNodes(self.active),
            } });
        }

        fn publish(self: *@This(), progress: SearchProgress) void {
            if (self.active.progress.offer(self.active.io, progress))
                self.active.controller_wake.post(self.active.io);
        }
    };
}

fn SmpMainControl(
    comptime Clock: type,
    comptime root_confidence_time: bool,
    comptime integrated_time: bool,
) type {
    return struct {
        main: SearchControl(Clock, root_confidence_time, integrated_time),
        node_limit: ?u64,

        pub inline fn shouldStop(self: *@This()) bool {
            return self.main.shouldStop();
        }

        pub inline fn shouldStopAfterIteration(
            self: *@This(),
            completed: search.types.CompletedIteration,
        ) bool {
            const events = if (comptime integrated_time)
                self.main.active.helper_instability_events.swap(0, .acq_rel)
            else
                0;
            return self.main.timing.shouldStopAfterIteration(completed, .{
                .helper_instability_events = events,
                .helper_count = @intCast(self.main.active.helper_count),
            });
        }

        pub inline fn terminationReason(self: *const @This()) search.types.Termination {
            return self.main.terminationReason();
        }

        pub inline fn ponderCreditNs(self: *const @This()) ?u64 {
            return self.main.ponderCreditNs();
        }

        pub inline fn claimNode(self: *@This()) bool {
            return claimAggregateNode(self.main.active, self.node_limit);
        }

        pub fn rootMove(
            self: *@This(),
            depth: u16,
            chess_move: chess.move.Move,
            number: usize,
            nodes: u64,
        ) void {
            self.main.rootMove(depth, chess_move, number, nodes);
        }

        pub fn completedIteration(
            self: *@This(),
            completed: search.types.CompletedIteration,
        ) void {
            self.main.completedIteration(completed);
        }
    };
}

fn HelperSearchControl(
    comptime Clock: type,
    comptime root_confidence_time: bool,
    comptime integrated_time: bool,
) type {
    return struct {
        active: *Active,
        node_limit: ?u64,
        timing: time.Control(Clock, root_confidence_time, integrated_time),
        worker: *WorkerState,
        publish_countdown: u16 = 0,

        pub inline fn shouldStop(self: *@This()) bool {
            // Refresh the readable copy of this helper's work while polling.
            // One relaxed store per interval keeps the hot path's ordinary
            // counter untouched and lets worker zero report every thread.
            if (self.publish_countdown == 0) {
                self.worker.published_nodes.store(self.worker.search.nodes, .monotonic);
                self.publish_countdown = node_publish_interval;
            } else {
                self.publish_countdown -= 1;
            }
            return self.active.helper_stop.load(.acquire) or self.timing.shouldStop();
        }

        pub inline fn terminationReason(self: *const @This()) search.types.Termination {
            if (self.active.helper_stop.load(.acquire)) return .stopped;
            return self.timing.terminationReason();
        }

        pub fn completedIteration(
            self: *@This(),
            completed: search.types.CompletedIteration,
        ) void {
            if (comptime integrated_time) {
                if (completed.multi_pv == 1 and time.rootInstability(completed))
                    _ = self.active.helper_instability_events.fetchAdd(1, .monotonic);
            }
        }

        pub inline fn claimNode(self: *@This()) bool {
            return claimAggregateNode(self.active, self.node_limit);
        }
    };
}

/// Worker zero's own count plus the last published count of every helper.
/// Helpers refresh theirs while they poll, so during a search this trails
/// their true totals by at most one poll interval and never runs ahead of work
/// actually done. Once `done` is set every helper has published its final
/// count, so the total is then exact.
pub fn aggregateNodes(active: *const Active) u64 {
    var total = active.worker.search.nodes;
    for (active.helpers) |*helper| total +|= helper.worker.published_nodes.load(.monotonic);
    return total;
}

fn claimAggregateNode(active: *Active, limit: ?u64) bool {
    const cap = limit orelse return true;
    var current = active.aggregate_nodes.load(.monotonic);
    while (current < cap) {
        if (active.aggregate_nodes.cmpxchgWeak(current, current + 1, .monotonic, .monotonic)) |observed| {
            current = observed;
        } else {
            return true;
        }
    }
    return false;
}

fn runBench(active: *Active, spec: bench.Spec) void {
    const Clock = struct {
        io: std.Io,

        pub fn nowNs(self: *@This()) u64 {
            return monotonicNs(self.io);
        }
    };
    const Control = struct {
        cancel_epoch: *const std.atomic.Value(u64),
        epoch: u64,
        active: *Active,
        stream: bool,

        pub fn shouldStop(self: *@This()) bool {
            return self.cancel_epoch.load(.acquire) == self.epoch;
        }

        /// Per-position feedback while the corpus runs. Only the single-pass
        /// report has per-position lines, so a repeats run streams nothing and
        /// its output is unchanged.
        pub fn benchPosition(self: *@This(), index: usize, record: bench.PositionRecord) void {
            if (!self.stream) return;
            if (self.active.bench_progress.offer(self.active.io, .{
                .index = @intCast(index),
                .record = record,
            })) self.active.controller_wake.post(self.active.io);
        }
    };

    var clock = Clock{ .io = active.io };
    var control = Control{
        .cancel_epoch = active.cancel_epoch,
        .epoch = active.epoch,
        .active = active,
        .stream = spec.repeats == 1,
    };
    active.completion = .{ .bench = bench.runWithEvalState(
        spec,
        &clock,
        &control,
        &active.worker.search,
        active.table,
        active.heuristics,
        &active.worker.eval_state,
    ) };
}

fn repetitionContext(game: *const GameState) []const chess.position.PositionState {
    const current_index = game.states.len - 1;
    const reversible = @min(@as(usize, game.position.current.rule50), current_index);
    return game.states[current_index - reversible ..];
}

fn monotonicNs(io: std.Io) u64 {
    const value = std.Io.Clock.awake.now(io).nanoseconds;
    if (value <= 0) return 0;
    return @intCast(@min(value, std.math.maxInt(u64)));
}

fn testIteration(depth: u16) IterationProgress {
    return .{
        .completed = .{
            .depth = depth,
            .selective_depth = depth,
            .nodes = depth,
            .evidence = .{ .value = @import("../score.zig").Score.zero, .bound = .exact, .provenance = .full_search },
            .pv = search.types.PrincipalVariation.init(),
            .root_confidence = .{},
        },
        .tablebase_hits = 0,
        .observed_ns = depth,
        .aggregate_nodes = depth,
    };
}

fn testRootMove(depth: u16, number: u16) SearchProgress {
    return .{ .root_move = .{
        .depth = depth,
        .chess_move = chess.move.Move.normal(.e2, .e4),
        .number = number,
        .nodes = number,
        .observed_ns = number,
    } };
}

test "search progress keeps every completed iteration apart from coalescing root moves" {
    const io = std.testing.io;
    var slot: ProgressSlot = .{};
    try std.testing.expect(slot.take(io) == null);

    // Wake only on the empty-to-non-empty transition across both kinds.
    try std.testing.expect(slot.offer(io, testRootMove(1, 1)));
    try std.testing.expect(!slot.offer(io, .{ .iteration = testIteration(1) }));
    // A later root move replaces the pending one, but never the iteration.
    try std.testing.expect(!slot.offer(io, testRootMove(2, 1)));
    try std.testing.expect(!slot.offer(io, .{ .iteration = testIteration(2) }));
    try std.testing.expect(!slot.offer(io, testRootMove(3, 4)));

    // Iterations first, in arrival order, then only the latest root move.
    try std.testing.expectEqual(@as(u16, 1), slot.take(io).?.iteration.completed.depth);
    try std.testing.expectEqual(@as(u16, 2), slot.take(io).?.iteration.completed.depth);
    const root_move = slot.take(io).?.root_move;
    try std.testing.expectEqual(@as(u16, 3), root_move.depth);
    try std.testing.expectEqual(@as(u16, 4), root_move.number);
    try std.testing.expect(slot.take(io) == null);

    // Draining re-arms the wake: the next offer of either kind posts one.
    try std.testing.expect(slot.offer(io, .{ .iteration = testIteration(3) }));
    try std.testing.expectEqual(@as(u16, 3), slot.take(io).?.iteration.completed.depth);
    try std.testing.expect(slot.offer(io, testRootMove(4, 1)));
    // A partial drain leaves the slot non-empty, so no new wake is due.
    try std.testing.expect(!slot.offer(io, .{ .iteration = testIteration(4) }));
    try std.testing.expectEqual(@as(u16, 4), slot.take(io).?.iteration.completed.depth);
    try std.testing.expect(!slot.offer(io, .{ .iteration = testIteration(5) }));
    try std.testing.expectEqual(@as(u16, 5), slot.take(io).?.iteration.completed.depth);
    try std.testing.expectEqual(@as(u16, 4), slot.take(io).?.root_move.depth);
    try std.testing.expect(slot.take(io) == null);

    // Overflow drops the oldest iterations and always keeps the newest.
    const offered = ProgressSlot.iteration_capacity + 3;
    for (0..offered) |index| {
        _ = slot.offer(io, .{ .iteration = testIteration(@intCast(index + 1)) });
        if (index == 5) _ = slot.offer(io, testRootMove(6, 9));
    }
    for (offered - ProgressSlot.iteration_capacity + 1..offered + 1) |depth| {
        try std.testing.expectEqual(@as(u16, @intCast(depth)), slot.take(io).?.iteration.completed.depth);
    }
    try std.testing.expectEqual(@as(u16, 9), slot.take(io).?.root_move.number);
    try std.testing.expect(slot.take(io) == null);
}
