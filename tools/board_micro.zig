//! Cross-engine board microbenchmark (`cross-engine-board-v3`) for Manta.
//!
//! Times each board primitive alone over a frozen corpus of real game
//! positions (`tests/data/board_micro_positions.fen`) with precomputed inputs
//! and semantic oracle validation so Manta can be priced head-to-head against
//! Stockfish, Basilisk, Rarog, and Pawnocchio on identical work.
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;

const see_values = chess.see.PieceValues{
    .pawn = 100,
    .knight = 300,
    .bishop = 300,
    .rook = 500,
    .queen = 900,
    .king = 20_000,
};

const PositionSlot = struct {
    root: chess.position.PositionState,
    child: chess.position.PositionState,
    position: chess.position.Position,
};

const MoveEntry = struct {
    board_index: u32,
    chess_move: chess.move.Move,
};

const PerftRoot = struct {
    root: chess.position.PositionState,
    position: chess.position.Position,
    depth: u16,
};

const Oracle = struct {
    positions: u64 = 0,
    legal: u64 = 0,
    tactical: u64 = 0,
    checking: u64 = 0,
    present: bool = false,
};

const Inputs = struct {
    slots: []PositionSlot,
    legal: []chess.position.MoveList,
    all_moves: []MoveEntry,
    captures: []MoveEntry,
    quiets: []MoveEntry,
    table_moves: []MoveEntry,
    not_in_check: []u32,
    perft_roots: [3]PerftRoot,
    perft_states: [8]chess.position.PositionState,
    oracle: Oracle,

    fn init(allocator: std.mem.Allocator, io: std.Io, fen_path: []const u8) !Inputs {
        const text = try std.Io.Dir.cwd().readFileAlloc(io, fen_path, allocator, .limited(4 * 1024 * 1024));
        var fens: std.ArrayList([]const u8) = .empty;
        var oracle: Oracle = .{};

        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trimEnd(u8, raw_line, "\r \t");
            if (line.len == 0) continue;
            if (std.mem.startsWith(u8, line, "# Oracle:")) {
                parseOracleLine(line, &oracle);
                continue;
            }
            if (line[0] == '#') continue;
            try fens.append(allocator, line);
        }

        const count = fens.items.len;
        const slots = try allocator.alloc(PositionSlot, count);
        const legal = try allocator.alloc(chess.position.MoveList, count);
        var all_moves: std.ArrayList(MoveEntry) = .empty;
        var captures: std.ArrayList(MoveEntry) = .empty;
        var quiets: std.ArrayList(MoveEntry) = .empty;
        var not_in_check: std.ArrayList(u32) = .empty;

        for (fens.items, 0..) |fen_text, idx| {
            slots[idx].root = .{};
            slots[idx].child = .{};
            slots[idx].position = try chess.fen.parse(fen_text, &slots[idx].root);
            slots[idx].position.rebind(&slots[idx].root);
            if (!chess.state.isConsistent(&slots[idx].position)) return error.InconsistentPosition;

            legal[idx] = chess.position.MoveList.init();
            chess.movegen.generate(.all, &slots[idx].position, &legal[idx]);
            if (slots[idx].position.current.checkers == 0) {
                try not_in_check.append(allocator, @intCast(idx));
            }
            for (legal[idx].slice()) |m| {
                const entry = MoveEntry{ .board_index = @intCast(idx), .chess_move = m };
                try all_moves.append(allocator, entry);
                if (chess.movegen.isTactical(&slots[idx].position, m)) {
                    try captures.append(allocator, entry);
                } else {
                    try quiets.append(allocator, entry);
                }
            }
        }

        var table_moves: std.ArrayList(MoveEntry) = .empty;
        for (0..count) |idx| {
            const other = (idx + 1) % count;
            for (legal[idx].slice()) |m| {
                try table_moves.append(allocator, .{ .board_index = @intCast(idx), .chess_move = m });
            }
            for (legal[other].slice()) |m| {
                try table_moves.append(allocator, .{ .board_index = @intCast(idx), .chess_move = m });
            }
        }

        var result = Inputs{
            .slots = slots,
            .legal = legal,
            .all_moves = try all_moves.toOwnedSlice(allocator),
            .captures = try captures.toOwnedSlice(allocator),
            .quiets = try quiets.toOwnedSlice(allocator),
            .table_moves = try table_moves.toOwnedSlice(allocator),
            .not_in_check = try not_in_check.toOwnedSlice(allocator),
            .perft_roots = undefined,
            .perft_states = undefined,
            .oracle = oracle,
        };

        const perft_specs = [_]struct { fen: []const u8, depth: u16 }{
            .{ .fen = chess.fen.start_position, .depth = 4 },
            .{ .fen = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", .depth = 3 },
            .{ .fen = "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", .depth = 5 },
        };
        for (perft_specs, 0..) |spec, idx| {
            result.perft_roots[idx].root = .{};
            result.perft_roots[idx].position = try chess.fen.parse(spec.fen, &result.perft_roots[idx].root);
            result.perft_roots[idx].depth = spec.depth;
        }
        return result;
    }

    /// Rebind every internal `Position.current` pointer to its owned `root` slot
    /// after the `Inputs` struct reaches its final stack address.
    fn bindPointers(self: *Inputs) void {
        for (self.slots) |*slot| {
            slot.position.rebind(&slot.root);
        }
        for (&self.perft_roots) |*pr| {
            pr.position.rebind(&pr.root);
        }
    }
};

fn parseOracleLine(line: []const u8, oracle: *Oracle) void {
    var tokens = std.mem.tokenizeScalar(u8, line, ' ');
    var found: u8 = 0;
    while (tokens.next()) |tok| {
        if (std.mem.eql(u8, tok, "positions")) {
            if (tokens.next()) |v| {
                oracle.positions = std.fmt.parseInt(u64, v, 10) catch return;
                found |= 1;
            }
        } else if (std.mem.eql(u8, tok, "legal")) {
            if (tokens.next()) |v| {
                oracle.legal = std.fmt.parseInt(u64, v, 10) catch return;
                found |= 2;
            }
        } else if (std.mem.eql(u8, tok, "tactical")) {
            if (tokens.next()) |v| {
                oracle.tactical = std.fmt.parseInt(u64, v, 10) catch return;
                found |= 4;
            }
        } else if (std.mem.eql(u8, tok, "checking")) {
            if (tokens.next()) |v| {
                oracle.checking = std.fmt.parseInt(u64, v, 10) catch return;
                found |= 8;
            }
        }
    }
    oracle.present = (found == 15);
}

const Pass = struct {
    ops: u64,
    sum: u64,
};

const ColumnId = enum {
    legal_gen,
    capture_gen,
    quiet_gen,
    staged_gen,
    make_unmake,
    see_captures,
    see_quiets,
    table_move_test,
    board_perft,
    gives_check,

    fn name(self: ColumnId) []const u8 {
        return @tagName(self);
    }

    fn unit(self: ColumnId) []const u8 {
        return switch (self) {
            .legal_gen, .capture_gen, .quiet_gen, .staged_gen => "positions",
            .make_unmake, .see_captures, .see_quiets, .table_move_test, .gives_check => "moves",
            .board_perft => "leaves",
        };
    }
};

fn runColumn(comptime id: ColumnId, inputs: *Inputs) Pass {
    return switch (id) {
        .legal_gen => legalGen(inputs),
        .capture_gen => captureGen(inputs),
        .quiet_gen => quietGen(inputs),
        .staged_gen => stagedGen(inputs),
        .make_unmake => makeUnmake(inputs),
        .see_captures => seeCaptures(inputs),
        .see_quiets => seeQuiets(inputs),
        .table_move_test => tableMoveTest(inputs),
        .board_perft => boardPerft(inputs),
        .gives_check => givesCheck(inputs),
    };
}

fn runColumnRuntime(id: ColumnId, inputs: *Inputs) Pass {
    return switch (id) {
        inline else => |col| runColumn(col, inputs),
    };
}

fn legalGen(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    var ml = chess.position.MoveList.init();
    for (inputs.slots) |*slot| {
        chess.movegen.generate(.all, &slot.position, &ml);
        std.mem.doNotOptimizeAway(&ml);
        ops += 1;
        const last: u64 = if (ml.count != 0) ml.moves[ml.count - 1].raw() else 0;
        sum = sum *% 31 +% ml.count +% last;
    }
    return .{ .ops = ops, .sum = sum };
}

fn captureGen(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    var ml = chess.position.MoveList.init();
    for (inputs.slots) |*slot| {
        chess.movegen.generate(.tacticals, &slot.position, &ml);
        std.mem.doNotOptimizeAway(&ml);
        ops += 1;
        const last: u64 = if (ml.count != 0) ml.moves[ml.count - 1].raw() else 0;
        sum = sum *% 31 +% ml.count +% last;
    }
    return .{ .ops = ops, .sum = sum };
}

fn quietGen(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    var ml = chess.position.MoveList.init();
    for (inputs.not_in_check) |idx| {
        chess.movegen.generate(.non_tactical_quiets, &inputs.slots[idx].position, &ml);
        std.mem.doNotOptimizeAway(&ml);
        ops += 1;
        const last: u64 = if (ml.count != 0) ml.moves[ml.count - 1].raw() else 0;
        sum = sum *% 31 +% ml.count +% last;
    }
    return .{ .ops = ops, .sum = sum };
}

fn stagedGen(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    var caps = chess.position.MoveList.init();
    var quiets = chess.position.MoveList.init();
    for (inputs.slots) |*slot| {
        chess.movegen.generate(.tacticals, &slot.position, &caps);
        chess.movegen.generate(.non_tactical_quiets, &slot.position, &quiets);
        std.mem.doNotOptimizeAway(&caps);
        std.mem.doNotOptimizeAway(&quiets);
        ops += 1;
        sum = sum *% 31 +% caps.count *% 256 +% quiets.count;
    }
    return .{ .ops = ops, .sum = sum };
}

fn makeUnmake(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (inputs.all_moves) |entry| {
        const slot = &inputs.slots[entry.board_index];
        chess.transition.makeMove(&slot.position, entry.chess_move, &slot.child);
        const key = slot.position.current.key;
        const checkers = slot.position.current.checkers;
        std.mem.doNotOptimizeAway(key);
        sum +%= key ^ checkers;
        chess.transition.unmakeMove(&slot.position, entry.chess_move);
        ops += 1;
    }
    return .{ .ops = ops, .sum = sum };
}

fn seeCaptures(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (inputs.captures) |entry| {
        const r = chess.see.atLeast(&inputs.slots[entry.board_index].position, entry.chess_move, 0, see_values);
        std.mem.doNotOptimizeAway(r);
        sum = sum *% 3 +% @intFromBool(r);
        ops += 1;
    }
    return .{ .ops = ops, .sum = sum };
}

fn seeQuiets(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (inputs.quiets) |entry| {
        const r = chess.see.atLeast(&inputs.slots[entry.board_index].position, entry.chess_move, -75, see_values);
        std.mem.doNotOptimizeAway(r);
        sum = sum *% 3 +% @intFromBool(r);
        ops += 1;
    }
    return .{ .ops = ops, .sum = sum };
}

fn tableMoveTest(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (inputs.table_moves) |entry| {
        const r = chess.movegen.isLegal(&inputs.slots[entry.board_index].position, entry.chess_move);
        std.mem.doNotOptimizeAway(r);
        sum = sum *% 3 +% @intFromBool(r);
        ops += 1;
    }
    return .{ .ops = ops, .sum = sum };
}

fn boardPerft(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (&inputs.perft_roots) |*pr| {
        const n = chess.perft.count(&pr.position, pr.depth, &inputs.perft_states) catch unreachable;
        ops += n;
        sum = sum *% 1_000_003 +% n;
    }
    return .{ .ops = ops, .sum = sum };
}

fn givesCheck(inputs: *Inputs) Pass {
    var ops: u64 = 0;
    var sum: u64 = 0;
    for (inputs.all_moves) |entry| {
        const r = chess.movegen.givesCheck(&inputs.slots[entry.board_index].position, entry.chess_move);
        std.mem.doNotOptimizeAway(r);
        sum = sum *% 3 +% @intFromBool(r);
        ops += 1;
    }
    return .{ .ops = ops, .sum = sum };
}

const Options = struct {
    fen_path: []const u8,
    samples: usize = 15,
    sample_ms: f64 = 200.0,
    only: ?[]const u8 = null,
    preflight_only: bool = false,
};

fn parseOptions(args: []const []const u8) !Options {
    if (args.len < 2) return error.MissingFenFile;
    var opts = Options{ .fen_path = args[1] };
    var idx: usize = 2;
    while (idx < args.len) : (idx += 1) {
        if (std.mem.eql(u8, args[idx], "--samples") and idx + 1 < args.len) {
            idx += 1;
            opts.samples = try std.fmt.parseInt(usize, args[idx], 10);
        } else if (std.mem.eql(u8, args[idx], "--sample-ms") and idx + 1 < args.len) {
            idx += 1;
            opts.sample_ms = try std.fmt.parseFloat(f64, args[idx]);
        } else if (std.mem.eql(u8, args[idx], "--columns") and idx + 1 < args.len) {
            idx += 1;
            opts.only = args[idx];
        } else if (std.mem.eql(u8, args[idx], "--preflight-only")) {
            opts.preflight_only = true;
        } else {
            return error.UnknownArgument;
        }
    }
    if (opts.samples < 3 or opts.sample_ms <= 0.0) return error.InvalidSampleArgs;
    return opts;
}

fn columnSelected(only: ?[]const u8, col_name: []const u8) bool {
    const filter = only orelse return true;
    var it = std.mem.splitScalar(u8, filter, ',');
    while (it.next()) |tok| {
        if (std.mem.eql(u8, tok, col_name)) return true;
    }
    return false;
}

fn median(values: []const f64, scratch: []f64) f64 {
    @memcpy(scratch[0..values.len], values);
    std.mem.sort(f64, scratch[0..values.len], {}, std.sort.asc(f64));
    const n = values.len;
    return if (n % 2 == 1) scratch[n / 2] else 0.5 * (scratch[n / 2 - 1] + scratch[n / 2]);
}

const ColumnState = struct {
    id: ColumnId,
    expected: Pass = .{ .ops = 0, .sum = 0 },
    passes: u64 = 1,
    samples: []f64 = &.{},
};

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    const opts = parseOptions(args) catch |err| {
        std.debug.print(
            "board_micro: {s}\nusage: manta-board-micro <positions.fen> [--samples N] [--sample-ms MS] [--columns a,b] [--preflight-only]\n",
            .{@errorName(err)},
        );
        return 2;
    };

    var out_buf: [8192]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &out_buf);
    const out = &stdout_writer.interface;

    var inputs = try Inputs.init(alloc, init.io, opts.fen_path);
    inputs.bindPointers();

    const all_ids = std.enums.values(ColumnId);
    var columns: std.ArrayList(ColumnState) = .empty;
    for (all_ids) |id| {
        if (columnSelected(opts.only, id.name())) {
            try columns.append(alloc, .{
                .id = id,
                .samples = try alloc.alloc(f64, opts.samples),
            });
        }
    }
    if (columns.items.len == 0) {
        std.debug.print("no column matches filter\n", .{});
        return 2;
    }

    try out.print("profile: cross-engine-board-v3\n", .{});
    try out.print(
        "positions: {d} ({d} legal moves, {d} capture-stage, {d} quiet, {d} table-move candidates)\n",
        .{
            inputs.slots.len,
            inputs.all_moves.len,
            inputs.captures.len,
            inputs.quiets.len,
            inputs.table_moves.len,
        },
    );

    var ok = true;
    for (columns.items) |*col| {
        col.expected = runColumnRuntime(col.id, &inputs);
        const again = runColumnRuntime(col.id, &inputs);
        if (again.ops != col.expected.ops or again.sum != col.expected.sum) {
            std.debug.print("preflight: {s} is not repeatable\n", .{col.id.name()});
            ok = false;
        }
        try out.print(
            "work {s: <16} {d: >10} {s: <9} checksum {x:0>16}\n",
            .{ col.id.name(), col.expected.ops, col.id.unit(), col.expected.sum },
        );
    }

    // Engine-independent semantic counts (CONTRACT.md).
    var checking: u64 = 0;
    for (inputs.all_moves) |entry| {
        const slot = &inputs.slots[entry.board_index];
        const predicted = chess.movegen.givesCheck(&slot.position, entry.chess_move);
        chess.transition.makeMove(&slot.position, entry.chess_move, &slot.child);
        const actual = slot.position.current.checkers != 0;
        chess.transition.unmakeMove(&slot.position, entry.chess_move);
        if (predicted != actual) {
            std.debug.print(
                "preflight: givesCheck disagrees on board {d} move {x}\n",
                .{ entry.board_index, entry.chess_move.raw() },
            );
            ok = false;
            break;
        }
        if (actual) checking += 1;
    }
    var see_true: u64 = 0;
    for (inputs.captures) |entry| {
        if (chess.see.atLeast(&inputs.slots[entry.board_index].position, entry.chess_move, 0, see_values)) {
            see_true += 1;
        }
    }
    var tactical_generated: u64 = 0;
    var ml = chess.position.MoveList.init();
    for (inputs.slots) |*slot| {
        chess.movegen.generate(.tacticals, &slot.position, &ml);
        tactical_generated += ml.count;
    }
    var quiet_legal: u64 = 0;
    var quiet_generated: u64 = 0;
    for (inputs.not_in_check) |idx| {
        for (inputs.legal[idx].slice()) |m| {
            if (!chess.movegen.isTactical(&inputs.slots[idx].position, m)) quiet_legal += 1;
        }
        chess.movegen.generate(.non_tactical_quiets, &inputs.slots[idx].position, &ml);
        quiet_generated += ml.count;
    }
    const perft_pass = boardPerft(&inputs);

    try out.print("semantic positions {d}\n", .{inputs.slots.len});
    try out.print("semantic legal {d}\n", .{inputs.all_moves.len});
    try out.print("semantic tactical {d}\n", .{tactical_generated});
    try out.print("semantic checking {d}\n", .{checking});
    try out.print("semantic see_ge0 {d}\n", .{see_true});
    try out.print("semantic perft {d}\n", .{perft_pass.ops});
    try out.print("semantic quiet_positions {d}\n", .{inputs.not_in_check.len});
    try out.print("semantic quiet {d}\n", .{quiet_legal});
    if (tactical_generated != inputs.captures.len) {
        try out.print("noncomparable capture_gen {d} of {d}\n", .{ tactical_generated, inputs.captures.len });
    }
    if (quiet_generated != quiet_legal) {
        try out.print("noncomparable quiet_gen {d} of {d}\n", .{ quiet_generated, quiet_legal });
    }

    if (!inputs.oracle.present) {
        std.debug.print("preflight: {s} has no oracle line\n", .{opts.fen_path});
        ok = false;
    } else if (inputs.oracle.positions != inputs.slots.len or
        inputs.oracle.legal != inputs.all_moves.len or
        inputs.oracle.tactical != inputs.captures.len or
        inputs.oracle.checking != checking)
    {
        std.debug.print("preflight: board disagrees with oracle counts\n", .{});
        ok = false;
    }

    // Verify all boards restored cleanly.
    for (inputs.slots) |*slot| {
        if (slot.position.current != &slot.root or !chess.state.isConsistent(&slot.position)) {
            std.debug.print("preflight: board state not restored\n", .{});
            ok = false;
            break;
        }
    }
    if (!ok) {
        try out.flush();
        return 1;
    }
    try out.print("preflight: PASS\n", .{});
    if (opts.preflight_only) {
        try out.flush();
        return 0;
    }

    const sample_ns: i128 = @intFromFloat(opts.sample_ms * @as(f64, std.time.ns_per_ms));
    for (columns.items) |*col| {
        const t0 = std.Io.Clock.awake.now(init.io).nanoseconds;
        var passes: u64 = 0;
        while (std.Io.Clock.awake.now(init.io).nanoseconds - t0 < sample_ns) {
            std.mem.doNotOptimizeAway(runColumnRuntime(col.id, &inputs).sum);
            passes += 1;
        }
        col.passes = @max(@as(u64, 1), passes);
    }

    try out.print("samples: {d} round-robin, about {d:.0} ms each\n", .{ opts.samples, opts.sample_ms });
    for (0..opts.samples) |s| {
        for (columns.items) |*col| {
            var ops: u64 = 0;
            var sum: u64 = 0;
            const t0 = std.Io.Clock.awake.now(init.io).nanoseconds;
            switch (col.id) {
                inline else => |cid| {
                    var k: u64 = 0;
                    while (k < col.passes) : (k += 1) {
                        const p = runColumn(cid, &inputs);
                        ops += p.ops;
                        sum ^= p.sum +% k;
                    }
                },
            }
            const elapsed_ns = std.Io.Clock.awake.now(init.io).nanoseconds - t0;
            std.mem.doNotOptimizeAway(sum);
            if (ops != col.expected.ops * col.passes or elapsed_ns <= 0) {
                std.debug.print("sample {d}: {s} invalid measurement\n", .{ s, col.id.name() });
                try out.flush();
                return 1;
            }
            const ns_per_op = @as(f64, @floatFromInt(elapsed_ns)) / @as(f64, @floatFromInt(ops));
            col.samples[s] = ns_per_op;
            try out.print("sample {d: >2} {s: <16} {d: >10.3} ns/op\n", .{ s, col.id.name(), ns_per_op });
        }
    }

    const scratch = try alloc.alloc(f64, opts.samples);
    const dev = try alloc.alloc(f64, opts.samples);
    try out.print("\n{s: <16} {s: >12} {s: >10} {s: >8} {s: >12}\n", .{ "column", "median ns/op", "MAD ns", "MAD %", "passes/sample" });
    for (columns.items) |col| {
        const med = median(col.samples, scratch);
        for (col.samples, dev) |val, *d| d.* = @abs(val - med);
        const mad = median(dev, scratch);
        const mad_pct = if (med == 0) 0 else 100.0 * mad / med;
        try out.print(
            "{s: <16} {d: >12.3} {d: >10.3} {d: >7.2}% {d: >12}\n",
            .{ col.id.name(), med, mad, mad_pct, col.passes },
        );
    }
    try out.flush();
    return 0;
}

test "board_micro parses options and oracle line" {
    const opts = try parseOptions(&.{ "manta-board-micro", "tests/data/board_micro_positions.fen", "--preflight-only", "--samples", "5" });
    try std.testing.expect(opts.preflight_only);
    try std.testing.expectEqual(@as(usize, 5), opts.samples);
    var oracle: Oracle = .{};
    parseOracleLine("# Oracle: positions 512 legal 14085 tactical 927 checking 657", &oracle);
    try std.testing.expect(oracle.present);
    try std.testing.expectEqual(@as(u64, 512), oracle.positions);
    try std.testing.expectEqual(@as(u64, 14085), oracle.legal);
    try std.testing.expectEqual(@as(u64, 927), oracle.tactical);
    try std.testing.expectEqual(@as(u64, 657), oracle.checking);
}
