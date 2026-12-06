//! Bounded asynchronous UCI controller, joined search pool, and sole presenter.
const std = @import("std");
const builtin = @import("builtin");
const manta = @import("manta");
const chess = manta.chess;
const engine = manta.engine;
const search = manta.search;
const score = manta.score;
const protocol = @import("protocol.zig");

const command_capacity = 64;
const output_capacity = 64;
const max_output_bytes = 4096;
const shutdown_flush_ms = 250;
/// A search shorter than this reports no root-move progress: the interface has
/// nothing to do with a move it is told about for a few milliseconds.
const root_move_report_ms = 3000;
/// How long shutdown waits for the controller to observe `quit` before
/// cancelling it. A controller blocked on a full output queue behind an
/// interface that stopped reading would otherwise never return.
const shutdown_controller_ms = 250;
const Runtime = engine.runtime;
const ControllerState = Runtime.Controller;
const GameState = Runtime.GameState;
const HashResource = Runtime.HashResource;
const SearchSpec = Runtime.SearchSpec;
const Job = Runtime.Job;
const options = engine.options;

const Line = struct {
    len: u16 = 0,
    bytes: [max_output_bytes]u8 = @splat(0),

    fn slice(self: *const Line) []const u8 {
        return self.bytes[0..self.len];
    }
};

const OutputEvent = union(enum) {
    startup: *std.Io.Event,
    line: Line,
};

const Shared = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    version: []const u8,
    build_info: []const u8,
    transcript_hooks: bool,
    commands: *std.Io.Queue(protocol.Command),
    output: *std.Io.Queue(OutputEvent),
    controller_wake: std.Io.Semaphore = .{},
    shutdown: *std.Io.Event,
    controller_done: *std.Io.Event,
    presenter_done: *std.Io.Event,
    active_epoch: std.atomic.Value(u64) = .init(0),
    cancel_epoch: std.atomic.Value(u64) = .init(0),
    ponderhit_epoch: std.atomic.Value(u64) = .init(0),
    ponderhit_received_ns: std.atomic.Value(u64) = .init(0),
    fatal: std.atomic.Value(bool) = .init(false),
};

pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    version: []const u8,
    build_info: []const u8,
    transcript_hooks: bool,
) !u8 {
    var state = try ControllerState.init(allocator);
    defer state.deinit();

    var command_storage: [command_capacity]protocol.Command = undefined;
    var output_storage: [output_capacity]OutputEvent = undefined;
    var command_queue = std.Io.Queue(protocol.Command).init(&command_storage);
    var output_queue = std.Io.Queue(OutputEvent).init(&output_storage);
    var shutdown: std.Io.Event = .unset;
    var controller_done: std.Io.Event = .unset;
    var presenter_done: std.Io.Event = .unset;
    var shared: Shared = .{
        .io = io,
        .allocator = allocator,
        .version = version,
        .build_info = build_info,
        .transcript_hooks = transcript_hooks,
        .commands = &command_queue,
        .output = &output_queue,
        .shutdown = &shutdown,
        .controller_done = &controller_done,
        .presenter_done = &presenter_done,
    };
    try state.startWorker(io);

    var presenter_future = try io.concurrent(presenter, .{&shared});
    var startup_flushed: std.Io.Event = .unset;
    try output_queue.putOne(io, .{ .startup = &startup_flushed });
    startup_flushed.waitTimeout(io, timeoutMs(1000)) catch {
        shared.fatal.store(true, .release);
        output_queue.close(io);
        _ = presenter_future.cancel(io) catch |err| switch (err) {
            error.Canceled => {},
        };
        return 1;
    };

    var controller_future = try io.concurrent(controller, .{ &shared, &state });
    var input_future = try io.concurrent(input, .{&shared});
    shutdown.wait(io) catch |err| switch (err) {
        error.Canceled => return err,
    };

    command_queue.close(io);
    // A fatal input/output shutdown can close the queue without enqueuing a
    // final command. Wake the event-driven controller so it observes Closed.
    shared.controller_wake.post(io);
    _ = input_future.cancel(io) catch |err| switch (err) {
        error.Canceled => {},
    };
    // Mirror the presenter below: the controller gets a bounded interval to
    // finish, then is cancelled. Its own defer still cancels and joins any
    // active search uncancelably before it returns.
    const controller_result = if (waitDone(io, &controller_done, shutdown_controller_ms))
        controller_future.await(io)
    else
        controller_future.cancel(io);
    _ = controller_result catch |err| switch (err) {
        error.Canceled => {},
        else => shared.fatal.store(true, .release),
    };
    output_queue.close(io);

    presenter_done.waitTimeout(io, timeoutMs(shutdown_flush_ms)) catch {
        _ = presenter_future.cancel(io) catch |err| switch (err) {
            error.Canceled => {},
        };
        return if (shared.fatal.load(.acquire)) 1 else 0;
    };
    _ = presenter_future.await(io) catch |err| switch (err) {
        error.Canceled => {},
    };
    return if (shared.fatal.load(.acquire)) 1 else 0;
}

fn input(shared: *Shared) std.Io.Cancelable!void {
    var read_buffer: [protocol.max_input_bytes + 2]u8 = undefined;
    var stdin_file = streamingFile(std.Io.File.stdin()) catch return fatalInput(shared);
    var file_reader = stdin_file.readerStreaming(shared.io, &read_buffer);
    const reader = &file_reader.interface;

    while (true) {
        const maybe_line = reader.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = reader.discardDelimiterInclusive('\n') catch |discard_err| switch (discard_err) {
                    error.EndOfStream => {},
                    else => return fatalInput(shared),
                };
                if (!try queueCommand(shared, protocol.oversizedCommand())) return;
                continue;
            },
            error.ReadFailed => return fatalInput(shared),
        };
        const raw_line = maybe_line orelse {
            try queueQuit(shared);
            return;
        };
        const line = if (std.mem.endsWith(u8, raw_line, "\r")) raw_line[0 .. raw_line.len - 1] else raw_line;
        if (line.len > protocol.max_input_bytes) {
            if (!try queueCommand(shared, protocol.oversizedCommand())) return;
            continue;
        }
        var command = protocol.parse(line, shared.transcript_hooks) orelse continue;
        const trimmed = std.mem.trim(u8, line, " \t");
        command.raw = shared.allocator.dupe(u8, trimmed) catch return fatalInput(shared);
        command.received_ns = monotonicNs(shared.io);
        if (command.tag == .stop or command.tag == .quit or command.tag == .ponderhit) {
            command.target_epoch = shared.active_epoch.load(.acquire);
        }
        if (command.tag == .stop or command.tag == .quit)
            urgentCancelEpoch(shared, command.target_epoch);
        if (command.tag == .ponderhit)
            urgentPonderHitEpoch(shared, command.target_epoch, command.received_ns);
        if (!try queueCommand(shared, command)) {
            shared.allocator.free(command.raw.?);
            return;
        }
        if (command.tag == .quit) {
            shared.shutdown.set(shared.io);
            return;
        }
    }
}

const StreamModeError = error{StreamModeQueryFailed};

/// Standard input and output are consumed and produced as streams. On Windows,
/// Zig 0.16 cannot infer whether an inherited handle was opened for synchronous
/// or asynchronous I/O: `File.stdin()` and `File.stdout()` unconditionally
/// report synchronous. Match the real file object mode so the threaded reader
/// and writer select the compatible `NtReadFile` / `NtWriteFile` path. On the
/// synchronous path the standard library treats a `PENDING` completion as
/// unreachable, and a full asynchronous pipe returns exactly that, so a
/// mismatch is a silent death in ReleaseFast the first time the interface
/// falls behind the engine's output. Fastchess creates its engine pipes
/// asynchronous; the transcript harness and most interfaces create synchronous
/// ones, which is why only some hosts ever saw it.
fn streamingFile(inherited: std.Io.File) StreamModeError!std.Io.File {
    var file = inherited;
    if (comptime builtin.target.os.tag != .windows) return file;

    const windows = std.os.windows;
    // SAFETY: NtQueryInformationFile initializes the status block before any
    // branch reads it; PENDING waits for completion before reading Status.
    var io_status: windows.IO_STATUS_BLOCK = undefined;
    // SAFETY: mode_info is read only after NtQueryInformationFile succeeds or
    // its pending operation completes successfully.
    var mode_info: windows.FILE.MODE.INFORMATION = undefined;
    switch (windows.ntdll.NtQueryInformationFile(
        file.handle,
        &io_status,
        &mode_info,
        @sizeOf(windows.FILE.MODE.INFORMATION),
        .Mode,
    )) {
        .SUCCESS => {},
        .PENDING => {
            if (windows.ntdll.NtWaitForSingleObject(file.handle, .FALSE, null) != .SUCCESS)
                return error.StreamModeQueryFailed;
            if (io_status.u.Status != .SUCCESS) return error.StreamModeQueryFailed;
        },
        else => return error.StreamModeQueryFailed,
    }
    file.flags.nonblocking = mode_info.Mode.IO == .ASYNCHRONOUS;
    return file;
}

fn queueQuit(shared: *Shared) std.Io.Cancelable!void {
    const epoch = shared.active_epoch.load(.acquire);
    urgentCancelEpoch(shared, epoch);
    var command = protocol.Command{ .tag = .quit, .line = .{}, .token = .{} };
    command.target_epoch = epoch;
    command.raw = shared.allocator.dupe(u8, "quit") catch return fatalInput(shared);
    _ = try queueCommand(shared, command);
    shared.shutdown.set(shared.io);
}

fn fatalInput(shared: *Shared) void {
    shared.fatal.store(true, .release);
    urgentCancel(shared);
    shared.shutdown.set(shared.io);
}

fn urgentCancel(shared: *Shared) void {
    const epoch = shared.active_epoch.load(.acquire);
    urgentCancelEpoch(shared, epoch);
}

fn urgentCancelEpoch(shared: *Shared, epoch: u64) void {
    if (epoch != 0) shared.cancel_epoch.store(epoch, .release);
}

fn urgentPonderHitEpoch(shared: *Shared, epoch: u64, received_ns: u64) void {
    if (epoch != 0) {
        // Publishing the epoch releases the timestamp to the worker. A stale
        // pair is harmless because the consumer first matches the epoch.
        shared.ponderhit_received_ns.store(received_ns, .monotonic);
        shared.ponderhit_epoch.store(epoch, .release);
    }
}

fn queueCommand(shared: *Shared, command: protocol.Command) std.Io.Cancelable!bool {
    shared.commands.putOne(shared.io, command) catch |err| switch (err) {
        error.Closed => return false,
        error.Canceled => return error.Canceled,
    };
    shared.controller_wake.post(shared.io);
    return true;
}

fn controller(shared: *Shared, state: *ControllerState) !void {
    defer shared.controller_done.set(shared.io);
    defer {
        if (state.active != null) {
            urgentCancel(shared);
            finishActive(shared, state, false);
        }
        drainCommands(shared);
        shared.output.close(shared.io);
    }
    var debug_enabled = false;

    while (true) {
        // Every accepted command and every worker completion contributes one
        // permit. Unlike a timer poll, the semaphore cannot lose a wakeup
        // between checking the completion slot and blocking.
        shared.controller_wake.wait(shared.io) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
        };

        if (state.active) |*active| {
            drainSearchProgress(shared, state, active);
            if (active.done.isSet()) {
                // Completion is published after the last iteration progress.
                // A first drain can race between those two publications, so
                // take the now-stable slot once more before final reporting.
                drainSearchProgress(shared, state, active);
                if (isWaitingPonder(active, shared) or isWaitingInfinite(active, shared)) {
                    publishRetainedInfo(shared, state, active);
                } else {
                    // No `continue` here: the wake that reached this loop may
                    // be the one posted with a queued command -- the `stop`
                    // that released a held search is exactly that case -- and
                    // skipping the read below would leave the controller one
                    // command behind for the rest of the session.
                    finishActive(shared, state, true);
                }
            }
        }

        var buffer: [1]protocol.Command = undefined;
        const count = shared.commands.get(shared.io, &buffer, 0) catch |err| switch (err) {
            error.Closed => return,
            error.Canceled => return error.Canceled,
        };
        if (count == 0) continue;

        var command = buffer[0];
        defer if (command.raw) |raw| shared.allocator.free(raw);
        // Closing discards queued jobs that have not started. Each queued job
        // would get a fresh epoch that the urgent `quit` cancel never targeted,
        // so starting them would run the whole backlog before shutdown.
        if (shared.shutdown.isSet() and (command.tag == .go or command.tag == .bench)) continue;
        if (debug_enabled and !offerLine(shared, lineFmt(
            "info string debug received \"{s}\"",
            .{command.line.slice()},
        ))) return;

        switch (command.tag) {
            .uci => {
                if (!offerLine(shared, lineFmt("id name Manta {s}", .{shared.version}))) return;
                if (!offerText(shared, "id author Miloslav Macurek")) return;
                for (options.public) |spec| {
                    if (!offerLine(shared, optionDeclaration(spec))) return;
                }
                if (comptime search.params.tune_enabled) inline for (search.params.specs) |spec| {
                    if (!offerLine(shared, lineFmt(
                        "option name {s} type spin default {d} min {d} max {d}",
                        .{ spec.name, spec.default, spec.min, spec.max },
                    ))) return;
                };
                if (comptime engine.time.tune_enabled) inline for (engine.time.param_specs) |spec| {
                    if (!offerLine(shared, lineFmt(
                        "option name {s} type spin default {d} min {d} max {d}",
                        .{ spec.name, spec.default, spec.min, spec.max },
                    ))) return;
                };
                if (!offerText(shared, "uciok")) return;
            },
            .isready => if (!offerText(shared, "readyok")) return,
            .debug_on => debug_enabled = true,
            .debug_off => debug_enabled = false,
            .quit => {
                if (state.active != null) {
                    cancelActive(shared, state);
                    finishActive(shared, state, false);
                }
                return;
            },
            // The input-side atomic targets only the epoch observed at receipt.
            // Once dequeued, FIFO order is authoritative: a stop after a queued
            // replacement `go` belongs to that replacement search.
            .stop => if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            },
            .ponderhit => if (state.active) |active| {
                if (isPonderJob(active.job)) {
                    shared.ponderhit_received_ns.store(command.received_ns, .monotonic);
                    shared.ponderhit_epoch.store(active.epoch, .release);
                    if (active.done.isSet()) finishActive(shared, state, true);
                }
            },
            .ucinewgame => {
                if (state.active != null) {
                    cancelActive(shared, state);
                    finishActive(shared, state, true);
                }
                state.hash.table.clear();
                state.clearSearchState();
            },
            .position => try handlePosition(shared, state, command.raw.?),
            .go => handleGo(shared, state, command.raw.?, command.received_ns),
            .bench => try handleBench(shared, state, command.raw.?),
            .setoption => try handleSetOption(shared, state, command.raw.?),
            .test_fail_hash_allocation => state.fail_next_hash_allocation = true,
            .test_fail_thread_allocation => state.fail_next_thread_allocation = true,
            .input_too_long => if (!offerText(shared, "info string invalid input: line exceeds 65536 bytes")) return,
            .invalid_uci => if (!offerText(shared, "info string invalid uci: unexpected argument")) return,
            .invalid_isready => if (!offerText(shared, "info string invalid isready: unexpected argument")) return,
            .invalid_debug => if (!offerText(shared, "info string invalid debug: expected on or off")) return,
            .invalid_quit => if (!offerText(shared, "info string invalid quit: unexpected argument")) return,
            .invalid_stop => if (!offerText(shared, "info string invalid stop: unexpected argument")) return,
            .invalid_ponderhit => if (!offerText(shared, "info string invalid ponderhit: unexpected argument")) return,
            .invalid_ucinewgame => if (!offerText(shared, "info string invalid ucinewgame: unexpected argument")) return,
            .unavailable => if (!offerLine(shared, lineFmt(
                "info string command \"{s}\" is not available yet",
                .{command.token.slice()},
            ))) return,
            .unknown => if (!offerLine(shared, lineFmt(
                "info string unknown command \"{s}\" ignored",
                .{command.token.slice()},
            ))) return,
        }
    }
}

fn handlePosition(shared: *Shared, state: *ControllerState, raw: []const u8) !void {
    const prepared = try preparePosition(state.allocator, raw);
    switch (prepared) {
        .invalid => |diagnostic| _ = offerLine(shared, diagnostic),
        .game => |candidate_value| {
            const candidate = candidate_value;
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.game.deinit(state.allocator);
            state.game = candidate;
        },
    }
}

const PreparedPosition = union(enum) { game: GameState, invalid: Line };

fn preparePosition(allocator: std.mem.Allocator, raw: []const u8) !PreparedPosition {
    var tokens = std.mem.tokenizeAny(u8, raw, " \t");
    _ = tokens.next();
    const form = tokens.next() orelse return .{ .invalid = lineText("info string invalid position: expected startpos or fen") };
    var fen_buffer: [chess.fen.max_length]u8 = undefined;
    var fen_text: []const u8 = &.{};
    var first_after_fen: ?[]const u8 = null;
    if (std.mem.eql(u8, form, "startpos")) {
        fen_text = chess.fen.start_position;
        first_after_fen = tokens.next();
    } else if (std.mem.eql(u8, form, "fen")) {
        var writer = std.Io.Writer.fixed(&fen_buffer);
        for (0..6) |index| {
            const field = tokens.next() orelse return .{ .invalid = lineText("info string invalid position: FEN requires six fields") };
            if (index != 0) writer.writeByte(' ') catch return .{ .invalid = lineText("info string invalid position: FEN is too long") };
            writer.writeAll(field) catch return .{ .invalid = lineText("info string invalid position: FEN is too long") };
        }
        fen_text = writer.buffered();
        first_after_fen = tokens.next();
    } else {
        return .{ .invalid = lineText("info string invalid position: expected startpos or fen") };
    }

    var move_tokens: std.ArrayList([]const u8) = .empty;
    defer move_tokens.deinit(allocator);
    if (first_after_fen) |token| {
        if (!std.mem.eql(u8, token, "moves"))
            return .{ .invalid = lineText("info string invalid position: expected moves") };
        while (tokens.next()) |move_text| try move_tokens.append(allocator, move_text);
    }

    const states = try allocator.alloc(chess.position.PositionState, move_tokens.items.len + 1);
    errdefer allocator.free(states);
    const moves = try allocator.alloc(chess.move.Move, move_tokens.items.len);
    errdefer allocator.free(moves);
    var position = chess.fen.parse(fen_text, &states[0]) catch |err| {
        allocator.free(states);
        allocator.free(moves);
        return .{ .invalid = if (err == error.FieldCount)
            lineText("info string invalid position: FEN requires six fields")
        else
            lineText("info string invalid position: invalid FEN") };
    };
    for (move_tokens.items, 0..) |move_text, index| {
        const chess_move = chess.notation.parseLegal(&position, move_text) catch {
            allocator.free(states);
            allocator.free(moves);
            return .{ .invalid = lineFmt(
                "info string invalid position: illegal move \"{s}\"",
                .{protocol.sanitize(move_text).slice()},
            ) };
        };
        moves[index] = chess_move;
        chess.transition.makeMove(&position, chess_move, &states[index + 1]);
    }
    return .{ .game = .{ .position = position, .states = states, .moves = moves } };
}

fn handleGo(shared: *Shared, state: *ControllerState, raw: []const u8, received_ns: u64) void {
    const parsed = parseGo(&state.game.position, raw, received_ns, state.ponder_enabled);
    switch (parsed) {
        .invalid => |diagnostic| _ = offerLine(shared, diagnostic),
        .job => |job| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            // Mid-game, a failed start must not end the session: report it and
            // stay idle, exactly as `bench` does.
            startActive(shared, state, job) catch {
                _ = offerText(shared, "info string failed go: resource allocation failed");
            };
        },
    }
}

fn handleBench(shared: *Shared, state: *ControllerState, raw: []const u8) !void {
    const parsed = parseBench(raw);
    switch (parsed) {
        .invalid => |diagnostic| _ = offerLine(shared, diagnostic),
        .spec => |spec| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            startActive(shared, state, .{ .bench = spec }) catch {
                _ = offerText(shared, "info string bench failed: resource allocation failed");
            };
        },
    }
}

const ParsedBench = union(enum) { spec: engine.bench.Spec, invalid: Line };

fn parseBench(raw: []const u8) ParsedBench {
    var tokens = std.mem.tokenizeAny(u8, raw, " \t");
    _ = tokens.next();
    const depth = parseBenchField(tokens.next(), engine.bench.default_depth) orelse
        return .{ .invalid = lineText("info string invalid bench: depth must be a positive integer") };
    const repeats = parseBenchField(tokens.next(), 1) orelse
        return .{ .invalid = lineText("info string invalid bench: repeats must be a positive integer") };
    if (tokens.next() != null)
        return .{ .invalid = lineText("info string invalid bench: expected at most depth and repeats") };
    if (depth > chess.types.max_ply - 1)
        return .{ .invalid = lineText("info string invalid bench: depth exceeds MAX_PLY - 1") };
    if (repeats > engine.bench.max_repeats)
        return .{ .invalid = lineFmt("info string invalid bench: repeats exceeds {d}", .{engine.bench.max_repeats}) };
    return .{ .spec = .{
        .depth = @intCast(depth),
        .repeats = @intCast(repeats),
    } };
}

fn parseBenchField(maybe_text: ?[]const u8, default: u16) ?u64 {
    const text = maybe_text orelse return default;
    const value = parseUnsigned(text) orelse return null;
    return if (value == 0) null else value;
}

const ParsedGo = union(enum) { job: Job, invalid: Line };

fn parseGo(
    position: *const chess.position.Position,
    raw: []const u8,
    received_ns: u64,
    ponder_enabled: bool,
) ParsedGo {
    var tokens = std.mem.tokenizeAny(u8, raw, " \t");
    _ = tokens.next();
    const first = tokens.next() orelse return .{ .invalid = lineText("info string invalid go: no search limit") };
    if (std.mem.eql(u8, first, "perft")) {
        const depth_text = tokens.next() orelse return .{ .invalid = lineText("info string invalid go: perft requires depth") };
        if (tokens.next() != null) return .{ .invalid = lineText("info string invalid go: perft conflicts with search fields") };
        const depth = parseUnsigned(depth_text) orelse return .{ .invalid = lineText("info string invalid go: perft depth must be an unsigned integer") };
        if (depth > chess.types.max_ply) return .{ .invalid = lineText("info string invalid go: perft depth exceeds MAX_PLY") };
        return .{ .job = .{ .perft = @intCast(depth) } };
    }

    var fields: GoFields = .{};
    parseGoField(&fields, first, &tokens, position) catch |err| return .{ .invalid = goParseDiagnostic(err, fields.bad_token.slice()) };
    while (tokens.next()) |keyword| {
        parseGoField(&fields, keyword, &tokens, position) catch |err| return .{ .invalid = goParseDiagnostic(err, fields.bad_token.slice()) };
    }
    return validateGo(position, fields, received_ns, ponder_enabled);
}

const GoParseError = error{ MissingValue, InvalidNumber, Duplicate, Unknown, IllegalMove, EmptySearchMoves };
const GoFields = struct {
    wtime: ?u64 = null,
    btime: ?u64 = null,
    winc: ?u64 = null,
    binc: ?u64 = null,
    movestogo: ?u64 = null,
    movetime: ?u64 = null,
    depth: ?u64 = null,
    nodes: ?u64 = null,
    mate: ?u64 = null,
    infinite: bool = false,
    ponder: bool = false,
    restricted: bool = false,
    root_moves: chess.position.MoveList = chess.position.MoveList.init(),
    seen: u16 = 0,
    bad_token: protocol.Sanitized = .{},
};

fn parseGoField(
    fields: *GoFields,
    keyword: []const u8,
    tokens: *std.mem.TokenIterator(u8, .any),
    position: *const chess.position.Position,
) GoParseError!void {
    const tag = goKeyword(keyword) orelse {
        fields.bad_token = protocol.sanitize(keyword);
        return error.Unknown;
    };
    const bit = @as(u16, 1) << @backingInt(tag);
    if (fields.seen & bit != 0) {
        fields.bad_token = protocol.sanitize(keyword);
        return error.Duplicate;
    }
    fields.seen |= bit;
    switch (tag) {
        .infinite => fields.infinite = true,
        .ponder => fields.ponder = true,
        .searchmoves => {
            fields.restricted = true;
            while (tokens.peek()) |move_text| {
                if (goKeyword(move_text) != null) break;
                _ = tokens.next();
                const chess_move = chess.notation.parseLegal(position, move_text) catch {
                    fields.bad_token = protocol.sanitize(move_text);
                    return error.IllegalMove;
                };
                var duplicate = false;
                for (fields.root_moves.slice()) |existing| {
                    if (existing.raw() == chess_move.raw()) duplicate = true;
                }
                if (!duplicate) fields.root_moves.append(chess_move);
            }
            if (fields.root_moves.count == 0) return error.EmptySearchMoves;
        },
        else => {
            const value_text = tokens.next() orelse {
                fields.bad_token = protocol.sanitize(keyword);
                return error.MissingValue;
            };
            const is_clock_field = switch (tag) {
                .wtime, .btime, .winc, .binc => true,
                else => false,
            };
            const parsed = (if (is_clock_field) parseClampedClock(value_text) else parseUnsigned(value_text)) orelse {
                fields.bad_token = protocol.sanitize(value_text);
                return error.InvalidNumber;
            };
            switch (tag) {
                .wtime => fields.wtime = parsed,
                .btime => fields.btime = parsed,
                .winc => fields.winc = parsed,
                .binc => fields.binc = parsed,
                .movestogo => fields.movestogo = parsed,
                .movetime => fields.movetime = parsed,
                .depth => fields.depth = parsed,
                .nodes => fields.nodes = parsed,
                .mate => fields.mate = parsed,
                .infinite, .ponder, .searchmoves => unreachable,
            }
        },
    }
}

const GoKeyword = enum(u4) { wtime, btime, winc, binc, movestogo, movetime, depth, nodes, mate, infinite, ponder, searchmoves };

fn goKeyword(text: []const u8) ?GoKeyword {
    inline for (comptime std.meta.tags(GoKeyword)) |keyword| {
        if (std.mem.eql(u8, text, @tagName(keyword))) return keyword;
    }
    return null;
}

fn validateGo(
    position: *const chess.position.Position,
    fields: GoFields,
    received_ns: u64,
    ponder_enabled: bool,
) ParsedGo {
    const side = position.side_to_move;
    if (fields.ponder and !ponder_enabled)
        return .{ .invalid = lineText("info string invalid go: Ponder option is false") };
    const has_clock = fields.wtime != null or fields.btime != null or fields.winc != null or fields.binc != null;
    const has_fixed = fields.depth != null or fields.nodes != null or fields.mate != null;
    if (fields.infinite) {
        if (has_clock or has_fixed or fields.movetime != null or fields.movestogo != null or fields.ponder)
            return .{ .invalid = lineText("info string invalid go: infinite conflicts with other limits") };
    }
    if (fields.ponder and (!has_clock or fields.movetime != null))
        return .{ .invalid = lineText("info string invalid go: ponder requires clock fields") };
    if (fields.movetime != null and (has_clock or fields.movestogo != null))
        return .{ .invalid = lineText("info string invalid go: movetime conflicts with clock fields") };
    const positive = [_]?u64{ fields.movestogo, fields.movetime, fields.depth, fields.nodes, fields.mate };
    for (positive) |maybe_value| if (maybe_value == 0) return .{ .invalid = lineText("info string invalid go: search limits must be positive") };

    var time_input: ?engine.time.Input = null;
    if (fields.movetime) |milliseconds| {
        time_input = .{ .movetime_ms = milliseconds };
    } else if (has_clock or fields.movestogo != null) {
        const remaining = if (side == .white) fields.wtime else fields.btime;
        if (remaining == null) return .{ .invalid = lineText("info string invalid go: side-to-move clock is missing") };
        time_input = .{ .clock = .{
            .remaining_ms = remaining.?,
            .increment_ms = (if (side == .white) fields.winc else fields.binc) orelse 0,
            .moves_to_go = fields.movestogo,
            .game_ply = position.game_ply,
        } };
    }
    if (!fields.infinite and time_input == null and !has_fixed)
        return .{ .invalid = lineText("info string invalid go: no search limit") };

    var depth: u16 = if (fields.depth) |value|
        @intCast(@min(value, chess.types.max_ply - 1))
    else
        chess.types.max_ply - 1;
    if (fields.mate) |moves| {
        const mate_depth = @min(moves *| 2, chess.types.max_ply - 1);
        depth = @min(depth, @as(u16, @intCast(mate_depth)));
    }
    var legal_root_moves = chess.position.MoveList.init();
    chess.movegen.generate(.all, position, &legal_root_moves);
    return .{ .job = .{ .normal = .{
        .limits = .{ .depth = depth, .nodes = fields.nodes },
        .root_moves = fields.root_moves,
        .legal_root_move_count = @intCast(legal_root_moves.count),
        .restricted = fields.restricted,
        .time_input = time_input,
        .received_ns = received_ns,
        .ponder = fields.ponder,
        .infinite = fields.infinite,
        .wdl_material = score.wdlMaterial(position),
    } } };
}

fn goParseDiagnostic(err: GoParseError, token: []const u8) Line {
    return switch (err) {
        error.MissingValue => lineFmt("info string invalid go: missing value after \"{s}\"", .{token}),
        error.InvalidNumber => lineFmt("info string invalid go: \"{s}\" is not an unsigned integer", .{token}),
        error.Duplicate => lineFmt("info string invalid go: duplicate keyword \"{s}\"", .{token}),
        error.Unknown => lineFmt("info string invalid go: unknown token \"{s}\"", .{token}),
        error.IllegalMove => lineFmt("info string invalid go: illegal search move \"{s}\"", .{token}),
        error.EmptySearchMoves => lineText("info string invalid go: searchmoves requires a legal move"),
    };
}

fn handleSetOption(shared: *Shared, state: *ControllerState, raw: []const u8) !void {
    const parsed = parseSetOption(raw);
    switch (parsed) {
        .invalid => |diagnostic| _ = offerLine(shared, diagnostic),
        .unknown => |name| _ = offerLine(shared, lineFmt("info string unknown option \"{s}\" ignored", .{name.slice()})),
        .clear_hash => {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.hash.table.clear();
        },
        .move_overhead => |milliseconds| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.move_overhead_ms = milliseconds;
        },
        .ponder => |enabled| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.ponder_enabled = enabled;
        },
        .threads => |count| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.resizeThreads(count) catch {
                _ = offerText(shared, "info string failed setoption: Threads resource allocation failed");
                return;
            };
        },
        .search_param => |update| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.search_params.set(update.id, update.value);
        },
        .time_param => |update| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.time_params.set(update.id, update.value);
        },
        .syzygy_probe_depth => |depth| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.syzygy_probe_depth = depth;
        },
        .syzygy_probe_limit => |limit| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.syzygy_probe_limit = limit;
        },
        .syzygy_fifty_move_rule => |honour| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.syzygy_fifty_move_rule = honour;
        },
        .multi_pv => |count| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.multi_pv = count;
        },
        .uci_show_wdl => |enabled| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            state.show_wdl = enabled;
        },
        .syzygy_path => |path| {
            // Fathom initialization is not thread safe, so the handle is
            // replaced only with no search active, exactly like Hash.
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            // The probe library keeps one global generation, so the previous
            // handle must be released before the next is initialized. The
            // reverse order tears down the tables that were just loaded and
            // leaves a handle reporting coverage it no longer has.
            state.tablebase.deinit();
            state.tablebase = engine.syzygy.Handle.init(path.slice()) catch {
                _ = offerText(shared, "info string failed setoption: SyzygyPath could not be loaded");
                return;
            };
            const replacement = state.tablebase;
            if (replacement.largest == 0) {
                _ = offerText(shared, "info string SyzygyPath loaded no tablebase files");
            } else {
                _ = offerLine(shared, lineFmt(
                    "info string SyzygyPath loaded tablebases up to {d} pieces",
                    .{replacement.largest},
                ));
            }
        },
        .hash => |megabytes| {
            if (state.active != null) {
                cancelActive(shared, state);
                finishActive(shared, state, true);
            }
            if (state.fail_next_hash_allocation) {
                state.fail_next_hash_allocation = false;
                _ = offerText(shared, "info string failed setoption: Hash resource allocation failed");
                return;
            }
            const replacement = HashResource.init(state.allocator, megabytes) catch {
                _ = offerText(shared, "info string failed setoption: Hash resource allocation failed");
                return;
            };
            state.hash.deinit(state.allocator);
            state.hash = replacement;
            state.hash_mb = megabytes;
        },
    }
}

/// A filesystem path carried verbatim. `protocol.Sanitized` must not be used
/// here: it is a diagnostic escaper that rewrites a backslash as `\` and
/// truncates at 256 bytes, which corrupts every native Windows path and
/// silently loads the wrong directory.
const SyzygyPath = struct {
    len: u16 = 0,
    bytes: [engine.syzygy.max_path_len]u8 = @splat(0),

    fn init(text: []const u8) ?SyzygyPath {
        if (text.len > engine.syzygy.max_path_len) return null;
        var result: SyzygyPath = .{};
        @memcpy(result.bytes[0..text.len], text);
        result.len = @intCast(text.len);
        return result;
    }

    fn slice(self: *const SyzygyPath) []const u8 {
        return self.bytes[0..self.len];
    }
};

const ParsedOption = union(enum) {
    hash: u64,
    threads: u16,
    clear_hash,
    move_overhead: u64,
    ponder: bool,
    syzygy_path: SyzygyPath,
    syzygy_probe_depth: u16,
    syzygy_probe_limit: u8,
    syzygy_fifty_move_rule: bool,
    multi_pv: u16,
    uci_show_wdl: bool,
    search_param: struct { id: search.params.Id, value: i32 },
    time_param: struct { id: engine.time.ParamId, value: i32 },
    unknown: protocol.Sanitized,
    invalid: Line,
};

fn parseSetOption(raw: []const u8) ParsedOption {
    var tokens = std.mem.tokenizeAny(u8, raw, " \t");
    _ = tokens.next();
    const name_keyword = tokens.next() orelse return .{ .invalid = lineText("info string invalid setoption: expected name") };
    if (!std.ascii.eqlIgnoreCase(name_keyword, "name")) return .{ .invalid = lineText("info string invalid setoption: expected name") };
    var name_buffer: [protocol.max_diagnostic_bytes]u8 = undefined;
    var name_length: usize = 0;
    var value: ?[]const u8 = null;
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(token, "value")) {
            value = tokens.rest();
            break;
        }
        if (name_length != 0 and name_length < name_buffer.len) {
            name_buffer[name_length] = ' ';
            name_length += 1;
        }
        for (token) |byte| {
            if (name_length == name_buffer.len) break;
            name_buffer[name_length] = std.ascii.toLower(byte);
            name_length += 1;
        }
    }
    if (name_length == 0) return .{ .invalid = lineText("info string invalid setoption: expected name") };
    const name = name_buffer[0..name_length];
    if (options.find(name)) |spec| return parsePublicOption(spec, value);
    if (comptime search.params.tune_enabled) if (search.params.find(name)) |spec| {
        const text = value orelse return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} requires a value",
            .{spec.name},
        ) };
        const parsed = parseSingleUnsigned(text) orelse return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} requires an unsigned integer",
            .{spec.name},
        ) };
        if (parsed > std.math.maxInt(i32) or parsed < @as(u64, @intCast(spec.min)) or
            parsed > @as(u64, @intCast(spec.max))) return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} is outside {d}..{d}",
            .{ spec.name, spec.min, spec.max },
        ) };
        return .{ .search_param = .{ .id = spec.id, .value = @intCast(parsed) } };
    };
    if (comptime engine.time.tune_enabled) if (engine.time.findParam(name)) |spec| {
        const text = value orelse return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} requires a value",
            .{spec.name},
        ) };
        const parsed = parseSingleUnsigned(text) orelse return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} requires an unsigned integer",
            .{spec.name},
        ) };
        if (parsed > std.math.maxInt(i32) or parsed < @as(u64, @intCast(spec.min)) or
            parsed > @as(u64, @intCast(spec.max))) return .{ .invalid = lineFmt(
            "info string invalid setoption: {s} is outside {d}..{d}",
            .{ spec.name, spec.min, spec.max },
        ) };
        return .{ .time_param = .{ .id = spec.id, .value = @intCast(parsed) } };
    };
    return .{ .unknown = protocol.sanitize(name) };
}

fn parsePublicOption(spec: options.Spec, value: ?[]const u8) ParsedOption {
    switch (spec.kind) {
        .button => {
            if (value != null) return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} does not take a value",
                .{spec.name},
            ) };
            return switch (spec.id) {
                .clear_hash => .clear_hash,
                else => unreachable,
            };
        },
        .check => {
            const text = value orelse return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} requires a value",
                .{spec.name},
            ) };
            const trimmed = std.mem.trim(u8, text, &[_]u8{ ' ', '\t' });
            const parsed = if (std.ascii.eqlIgnoreCase(trimmed, "true"))
                true
            else if (std.ascii.eqlIgnoreCase(trimmed, "false"))
                false
            else
                return .{ .invalid = lineFmt(
                    "info string invalid setoption: {s} requires true or false",
                    .{spec.name},
                ) };
            return switch (spec.id) {
                .ponder => .{ .ponder = parsed },
                .syzygy_fifty_move_rule => .{ .syzygy_fifty_move_rule = parsed },
                .uci_show_wdl => .{ .uci_show_wdl = parsed },
                else => unreachable,
            };
        },
        .spin => |spin| {
            const text = value orelse return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} requires a value",
                .{spec.name},
            ) };
            const parsed = parseSingleUnsigned(text) orelse return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} requires an unsigned integer",
                .{spec.name},
            ) };
            if (parsed < spin.min or parsed > spin.max) return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} is outside {d}..{d}",
                .{ spec.name, spin.min, spin.max },
            ) };
            return switch (spec.id) {
                .hash => .{ .hash = parsed },
                .threads => .{ .threads = @intCast(parsed) },
                .move_overhead => .{ .move_overhead = parsed },
                .syzygy_probe_depth => .{ .syzygy_probe_depth = @intCast(parsed) },
                .syzygy_probe_limit => .{ .syzygy_probe_limit = @intCast(parsed) },
                .multi_pv => .{ .multi_pv = @intCast(parsed) },
                else => unreachable,
            };
        },
        .string => |default| {
            const text = value orelse return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} requires a value",
                .{spec.name},
            ) };
            const trimmed = std.mem.trim(u8, text, &[_]u8{ ' ', '\t' });
            if (std.mem.eql(u8, trimmed, default)) return .{ .syzygy_path = SyzygyPath.init("").? };
            const path = SyzygyPath.init(trimmed) orelse return .{ .invalid = lineFmt(
                "info string invalid setoption: {s} is too long",
                .{spec.name},
            ) };
            return switch (spec.id) {
                .syzygy_path => .{ .syzygy_path = path },
                else => unreachable,
            };
        },
    }
}

fn startActive(shared: *Shared, state: *ControllerState, job: Job) !void {
    const epoch = try Runtime.start(
        state,
        shared.io,
        &shared.cancel_epoch,
        &shared.ponderhit_epoch,
        &shared.ponderhit_received_ns,
        &shared.controller_wake,
        job,
    );
    shared.active_epoch.store(epoch, .release);
}

fn cancelActive(shared: *Shared, state: *ControllerState) void {
    Runtime.cancel(state, &shared.cancel_epoch);
}

fn isPonderJob(job: Job) bool {
    return switch (job) {
        .normal => |spec| spec.ponder,
        .perft, .bench => false,
    };
}

fn isWaitingPonder(active: *const Runtime.Active, shared: *const Shared) bool {
    return isPonderJob(active.job) and shared.ponderhit_epoch.load(.acquire) != active.epoch;
}

/// `go infinite` ends only on `stop` or `quit`. The search itself can run out
/// of work -- a proven mate settles every remaining iteration -- but the
/// engine may not answer with `bestmove` before it is asked.
fn isWaitingInfinite(active: *const Runtime.Active, shared: *const Shared) bool {
    const infinite = switch (active.job) {
        .normal => |spec| spec.infinite,
        .perft, .bench => false,
    };
    return infinite and shared.cancel_epoch.load(.acquire) != active.epoch;
}

/// Emits each completed bench position as soon as the worker reports it.
/// A long bench is otherwise silent for its whole run, which gives the user no
/// way to tell a slow corpus from a hung engine.
fn drainBenchProgress(shared: *Shared, active: *Runtime.Active) void {
    var entries: [engine.bench.position_count]Runtime.BenchProgress = undefined;
    const taken = active.bench_progress.take(shared.io, &entries);
    if (taken == 0) return;
    // The blank line opens the report and belongs before the first row, not
    // after the last one; the summary block below knows not to repeat it.
    if (!active.bench_header_published) {
        if (!offerText(shared, "")) return;
        active.bench_header_published = true;
    }
    for (entries[0..taken]) |entry| {
        const ebf = fixedDecimal(engine.bench.positionEbfCenti(entry.record), 2);
        if (!offerLine(shared, lineFmt(
            "bench {d}/40  depth {d}  score {d}  nodes {d}  ebf {s}  time {d}ms  nps {d}",
            .{
                entry.index + 1,
                entry.record.completed_depth,
                entry.record.score,
                entry.record.nodes,
                ebf.slice(),
                entry.record.time_ms,
                engine.bench.nps(entry.record.nodes, entry.record.time_ms),
            },
        ))) return;
    }
}

/// Drains everything the worker has queued. The worker posts a wake only when
/// the progress slot turns non-empty, so leaving anything behind could strand
/// it until an unrelated wake.
fn drainSearchProgress(shared: *Shared, state: *ControllerState, active: *Runtime.Active) void {
    if (active.job == .bench) {
        drainBenchProgress(shared, active);
        return;
    }
    const spec = switch (active.job) {
        .normal => |normal| normal,
        .perft, .bench => {
            discardSearchProgress(shared, active);
            return;
        },
    };
    while (active.progress.take(shared.io)) |progress| switch (progress) {
        // A root move is a superseding sample and may be dropped under load.
        .root_move => |root_move| {
            // Root-move progress is only worth showing once a search is long
            // enough for the interface to sit on one move for a while.
            if (elapsedMilliseconds(spec.received_ns, root_move.observed_ns) >= root_move_report_ms) {
                _ = tryOfferInfoLine(shared, rootMoveInfo(
                    root_move.depth,
                    root_move.chess_move,
                    root_move.number,
                ));
            }
        },
        // A completed iteration is the depth's score and principal variation;
        // it waits for presenter capacity like any required line.
        .iteration => |iteration| {
            if (!offerLine(shared, completedIterationInfo(
                iteration.completed,
                iteration.tablebase_hits,
                elapsedMilliseconds(spec.received_ns, iteration.observed_ns),
                iteration.aggregate_nodes,
                state.hash.table.hashfull(),
                state.show_wdl,
                spec.wdl_material,
            ))) return;
            active.last_published_iteration_nodes = iteration.completed.nodes;
        },
    };
}

fn discardSearchProgress(shared: *Shared, active: *Runtime.Active) void {
    while (active.progress.take(shared.io)) |_| {}
}

/// Publishes the final information line for a finished search whose
/// `bestmove` is withheld until the interface asks for it.
fn publishRetainedInfo(shared: *Shared, state: *ControllerState, active: *Runtime.Active) void {
    if (active.completion_waiting) return;
    const spec = active.job.normal;
    const result = active.completion.normal;
    // The completion carries worker zero's count, while the iteration lines
    // already reported every thread's. Publishing the raw completion here
    // would end a multi-thread search on a line lower than the one before it.
    // The search is finished, so the aggregate is exact.
    publishFinalSearchInfoIfNeeded(
        shared,
        active,
        spec,
        result,
        Runtime.aggregateNodes(active),
        state.hash.table.hashfull(),
        state.show_wdl,
    );
    active.completion_waiting = true;
}

fn finishActive(shared: *Shared, state: *ControllerState, publish: bool) void {
    const active = &state.active.?;
    if (!active.done.isSet()) active.done.waitUncancelable(shared.io);
    if (publish) drainSearchProgress(shared, state, active) else discardSearchProgress(shared, active);
    const last_published_iteration_nodes = active.last_published_iteration_nodes;
    // `finish` adds the helpers' nodes to the result. Published iteration lines
    // count the main worker only, so whether the search did work after its
    // last published iteration is decided on the main worker's own count,
    // captured before aggregation: a depth-limited search then never repeats
    // its last depth, while a stopped one keeps its closing line with the
    // combined totals, exactly as at one thread.
    const main_worker_nodes: ?u64 = switch (active.completion) {
        .normal => |searched| searched.nodes,
        .perft, .perft_failed, .bench => null,
    };
    // `finish` releases the active job, so anything the presenter still needs
    // from it is captured first.
    const bench_header_published = active.bench_header_published;
    const finished = Runtime.finish(state, shared.io);
    switch (finished.job) {
        .bench => {
            state.hash.table.clear();
            state.clearSearchState();
        },
        .normal, .perft => {},
    }
    if (publish) {
        switch (finished.completion) {
            .normal => |searched| {
                const spec = finished.job.normal;
                const result = searched;
                if (last_published_iteration_nodes == null or
                    last_published_iteration_nodes.? != main_worker_nodes.?)
                {
                    _ = offerLine(shared, searchInfo(
                        result,
                        elapsedMilliseconds(spec.received_ns, monotonicNs(shared.io)),
                        state.hash.table.hashfull(),
                        state.show_wdl,
                        spec.wdl_material,
                    ));
                }
                if (finished.time_telemetry) |telemetry|
                    _ = offerLine(shared, timeTelemetryInfo(telemetry));
                publishBestMove(shared, result);
            },
            .perft => |divide| publishPerft(shared, finished.job.perft, divide),
            .perft_failed => _ = offerText(shared, "info string failed go: perft failed"),
            .bench => |report| publishBench(shared, bench_header_published, report),
        }
    }
    shared.active_epoch.store(0, .release);
}

fn timeTelemetryInfo(telemetry: engine.time.Telemetry) Line {
    return lineFmt(
        "info string time optimum_ms {d} maximum_ms {d} root {d} stability {d} score {d} effort {d} smp {d} combined {d} ponder_credit_ns {d} helper_events {d} helpers {d} target_ns {d} reason {s} hard_overshoot_ns {d}",
        .{
            telemetry.allocation.optimum_ms,
            telemetry.allocation.maximum_ms,
            telemetry.factors.root_permille,
            telemetry.factors.stability_permille,
            telemetry.factors.score_permille,
            telemetry.factors.effort_permille,
            telemetry.factors.smp_permille,
            telemetry.factors.combined_permille,
            telemetry.ponder_credit_ns,
            telemetry.helper_instability_events,
            telemetry.helper_count,
            telemetry.target_ns,
            @tagName(telemetry.stop_reason),
            telemetry.hard_overshoot_ns,
        },
    );
}

/// `displayed_nodes` is what the line reports; `result.nodes` stays worker
/// zero's count, which decides whether this line is a repeat of the last
/// published iteration and is what gets remembered. At one thread the two are
/// the same value, so single-thread output is unchanged.
fn publishFinalSearchInfoIfNeeded(
    shared: *Shared,
    active: *Runtime.Active,
    spec: SearchSpec,
    result: Runtime.SearchResult,
    displayed_nodes: u64,
    hashfull: u16,
    show_wdl: bool,
) void {
    if (active.last_published_iteration_nodes != null and
        active.last_published_iteration_nodes.? == result.nodes) return;
    var displayed = result;
    displayed.nodes = displayed_nodes;
    _ = offerLine(shared, searchInfo(
        displayed,
        elapsedMilliseconds(spec.received_ns, monotonicNs(shared.io)),
        hashfull,
        show_wdl,
        spec.wdl_material,
    ));
    active.last_published_iteration_nodes = result.nodes;
}

fn publishBench(shared: *Shared, header_published: bool, report: engine.bench.Report) void {
    if (report.failed) {
        _ = offerText(shared, "info string bench failed: frozen position could not be prepared");
        return;
    }
    if (report.cancelled) {
        _ = offerLine(shared, lineFmt(
            "info string bench cancelled run {d}/{d} positions {d}/40 nodes {d}",
            .{ report.completed_runs + 1, report.spec.repeats, report.completed_positions, report.current_nodes },
        ));
        return;
    }

    // Every per-position row of a single-pass report was already streamed by
    // `drainBenchProgress`, along with the blank line that opens it.
    if (!header_published) {
        if (!offerText(shared, "")) return;
    }
    if (report.spec.repeats == 1) {
        const run_record = report.runs[0];
        const ebf = fixedDecimal(report.geomean_ebf_milli, 3);
        const top_share = fixedDecimal(engine.bench.topShareTenthsPercent(&report), 1);
        if (!offerText(shared, "")) return;
        if (!offerText(shared, "=========================")) return;
        if (!offerLine(shared, lineFmt("Nodes searched  : {d}", .{report.fingerprint_nodes}))) return;
        if (!offerLine(shared, lineFmt("Geomean EBF     : {s}", .{ebf.slice()}))) return;
        if (!offerLine(shared, lineFmt("Median nodes    : {d}", .{report.median_nodes}))) return;
        if (!offerLine(shared, lineFmt(
            "Top-pos share   : {s}%  ({d} nodes)",
            .{ top_share.slice(), report.maximum_nodes },
        ))) return;
        if (!offerLine(shared, lineFmt("Total time (ms) : {d}", .{run_record.time_ms}))) return;
        _ = offerLine(shared, lineFmt("Nodes/second    : {d}", .{engine.bench.nps(run_record.nodes, run_record.time_ms)}));
        return;
    }

    var samples: [engine.bench.max_repeats]u64 = @splat(0);
    for (report.runs[0..report.completed_runs], 0..) |run_record, index| {
        samples[index] = engine.bench.nps(run_record.nodes, run_record.time_ms);
        if (!offerLine(shared, lineFmt(
            "run {d}/{d}  nodes {d}  time {d}ms  nps {d}",
            .{ index + 1, report.spec.repeats, run_record.nodes, run_record.time_ms, samples[index] },
        ))) return;
    }
    const ordered = samples[0..report.completed_runs];
    std.mem.sort(u64, ordered, {}, std.sort.asc(u64));
    const ebf = fixedDecimal(report.geomean_ebf_milli, 3);
    const top_share = fixedDecimal(engine.bench.topShareTenthsPercent(&report), 1);
    if (!offerText(shared, "")) return;
    if (!offerText(shared, "=========================")) return;
    if (!offerLine(shared, lineFmt("Nodes searched  : {d}", .{report.fingerprint_nodes}))) return;
    if (!offerLine(shared, lineFmt("Geomean EBF     : {s}", .{ebf.slice()}))) return;
    if (!offerLine(shared, lineFmt("Median nodes    : {d}", .{report.median_nodes}))) return;
    if (!offerLine(shared, lineFmt(
        "Top-pos share   : {s}%  ({d} nodes)",
        .{ top_share.slice(), report.maximum_nodes },
    ))) return;
    _ = offerLine(shared, lineFmt(
        "Nodes/second    : {d}   (best of {d}; median {d}, min {d})",
        .{ ordered[ordered.len - 1], report.spec.repeats, ordered[ordered.len / 2], ordered[0] },
    ));
}

const FixedDecimal = struct {
    bytes: [32]u8 = @splat(0),
    len: u8 = 0,

    fn slice(self: *const FixedDecimal) []const u8 {
        return self.bytes[0..self.len];
    }
};

fn fixedDecimal(scaled: u64, places: u8) FixedDecimal {
    std.debug.assert(places > 0 and places <= 9);
    var divisor: u64 = 1;
    for (0..places) |_| divisor *= 10;
    var result: FixedDecimal = .{};
    var writer = std.Io.Writer.fixed(&result.bytes);
    writer.print("{d}.", .{scaled / divisor}) catch unreachable;
    var remainder = scaled % divisor;
    var place = places;
    while (place > 0) : (place -= 1) {
        const digit_divisor = std.math.pow(u64, 10, place - 1);
        writer.writeByte(@intCast('0' + remainder / digit_divisor)) catch unreachable;
        remainder %= digit_divisor;
    }
    result.len = @intCast(writer.buffered().len);
    return result;
}

fn publishBestMove(shared: *Shared, result: Runtime.SearchResult) void {
    if (result.best_move) |best| {
        const text = chess.notation.format(best) catch return;
        if (result.completed) |completed| {
            if (completed.pv.length > 1) {
                const ponder = chess.notation.format(completed.pv.moves[1]) catch return;
                _ = offerLine(shared, lineFmt(
                    "bestmove {s} ponder {s}",
                    .{ text.slice(), ponder.slice() },
                ));
                return;
            }
        }
        _ = offerLine(shared, lineFmt("bestmove {s}", .{text.slice()}));
    } else {
        _ = offerText(shared, "bestmove (none)");
    }
}

fn rootMoveInfo(depth: u16, chess_move: chess.move.Move, number: u16) Line {
    const text = chess.notation.format(chess_move) catch @panic("root progress contains a non-chess move");
    return lineFmt(
        "info depth {d} currmove {s} currmovenumber {d}",
        .{ depth, text.slice(), number },
    );
}

/// `displayed_nodes` is the work of every searching thread. The iteration
/// itself keeps worker zero's own count, which the search and the clock policy
/// reason about, so only the reported figure changes with thread count.
fn completedIterationInfo(
    completed: search.types.CompletedIteration,
    tablebase_hits: u64,
    elapsed_ms: u64,
    displayed_nodes: u64,
    hashfull: u16,
    show_wdl: bool,
    wdl_material: u16,
) Line {
    std.debug.assert(completed.pv.length != 0);
    return searchInfo(.{
        .best_move = completed.pv.moves[0],
        .evidence = completed.evidence,
        .completed = completed,
        .termination = .depth_limit,
        .nodes = displayed_nodes,
        .tablebase_hits = tablebase_hits,
        .selective_depth = completed.selective_depth,
    }, elapsed_ms, hashfull, show_wdl, wdl_material);
}

fn infoWdl(result: Runtime.SearchResult, material: u16) score.Wdl {
    if (result.evidence.provenance == .terminal and !result.evidence.value.isMate()) {
        return .{ .win = 0, .draw = 1000, .loss = 0 };
    }
    return score.wdl(result.evidence.value, material);
}

/// Fields follow the order interfaces are used to reading: depth, seldepth,
/// multipv, score, optional wdl, then the counters, then the line itself.
/// `hashfull` is permille of table occupancy. `tbhits` is emitted only when
/// tablebases actually contributed, so a deployment without them shows the
/// same fields as before.
fn searchInfo(
    result: Runtime.SearchResult,
    elapsed_ms: u64,
    hashfull: u16,
    show_wdl: bool,
    wdl_material: u16,
) Line {
    const completed_depth: u16 = if (result.completed) |completed| completed.depth else 0;
    const nps = if (elapsed_ms == 0) result.nodes *| 1000 else (result.nodes *| 1000) / elapsed_ms;
    if (result.best_move == null) {
        var line: Line = .{};
        var writer = std.Io.Writer.fixed(&line.bytes);
        writer.print("info depth {d} score ", .{completed_depth}) catch @panic("search info exceeds its fixed buffer");
        if (result.evidence.value.isMate()) {
            writer.print("mate {d}", .{mateMoves(result.evidence.value)}) catch @panic("search info exceeds its fixed buffer");
        } else {
            writer.print("cp {d}", .{result.evidence.value.raw()}) catch @panic("search info exceeds its fixed buffer");
        }
        if (show_wdl) {
            const w = infoWdl(result, wdl_material);
            writer.print(" wdl {d} {d} {d}", .{ w.win, w.draw, w.loss }) catch @panic("search info exceeds its fixed buffer");
        }
        writer.print(" nodes {d} nps {d} hashfull {d} time {d}", .{ result.nodes, nps, hashfull, elapsed_ms }) catch @panic("search info exceeds its fixed buffer");
        line.len = @intCast(writer.buffered().len);
        return line;
    }

    var line: Line = .{};
    var writer = std.Io.Writer.fixed(&line.bytes);
    const selective_depth = if (result.completed) |completed| completed.selective_depth else result.selective_depth;
    const multi_pv: u16 = if (result.completed) |completed| completed.multi_pv else 1;
    writer.print("info depth {d} seldepth {d} multipv {d} score ", .{ completed_depth, selective_depth, multi_pv }) catch @panic("search info exceeds its fixed buffer");
    if (result.evidence.value.isMate()) {
        writer.print("mate {d}", .{mateMoves(result.evidence.value)}) catch @panic("search info exceeds its fixed buffer");
    } else {
        writer.print("cp {d}", .{result.evidence.value.raw()}) catch @panic("search info exceeds its fixed buffer");
    }
    switch (result.evidence.bound) {
        .exact => {},
        .lower => writer.writeAll(" lowerbound") catch @panic("search info exceeds its fixed buffer"),
        .upper => writer.writeAll(" upperbound") catch @panic("search info exceeds its fixed buffer"),
    }
    if (show_wdl) {
        const w = infoWdl(result, wdl_material);
        writer.print(" wdl {d} {d} {d}", .{ w.win, w.draw, w.loss }) catch @panic("search info exceeds its fixed buffer");
    }
    writer.print(" nodes {d} nps {d} hashfull {d}", .{ result.nodes, nps, hashfull }) catch @panic("search info exceeds its fixed buffer");
    if (result.tablebase_hits != 0) {
        writer.print(" tbhits {d}", .{result.tablebase_hits}) catch @panic("search info exceeds its fixed buffer");
    }
    writer.print(" time {d}", .{elapsed_ms}) catch @panic("search info exceeds its fixed buffer");
    writer.writeAll(" pv") catch @panic("search info exceeds its fixed buffer");
    if (result.completed) |completed| {
        for (completed.pv.slice()) |chess_move| {
            const text = chess.notation.format(chess_move) catch continue;
            writer.print(" {s}", .{text.slice()}) catch break;
        }
    } else if (result.best_move) |best| {
        const text = chess.notation.format(best) catch @panic("search published a non-chess move");
        writer.print(" {s}", .{text.slice()}) catch @panic("search info exceeds its fixed buffer");
    }
    line.len = @intCast(writer.buffered().len);
    return line;
}

fn publishPerft(shared: *Shared, depth: u16, divide_value: chess.perft.Divide) void {
    var divide = divide_value;
    sortDivide(&divide);
    for (divide.slice()) |entry| {
        const text = chess.notation.format(entry.chess_move) catch continue;
        if (!offerLine(shared, lineFmt(
            "info string perft move {s} nodes {d}",
            .{ text.slice(), entry.nodes },
        ))) return;
    }
    if (divide.completed) {
        _ = offerLine(shared, lineFmt("info string perft depth {d} nodes {d}", .{ depth, divide.total }));
    } else {
        _ = offerLine(shared, lineFmt(
            "info string perft depth {d} nodes {d} cancelled true",
            .{ depth, divide.total },
        ));
    }
}

fn sortDivide(divide: *chess.perft.Divide) void {
    var index: usize = 1;
    while (index < divide.count) : (index += 1) {
        const entry = divide.entries[index];
        var cursor = index;
        while (cursor > 0 and moveLess(entry.chess_move, divide.entries[cursor - 1].chess_move)) : (cursor -= 1) {
            divide.entries[cursor] = divide.entries[cursor - 1];
        }
        divide.entries[cursor] = entry;
    }
}

fn moveLess(lhs: chess.move.Move, rhs: chess.move.Move) bool {
    const lhs_text = chess.notation.format(lhs) catch return false;
    const rhs_text = chess.notation.format(rhs) catch return false;
    return std.mem.lessThan(u8, lhs_text.slice(), rhs_text.slice());
}

fn parseUnsigned(text: []const u8) ?u64 {
    if (text.len == 0) return null;
    for (text) |byte| if (!std.ascii.isDigit(byte)) return null;
    return std.fmt.parseInt(u64, text, 10) catch null;
}

/// Clamps negative GUI clock/increment integers (`-1`, `-500`, ...) to zero
/// while still rejecting malformed tokens, signs on non-digits, and u64 overflow.
fn parseClampedClock(text: []const u8) ?u64 {
    if (text.len > 1 and text[0] == '-') {
        _ = parseUnsigned(text[1..]) orelse return null;
        return 0;
    }
    return parseUnsigned(text);
}

fn parseSingleUnsigned(text: []const u8) ?u64 {
    var tokens = std.mem.tokenizeAny(u8, text, " \t");
    const value = tokens.next() orelse return null;
    if (tokens.next() != null) return null;
    return parseUnsigned(value);
}

fn monotonicNs(io: std.Io) u64 {
    const value = std.Io.Clock.awake.now(io).nanoseconds;
    if (value <= 0) return 0;
    return @intCast(@min(value, std.math.maxInt(u64)));
}

fn elapsedMilliseconds(received_ns: u64, completed_ns: u64) u64 {
    return (completed_ns -| received_ns) / std.time.ns_per_ms;
}

fn mateMoves(value: score.Score) i32 {
    const plies = value.mateDistance().?;
    return if (plies >= 0) @divTrunc(plies + 1, 2) else @divTrunc(plies, 2);
}

fn optionDeclaration(spec: options.Spec) Line {
    return switch (spec.kind) {
        .spin => |spin| lineFmt(
            "option name {s} type spin default {d} min {d} max {d}",
            .{ spec.name, spin.default, spin.min, spin.max },
        ),
        .check => |default| lineFmt(
            "option name {s} type check default {s}",
            .{ spec.name, if (default) "true" else "false" },
        ),
        .button => lineFmt("option name {s} type button", .{spec.name}),
        .string => |default| lineFmt(
            "option name {s} type string default {s}",
            .{ spec.name, default },
        ),
    };
}

fn lineText(text: []const u8) Line {
    std.debug.assert(text.len <= max_output_bytes);
    var result: Line = .{ .len = @intCast(text.len) };
    @memcpy(result.bytes[0..text.len], text);
    return result;
}

fn lineFmt(comptime format: []const u8, args: anytype) Line {
    var result: Line = .{};
    var writer = std.Io.Writer.fixed(&result.bytes);
    writer.print(format, args) catch @panic("protocol line exceeds its fixed buffer");
    result.len = @intCast(writer.buffered().len);
    return result;
}

fn offerText(shared: *Shared, text: []const u8) bool {
    return offerLine(shared, lineText(text));
}

fn offerLine(shared: *Shared, line: Line) bool {
    shared.output.putOne(shared.io, .{ .line = line }) catch |err| return outputRefused(shared, err);
    return true;
}

/// A refused offer ends the caller's output. Cancellation is signalled only at
/// the first cancelation point, and most callers treat a refused line as done
/// rather than propagating an error, so re-arm it: the controller's next
/// blocking point must observe the shutdown too instead of waiting again on a
/// queue nobody drains.
fn outputRefused(shared: *Shared, err: (std.Io.QueueClosedError || std.Io.Cancelable)) bool {
    switch (err) {
        error.Closed => {},
        error.Canceled => shared.io.recancel(),
    }
    return false;
}

/// Live root-move progress is advisory and may be superseded. Never let it fill
/// the bounded presenter queue at the expense of a required response such as
/// a completed iteration or `bestmove`; the progress slot will publish a newer
/// sample.
fn tryOfferInfoLine(shared: *Shared, line: Line) bool {
    const accepted = shared.output.put(shared.io, &.{.{ .line = line }}, 0) catch |err|
        return outputRefused(shared, err);
    return accepted == 1;
}

fn presenter(shared: *Shared) std.Io.Cancelable!void {
    defer shared.presenter_done.set(shared.io);
    var write_buffer: [max_output_bytes]u8 = undefined;
    // The presenter is the only stdout writer, so an unknown handle mode is
    // an initialization failure of the whole session, exactly like stdin.
    var stdout_file = streamingFile(std.Io.File.stdout()) catch return presenterFatal(shared);
    var file_writer = stdout_file.writer(shared.io, &write_buffer);
    const writer = &file_writer.interface;
    while (true) {
        const event = shared.output.getOne(shared.io) catch |err| switch (err) {
            error.Closed => return,
            error.Canceled => return error.Canceled,
        };
        switch (event) {
            .startup => |flushed| {
                if (shared.build_info.len != 0) {
                    writer.print(
                        "Manta {s} by Miloslav Macurek ({s})\n",
                        .{ shared.version, shared.build_info },
                    ) catch return presenterFailed(shared, &file_writer);
                } else {
                    writer.print(
                        "Manta {s} by Miloslav Macurek\n",
                        .{shared.version},
                    ) catch return presenterFailed(shared, &file_writer);
                }
                writer.flush() catch return presenterFailed(shared, &file_writer);
                flushed.set(shared.io);
            },
            .line => |line| {
                writer.print("{s}\n", .{line.slice()}) catch return presenterFailed(shared, &file_writer);
                writer.flush() catch return presenterFailed(shared, &file_writer);
            },
        }
    }
}

fn presenterFailed(shared: *Shared, file_writer: *std.Io.File.Writer) std.Io.Cancelable!void {
    if (file_writer.err) |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => {},
    };
    return presenterFatal(shared);
}

fn presenterFatal(shared: *Shared) std.Io.Cancelable!void {
    shared.fatal.store(true, .release);
    urgentCancel(shared);
    shared.shutdown.set(shared.io);
}

fn drainCommands(shared: *Shared) void {
    var buffer: [1]protocol.Command = undefined;
    while (true) {
        const count = shared.commands.get(shared.io, &buffer, 0) catch return;
        if (count == 0) return;
        if (buffer[0].raw) |raw| shared.allocator.free(raw);
    }
}

/// True when the event is set within the bound. A cancelled wait counts as
/// expired, so the caller proceeds to its bounded cancellation path.
fn waitDone(io: std.Io, event: *std.Io.Event, milliseconds: i64) bool {
    event.waitTimeout(io, timeoutMs(milliseconds)) catch return false;
    return true;
}

fn timeoutMs(milliseconds: i64) std.Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(milliseconds), .clock = .awake } };
}

test "go parsing rejects conflicting modes and preserves root restriction order" {
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parseStart(&root);
    try std.testing.expect(parseGo(&position, "go", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go movetime 10 wtime 100", 0, false) == .invalid);
    const parsed = parseGo(&position, "go depth 2 searchmoves e2e4 d2d4 e2e4", 7, false);
    const spec = parsed.job.normal;
    try std.testing.expect(spec.restricted);
    try std.testing.expectEqual(@as(usize, 2), spec.root_moves.count);
    try std.testing.expectEqual(@as(u16, 20), spec.legal_root_move_count);
    try std.testing.expectEqual(chess.move.Move.normal(.e2, .e4), spec.root_moves.slice()[0]);
}

test "go numeric and clock validation is transactional at u64 boundaries" {
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parseStart(&root);
    try std.testing.expect(parseGo(&position, "go nodes 0", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go depth 2 depth 3", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go nodes 18446744073709551616", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go btime 1000", 0, false) == .invalid);
    const zero_clock = parseGo(&position, "go wtime 0 btime 0", 11, false).job.normal;
    try std.testing.expectEqual(@as(u64, 0), zero_clock.time_input.?.clock.remaining_ms);
    try std.testing.expectEqual(@as(u64, 0), zero_clock.time_input.?.clock.game_ply);
    try std.testing.expectEqual(@as(u64, 11), zero_clock.received_ns);
    const clamped = parseGo(&position, "go depth 999999", 0, false).job.normal;
    try std.testing.expectEqual(@as(u16, chess.types.max_ply - 1), clamped.limits.depth);

    // Negative GUI clocks and increments clamp to zero without rejecting go.
    const neg_clock = parseGo(&position, "go wtime -150 btime -1 winc -25 binc -9999", 17, false).job.normal;
    try std.testing.expectEqual(@as(u64, 0), neg_clock.time_input.?.clock.remaining_ms);
    try std.testing.expectEqual(@as(u64, 0), neg_clock.time_input.?.clock.increment_ms);
    const opp_neg = parseGo(&position, "go wtime 5000 btime -42 winc 100 binc -10", 19, false).job.normal;
    try std.testing.expectEqual(@as(u64, 5000), opp_neg.time_input.?.clock.remaining_ms);
    try std.testing.expectEqual(@as(u64, 100), opp_neg.time_input.?.clock.increment_ms);
    // Malformed negative tokens and negative non-clock limits stay rejected.
    try std.testing.expect(parseGo(&position, "go wtime -", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go wtime -abc", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go wtime +100", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go movetime -10", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go depth -1", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go nodes -5", 0, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go movestogo -3", 0, false) == .invalid);
}

test "ponder parsing requires the active option and a game clock" {
    // UCI-005: ponder is a clock mode, not an alias for infinite or movetime.
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parseStart(&root);
    try std.testing.expect(parseGo(&position, "go ponder wtime 1000 btime 1000", 9, false) == .invalid);
    try std.testing.expect(parseGo(&position, "go ponder depth 2", 9, true) == .invalid);
    try std.testing.expect(parseGo(&position, "go ponder movetime 10", 9, true) == .invalid);
    const parsed = parseGo(&position, "go ponder wtime 1000 btime 1000 depth 2", 9, true).job.normal;
    try std.testing.expect(parsed.ponder);
    try std.testing.expectEqual(@as(u64, 9), parsed.received_ns);
    try std.testing.expect(parsed.time_input != null);
}

test "bench parsing freezes defaults, semantic caps, and one-thread scope" {
    const defaults = parseBench("bench").spec;
    try std.testing.expectEqual(@as(u16, 13), defaults.depth);
    try std.testing.expectEqual(@as(u16, 1), defaults.repeats);
    try std.testing.expectEqual(@as(u16, 1), defaults.threads);
    try std.testing.expectEqual(@as(u16, 5), parseBench("bench 5 2").spec.depth);
    try std.testing.expect(parseBench("bench 0") == .invalid);
    try std.testing.expect(parseBench("bench 1 17") == .invalid);
    try std.testing.expect(parseBench("bench 1 1 1") == .invalid);
}

test "setoption registry normalizes names and enforces active ranges" {
    try std.testing.expectEqual(@as(u64, 128), parseSetOption("setoption name hAsH value 128").hash);
    try std.testing.expectEqual(@as(u16, 4), parseSetOption("setoption name Threads value 4").threads);
    try std.testing.expect(parseSetOption("setoption name Threads value 0") == .invalid);
    try std.testing.expect(parseSetOption("setoption name Threads value 1025") == .invalid);
    try std.testing.expect(parseSetOption("setoption name Hash value 0") == .invalid);
    try std.testing.expect(parseSetOption("setoption name Clear Hash value now") == .invalid);
    try std.testing.expectEqual(@as(u64, 5000), parseSetOption("setoption name move   overhead value 5000").move_overhead);
    try std.testing.expect(parseSetOption("setoption name pOnDeR value TRUE").ponder);
    try std.testing.expect(!parseSetOption("setoption name Ponder value false").ponder);
    try std.testing.expect(parseSetOption("setoption name Ponder value maybe") == .invalid);
    try std.testing.expectEqual(@as(u16, 1), parseSetOption("setoption name MultiPV value 1").multi_pv);
    try std.testing.expectEqual(@as(u16, 256), parseSetOption("setoption name multipv value 256").multi_pv);
    try std.testing.expect(parseSetOption("setoption name MultiPV value 0") == .invalid);
    try std.testing.expect(parseSetOption("setoption name MultiPV value 257") == .invalid);
    try std.testing.expect(parseSetOption("setoption name UCI_ShowWDL value true").uci_show_wdl);
    try std.testing.expect(!parseSetOption("setoption name uci_showwdl value FALSE").uci_show_wdl);
    try std.testing.expect(parseSetOption("setoption name UCI_ShowWDL value yes") == .invalid);
    try std.testing.expect(!parseSetOption("setoption name Syzygy50MoveRule value false").syzygy_fifty_move_rule);
    try std.testing.expect(parseSetOption("setoption name Future Knob value 1") == .unknown);
    if (comptime search.params.tune_enabled) {
        const tuned = parseSetOption("setoption name probcutmargin value 125").search_param;
        try std.testing.expectEqual(search.params.Id.probcut_margin, tuned.id);
        try std.testing.expectEqual(@as(i32, 125), tuned.value);
        try std.testing.expect(parseSetOption("setoption name ProbCutMargin value 301") == .invalid);
        try std.testing.expect(parseSetOption("setoption name ProbCutMargin value noise") == .invalid);
    } else {
        try std.testing.expect(parseSetOption("setoption name ProbCutMargin value 125") == .unknown);
    }
    if (comptime engine.time.tune_enabled) {
        const tuned = parseSetOption("setoption name timeeffortresponse value 1250").time_param;
        try std.testing.expectEqual(engine.time.ParamId.effort_response, tuned.id);
        try std.testing.expectEqual(@as(i32, 1250), tuned.value);
        try std.testing.expect(parseSetOption("setoption name TimeEffortResponse value 2001") == .invalid);
    } else {
        try std.testing.expect(parseSetOption("setoption name TimeEffortResponse value 1250") == .unknown);
    }
}

test "live root information has the bounded UCI field contract" {
    // UCI-001/FUNC-004: reporting formats a legal encoded root move and its
    // ordinal without touching the position.
    const line = rootMoveInfo(4, chess.move.Move.normal(.e2, .e4), 3);
    try std.testing.expectEqualStrings(
        "info depth 4 currmove e2e4 currmovenumber 3",
        line.slice(),
    );
}

test "SyzygyPath preserves a whole path and spells unloading as <empty>" {
    // A tablebase path routinely contains spaces and platform separators, so
    // the value is the remainder of the line rather than a single token.
    // Splitting it would silently load the wrong directory or none at all.
    const spaced = parseSetOption("setoption name SyzygyPath value D:/chess/table bases/syzygy 345");
    try std.testing.expectEqualStrings("D:/chess/table bases/syzygy 345", spaced.syzygy_path.slice());
    const single = parseSetOption("setoption name syzygypath value /opt/syzygy");
    try std.testing.expectEqualStrings("/opt/syzygy", single.syzygy_path.slice());
    // UCI has no way to send an empty string, so `<empty>` is the unload token.
    try std.testing.expectEqualStrings("", parseSetOption("setoption name SyzygyPath value <empty>").syzygy_path.slice());
    try std.testing.expect(parseSetOption("setoption name SyzygyPath") == .invalid);
}

test "SyzygyPath survives a native Windows path unchanged" {
    // The value must reach the probe layer byte for byte. Routing it through
    // the diagnostic sanitizer would rewrite every backslash as a pair and cap
    // the path at 256 bytes, so a normal Windows path would silently load the
    // wrong directory or none at all.
    const windows = "setoption name SyzygyPath value D:\\chess\\tablebases\\syzygy3456";
    try std.testing.expectEqualStrings(
        "D:\\chess\\tablebases\\syzygy3456",
        parseSetOption(windows).syzygy_path.slice(),
    );
    // A path with spaces is also preserved whole rather than split or escaped.
    try std.testing.expectEqualStrings(
        "C:\\Program Files\\tb",
        parseSetOption("setoption name SyzygyPath value C:\\Program Files\\tb").syzygy_path.slice(),
    );
    // A path longer than the adapter accepts is refused rather than truncated.
    const long_value = "setoption name SyzygyPath value " ++ @as([engine.syzygy.max_path_len + 1]u8, @splat('x'));
    try std.testing.expect(parseSetOption(long_value) == .invalid);
}

test "SyzygyProbeDepth rejects values outside its advertised range" {
    // Spin values outside the advertised range are rejected, never clamped.
    try std.testing.expectEqual(@as(u16, 1), parseSetOption("setoption name SyzygyProbeDepth value 1").syzygy_probe_depth);
    try std.testing.expectEqual(@as(u16, 100), parseSetOption("setoption name syzygyprobedepth value 100").syzygy_probe_depth);
    try std.testing.expect(parseSetOption("setoption name SyzygyProbeDepth value 0") == .invalid);
    try std.testing.expect(parseSetOption("setoption name SyzygyProbeDepth value 101") == .invalid);
    try std.testing.expect(parseSetOption("setoption name SyzygyProbeDepth value deep") == .invalid);
    try std.testing.expect(parseSetOption("setoption name SyzygyProbeDepth") == .invalid);
}

test "position preparation is transactional and reports the offending move" {
    const allocator = std.testing.allocator;
    const invalid = try preparePosition(allocator, "position startpos moves e2e5");
    try std.testing.expect(invalid == .invalid);
    const prepared = try preparePosition(allocator, "position startpos moves e2e4 e7e5");
    var game = prepared.game;
    defer game.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), game.moves.len);
    try std.testing.expect(chess.state.isConsistent(&game.position));
}

test "mate output converts signed plies to UCI moves" {
    try std.testing.expectEqual(@as(i32, 2), mateMoves(score.Score.mateIn(3).?));
    try std.testing.expectEqual(@as(i32, -1), mateMoves(score.Score.matedIn(3).?));
    try std.testing.expectEqual(@as(i32, 0), mateMoves(score.Score.matedIn(0).?));
}

comptime {
    std.debug.assert(command_capacity > 0);
    std.debug.assert(output_capacity > 32);
    std.debug.assert(max_output_bytes >= protocol.max_diagnostic_bytes);
}

test "go that cannot allocate its search reports it and leaves the engine idle" {
    const io = std.testing.io;
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var state = try ControllerState.init(failing.allocator());
    defer state.deinit();
    try state.startWorker(io);

    var command_storage: [command_capacity]protocol.Command = undefined;
    var output_storage: [output_capacity]OutputEvent = undefined;
    var command_queue = std.Io.Queue(protocol.Command).init(&command_storage);
    var output_queue = std.Io.Queue(OutputEvent).init(&output_storage);
    var shutdown: std.Io.Event = .unset;
    var controller_done: std.Io.Event = .unset;
    var presenter_done: std.Io.Event = .unset;
    var shared: Shared = .{
        .io = io,
        .allocator = failing.allocator(),
        .version = "test",
        .build_info = "test",
        .transcript_hooks = false,
        .commands = &command_queue,
        .output = &output_queue,
        .shutdown = &shutdown,
        .controller_done = &controller_done,
        .presenter_done = &presenter_done,
    };

    failing.fail_index = failing.alloc_index;
    handleGo(&shared, &state, "go depth 1", 0);
    try std.testing.expect(state.active == null);
    try std.testing.expectEqual(@as(u64, 0), shared.active_epoch.load(.acquire));
    const event = try output_queue.getOne(io);
    try std.testing.expectEqualStrings("info string failed go: resource allocation failed", event.line.slice());

    // The same session accepts the next search once allocation succeeds.
    failing.fail_index = std.math.maxInt(usize);
    handleGo(&shared, &state, "go depth 1", 0);
    try std.testing.expect(state.active != null);
    finishActive(&shared, &state, false);
    try std.testing.expect(state.active == null);
}

/// Runs one search to completion on a fresh controller and returns every line
/// the session would present for it, in order.
fn testSearchOutput(threads: u16, go: []const u8, lines: []Line) !usize {
    const io = std.testing.io;
    var state = try ControllerState.init(std.testing.allocator);
    defer state.deinit();
    try state.startWorker(io);
    try state.resizeThreads(threads);

    var command_storage: [command_capacity]protocol.Command = undefined;
    var output_storage: [output_capacity]OutputEvent = undefined;
    var command_queue = std.Io.Queue(protocol.Command).init(&command_storage);
    var output_queue = std.Io.Queue(OutputEvent).init(&output_storage);
    var shutdown: std.Io.Event = .unset;
    var controller_done: std.Io.Event = .unset;
    var presenter_done: std.Io.Event = .unset;
    var shared: Shared = .{
        .io = io,
        .allocator = std.testing.allocator,
        .version = "test",
        .build_info = "test",
        .transcript_hooks = false,
        .commands = &command_queue,
        .output = &output_queue,
        .shutdown = &shutdown,
        .controller_done = &controller_done,
        .presenter_done = &presenter_done,
    };

    handleGo(&shared, &state, go, 0);
    try std.testing.expect(state.active != null);
    finishActive(&shared, &state, true);
    try std.testing.expect(state.active == null);

    var count: usize = 0;
    var buffer: [1]OutputEvent = undefined;
    while (try output_queue.get(io, &buffer, 0) == 1) {
        if (count == lines.len) return error.TooManyLines;
        lines[count] = buffer[0].line;
        count += 1;
    }
    return count;
}

fn isSearchDepthLine(line: []const u8) bool {
    return std.mem.startsWith(u8, line, "info depth ") and std.mem.find(u8, line, " currmove ") == null;
}

test "a depth-limited search publishes its last depth once at any thread count" {
    // Helpers add their nodes to the result only when the job finishes, so the
    // closing-line decision compares the main worker's own count; a search
    // that reached its depth limit has nothing left to report.
    for ([_]u16{ 4, 1 }) |threads| {
        var lines: [output_capacity]Line = undefined;
        const count = try testSearchOutput(threads, "go depth 6", &lines);
        var depth_six: usize = 0;
        var last_depth_six: usize = 0;
        for (lines[0..count], 0..) |*line, index| {
            if (isSearchDepthLine(line.slice()) and std.mem.startsWith(u8, line.slice(), "info depth 6 ")) {
                depth_six += 1;
                last_depth_six = index;
            }
        }
        try std.testing.expectEqual(@as(usize, 1), depth_six);
        try std.testing.expect(count != 0);
        try std.testing.expect(last_depth_six < count - 1);
        try std.testing.expect(std.mem.startsWith(u8, lines[count - 1].slice(), "bestmove "));
    }
}

test "a stopped one-thread search keeps its closing line with the final totals" {
    // A node-limited search ends inside an iteration: after the last completed
    // depth, the closing line repeats that depth with the nodes actually
    // searched, and `bestmove` follows. Live root-move lines may interleave.
    var lines: [output_capacity]Line = undefined;
    const count = try testSearchOutput(1, "go nodes 5000", &lines);
    try std.testing.expect(count != 0);
    try std.testing.expect(std.mem.startsWith(u8, lines[count - 1].slice(), "bestmove "));
    var depth_lines: [2][]const u8 = undefined;
    var found: usize = 0;
    var index = count - 1;
    while (index != 0 and found < depth_lines.len) {
        index -= 1;
        const line = lines[index].slice();
        if (isSearchDepthLine(line)) {
            depth_lines[found] = line;
            found += 1;
        }
    }
    try std.testing.expectEqual(depth_lines.len, found);
    const closing = depth_lines[0];
    const iteration = depth_lines[1];
    const depth_end = std.mem.findScalarPos(u8, iteration, "info depth ".len, ' ').?;
    try std.testing.expect(std.mem.startsWith(u8, closing, iteration[0 .. depth_end + 1]));
    try std.testing.expect(std.mem.find(u8, closing, " nodes 5000 ") != null);
    try std.testing.expect(std.mem.find(u8, iteration, " nodes 5000 ") == null);
}

test "streaming files follow the inherited handle's I/O mode" {
    // Issue #2 follow-up: fastchess hands the engine asynchronous pipes, and a
    // writer that believes such a pipe is synchronous dies inside the standard
    // library the first time a write cannot complete immediately. The detector
    // must report the asynchronous pipe as nonblocking and a plain anonymous
    // pipe as blocking, whatever the constructor assumed.
    if (comptime builtin.target.os.tag != .windows) return error.SkipZigTest;
    const windows = std.os.windows;
    const kernel32 = struct {
        extern "kernel32" fn CreateNamedPipeW(
            name: [*:0]const u16,
            open_mode: u32,
            pipe_mode: u32,
            max_instances: u32,
            out_buffer_size: u32,
            in_buffer_size: u32,
            default_timeout: u32,
            security_attributes: ?*anyopaque,
        ) callconv(.winapi) windows.HANDLE;
        extern "kernel32" fn CreateFileW(
            name: [*:0]const u16,
            desired_access: u32,
            share_mode: u32,
            security_attributes: ?*anyopaque,
            creation_disposition: u32,
            flags_and_attributes: u32,
            template: ?windows.HANDLE,
        ) callconv(.winapi) windows.HANDLE;
        extern "kernel32" fn CreatePipe(
            read_pipe: *windows.HANDLE,
            write_pipe: *windows.HANDLE,
            pipe_attributes: ?*anyopaque,
            size: u32,
        ) callconv(.winapi) windows.BOOL;
    };
    const pipe_access_duplex: u32 = 0x0000_0003;
    const file_flag_overlapped: u32 = 0x4000_0000;
    const pipe_type_byte: u32 = 0;
    const generic_read: u32 = 0x8000_0000;
    const generic_write: u32 = 0x4000_0000;
    const open_existing: u32 = 3;

    var name_utf8: [96]u8 = undefined;
    const name_text = try std.mem.print(
        &name_utf8,
        "\\\\.\\pipe\\manta-stream-mode-{d}",
        .{windows.GetCurrentProcessId()},
    );
    var name_utf16: [96:0]u16 = undefined;
    const name_len = try std.unicode.utf8ToUtf16Le(&name_utf16, name_text);
    name_utf16[name_len] = 0;

    const server = kernel32.CreateNamedPipeW(
        &name_utf16,
        pipe_access_duplex | file_flag_overlapped,
        pipe_type_byte,
        1,
        4096,
        4096,
        0,
        null,
    );
    try std.testing.expect(server != windows.INVALID_HANDLE_VALUE);
    defer windows.CloseHandle(server);
    const client = kernel32.CreateFileW(
        &name_utf16,
        generic_read | generic_write,
        0,
        null,
        open_existing,
        file_flag_overlapped,
        null,
    );
    try std.testing.expect(client != windows.INVALID_HANDLE_VALUE);
    defer windows.CloseHandle(client);

    // Both ends of the asynchronous pipe report asynchronous, even though the
    // constructor assumed synchronous.
    const asynchronous_client = try streamingFile(.{ .handle = client, .flags = .{ .nonblocking = false } });
    try std.testing.expect(asynchronous_client.flags.nonblocking);
    const asynchronous_server = try streamingFile(.{ .handle = server, .flags = .{ .nonblocking = false } });
    try std.testing.expect(asynchronous_server.flags.nonblocking);

    // An anonymous pipe is synchronous, and a wrong assumption the other way
    // is corrected too.
    var read_end: windows.HANDLE = undefined;
    var write_end: windows.HANDLE = undefined;
    try std.testing.expect(kernel32.CreatePipe(&read_end, &write_end, null, 4096) != .FALSE);
    defer windows.CloseHandle(read_end);
    defer windows.CloseHandle(write_end);
    const synchronous_write = try streamingFile(.{ .handle = write_end, .flags = .{ .nonblocking = true } });
    try std.testing.expect(!synchronous_write.flags.nonblocking);
}

test "a new search reports only its own work, never the previous search's" {
    // The helpers publish a readable copy of their node counts while they
    // poll. Left over from an earlier search, that copy would be added to the
    // first lines of the next one, which report before any helper has polled.
    const io = std.testing.io;
    var state = try ControllerState.init(std.testing.allocator);
    defer state.deinit();
    try state.startWorker(io);
    try state.resizeThreads(4);

    var command_storage: [command_capacity]protocol.Command = undefined;
    var output_storage: [output_capacity]OutputEvent = undefined;
    var command_queue = std.Io.Queue(protocol.Command).init(&command_storage);
    var output_queue = std.Io.Queue(OutputEvent).init(&output_storage);
    var shutdown: std.Io.Event = .unset;
    var controller_done: std.Io.Event = .unset;
    var presenter_done: std.Io.Event = .unset;
    var shared: Shared = .{
        .io = io,
        .allocator = std.testing.allocator,
        .version = "test",
        .build_info = "test",
        .transcript_hooks = false,
        .commands = &command_queue,
        .output = &output_queue,
        .shutdown = &shutdown,
        .controller_done = &controller_done,
        .presenter_done = &presenter_done,
    };

    const stale: u64 = 1_000_000_000;
    for (state.helpers) |*helper| helper.worker.published_nodes.store(stale, .monotonic);

    handleGo(&shared, &state, "go depth 8", 0);
    try std.testing.expect(state.active != null);
    const active = &state.active.?;
    if (!active.done.isSet()) active.done.waitUncancelable(io);

    // Every helper has published its final count, so the total is exact.
    var expected = active.worker.search.nodes;
    for (state.helpers) |*helper| expected += helper.worker.search.nodes;
    try std.testing.expectEqual(expected, Runtime.aggregateNodes(active));
    try std.testing.expect(expected < stale);

    // No published line carried the stale work either.
    drainSearchProgress(&shared, &state, active);
    var buffer: [1]OutputEvent = undefined;
    var lines: usize = 0;
    while (try output_queue.get(io, &buffer, 0) == 1) {
        const text = buffer[0].line.slice();
        if (!std.mem.startsWith(u8, text, "info depth ")) continue;
        const nodes_at = std.mem.find(u8, text, " nodes ") orelse continue;
        const rest = text[nodes_at + " nodes ".len ..];
        const end = std.mem.findScalar(u8, rest, ' ') orelse rest.len;
        const reported = try std.fmt.parseInt(u64, rest[0..end], 10);
        try std.testing.expect(reported < stale);
        lines += 1;
    }
    try std.testing.expect(lines != 0);
    finishActive(&shared, &state, false);
}

test "UCI session emits sorted MultiPV lines, optional WDL permille, and plays on negative clocks" {
    const io = std.testing.io;
    var state = try ControllerState.init(std.testing.allocator);
    defer state.deinit();
    try state.startWorker(io);

    var command_storage: [command_capacity]protocol.Command = undefined;
    var output_storage: [output_capacity]OutputEvent = undefined;
    var command_queue = std.Io.Queue(protocol.Command).init(&command_storage);
    var output_queue = std.Io.Queue(OutputEvent).init(&output_storage);
    var shutdown: std.Io.Event = .unset;
    var controller_done: std.Io.Event = .unset;
    var presenter_done: std.Io.Event = .unset;
    var shared: Shared = .{
        .io = io,
        .allocator = std.testing.allocator,
        .version = "test",
        .build_info = "test",
        .transcript_hooks = false,
        .commands = &command_queue,
        .output = &output_queue,
        .shutdown = &shutdown,
        .controller_done = &controller_done,
        .presenter_done = &presenter_done,
    };

    try handleSetOption(&shared, &state, "setoption name MultiPV value 3");
    try handleSetOption(&shared, &state, "setoption name UCI_ShowWDL value true");
    try std.testing.expectEqual(@as(u16, 3), state.multi_pv);
    try std.testing.expect(state.show_wdl);

    handleGo(&shared, &state, "go depth 3", 0);
    try std.testing.expect(state.active != null);
    finishActive(&shared, &state, true);

    var buffer: [1]OutputEvent = undefined;
    var multipv_seen: [3]usize = .{ 0, 0, 0 };
    var saw_bestmove = false;
    while (try output_queue.get(io, &buffer, 0) == 1) {
        const text = buffer[0].line.slice();
        if (std.mem.startsWith(u8, text, "bestmove ")) {
            saw_bestmove = true;
            continue;
        }
        if (!isSearchDepthLine(text)) continue;
        // Every MultiPV line must include `multipv <1..3>` and `wdl <W> <D> <L>` summing to 1000.
        const mpv_at = std.mem.find(u8, text, " multipv ") orelse return error.MissingMultiPv;
        const mpv_rest = text[mpv_at + " multipv ".len ..];
        const mpv_end = std.mem.findScalar(u8, mpv_rest, ' ') orelse mpv_rest.len;
        const mpv_idx = try std.fmt.parseInt(usize, mpv_rest[0..mpv_end], 10);
        try std.testing.expect(mpv_idx >= 1 and mpv_idx <= 3);
        multipv_seen[mpv_idx - 1] += 1;

        const wdl_at = std.mem.find(u8, text, " wdl ") orelse return error.MissingWdl;
        var wdl_tokens = std.mem.tokenizeScalar(u8, text[wdl_at + " wdl ".len ..], ' ');
        const w = try std.fmt.parseInt(u16, wdl_tokens.next().?, 10);
        const d = try std.fmt.parseInt(u16, wdl_tokens.next().?, 10);
        const l = try std.fmt.parseInt(u16, wdl_tokens.next().?, 10);
        try std.testing.expectEqual(@as(u16, 1000), w + d + l);
    }
    try std.testing.expect(saw_bestmove);
    try std.testing.expectEqual(@as(usize, 3), multipv_seen[0]);
    try std.testing.expectEqual(@as(usize, 3), multipv_seen[1]);
    try std.testing.expectEqual(@as(usize, 3), multipv_seen[2]);

    // Disabling UCI_ShowWDL omits `wdl`, and negative clocks still produce a legal bestmove.
    try handleSetOption(&shared, &state, "setoption name MultiPV value 1");
    try handleSetOption(&shared, &state, "setoption name UCI_ShowWDL value false");
    handleGo(&shared, &state, "go wtime -100 btime -50", 0);
    try std.testing.expect(state.active != null);
    finishActive(&shared, &state, true);

    var saw_neg_bestmove = false;
    while (try output_queue.get(io, &buffer, 0) == 1) {
        const text = buffer[0].line.slice();
        try std.testing.expect(std.mem.find(u8, text, " wdl ") == null);
        if (std.mem.startsWith(u8, text, "bestmove ")) saw_neg_bestmove = true;
    }
    try std.testing.expect(saw_neg_bestmove);
}
