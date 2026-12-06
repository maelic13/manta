//! Real-search board-operation replay benchmark for Manta.
//!
//! Adapted from Basilisk's `tests/board_replay.cpp`: replays the exact board
//! operations Manta's real `bench` search performed, in order and with exact
//! arguments, on one production `Position` with preallocated `PositionState`
//! stack. Supports `--verify`, `--plant OP` live-wire falsification, class
//! filtering (`--classes`), and `--stub` dispatch-control bracketing.
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;
const board_trace = manta.search.board_trace;
const Op = board_trace.Op;
const Rec = board_trace.Rec;
const hce_see_values = manta.eval.hce.Hce.see_values;

inline fn mix(cs: u64, v: u64) u64 {
    return std.math.rotl(u64, cs, 1) ^ v;
}

const Mode = enum { timing, verify, stub };

fn StubFn(comptime k: u64) type {
    return struct {
        noinline fn call(cs: u64, r: Rec) u64 {
            const arg_u: u32 = @bitCast(r.arg);
            return mix(cs, @as(u64, r.move) *% k +% @as(u64, arg_u) +% r.aux);
        }
    };
}

const Mismatch = struct {
    failed: bool = false,
    index: usize = 0,
    expected: u64 = 0,
    actual: u64 = 0,
    what: []const u8 = "",
};

const ReplayState = struct {
    root_state: chess.position.PositionState = .{},
    ply_states: [chess.types.max_ply + 4]chess.position.PositionState = @splat(.{}),
    position: chess.position.Position = undefined,
    depth: usize = 0,
    moves: chess.position.MoveList = chess.position.MoveList.init(),
};

fn runReplay(
    comptime mode: Mode,
    recs: []const Rec,
    fens: []const []const u8,
    st: *ReplayState,
    en: *const [Op.count]bool,
    mm: ?*Mismatch,
    by_op: ?*[Op.count]u64,
) u64 {
    var cs: u64 = 0;
    for (recs, 0..) |r, idx| {
        const op: Op = @fromBackingInt(@intCast(r.op));
        if (comptime mode == .verify) {
            by_op.?[r.op] += 1;
        }
        if (comptime mode == .stub) {
            cs = switch (op) {
                .none => StubFn(3).call(cs, r),
                .root => StubFn(5).call(cs, r),
                .make => StubFn(7).call(cs, r),
                .unmake => StubFn(11).call(cs, r),
                .null_make => StubFn(13).call(cs, r),
                .null_unmake => StubFn(17).call(cs, r),
                .gen_all => StubFn(19).call(cs, r),
                .gen_tacticals => StubFn(23).call(cs, r),
                .gen_quiets => StubFn(29).call(cs, r),
                .gen_captures => StubFn(31).call(cs, r),
                .gen_quiet_checks => StubFn(37).call(cs, r),
                .see => StubFn(41).call(cs, r),
                .gives_direct_check => StubFn(43).call(cs, r),
                .is_legal => StubFn(47).call(cs, r),
                .is_search_draw => StubFn(53).call(cs, r),
            };
            continue;
        }

        switch (op) {
            .root => {
                const fen_idx: usize = @as(u32, @bitCast(r.arg));
                st.root_state = .{};
                st.position = chess.fen.parse(fens[fen_idx], &st.root_state) catch unreachable;
                st.position.rebind(&st.root_state);
                st.depth = 0;
                if (comptime mode == .verify) {
                    if (!chess.state.isConsistent(&st.position)) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = 1, .actual = 0, .what = "consistent root" };
                        return cs;
                    }
                }
                cs = mix(cs, st.position.current.key);
            },
            .make => {
                const m = chess.move.Move{ .raw_value = r.move };
                chess.transition.makeMove(&st.position, m, &st.ply_states[st.depth]);
                st.depth += 1;
                const key = st.position.current.key;
                if (comptime mode == .verify) {
                    const exp: u32 = @bitCast(r.arg);
                    const act: u32 = @truncate(key);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "position_key low 32 after makeMove" };
                        return cs;
                    }
                }
                cs = mix(cs, key);
                std.mem.doNotOptimizeAway(&st.position);
            },
            .unmake => {
                const m = chess.move.Move{ .raw_value = r.move };
                chess.transition.unmakeMove(&st.position, m);
                st.depth -= 1;
                cs = mix(cs, st.position.current.key);
                std.mem.doNotOptimizeAway(&st.position);
            },
            .null_make => {
                chess.transition.makeNull(&st.position, &st.ply_states[st.depth]);
                st.depth += 1;
                const key = st.position.current.key;
                if (comptime mode == .verify) {
                    const exp: u32 = @bitCast(r.arg);
                    const act: u32 = @truncate(key);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "position_key low 32 after makeNull" };
                        return cs;
                    }
                }
                cs = mix(cs, key);
                std.mem.doNotOptimizeAway(&st.position);
            },
            .null_unmake => {
                chess.transition.unmakeNull(&st.position);
                st.depth -= 1;
                cs = mix(cs, st.position.current.key);
                std.mem.doNotOptimizeAway(&st.position);
            },
            .gen_all => {
                if (!en[r.op]) continue;
                chess.movegen.generate(.all, &st.position, &st.moves);
                std.mem.doNotOptimizeAway(&st.moves);
                if (comptime mode == .verify) {
                    const exp: u64 = @intCast(r.arg);
                    if (st.moves.count != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = st.moves.count, .what = "GEN_ALL count" };
                        return cs;
                    }
                }
                cs = mix(cs, st.moves.count);
            },
            .gen_tacticals => {
                if (!en[r.op]) continue;
                chess.movegen.generate(.tacticals, &st.position, &st.moves);
                std.mem.doNotOptimizeAway(&st.moves);
                if (comptime mode == .verify) {
                    const exp: u64 = @intCast(r.arg);
                    if (st.moves.count != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = st.moves.count, .what = "GEN_TACTICALS count" };
                        return cs;
                    }
                }
                cs = mix(cs, st.moves.count);
            },
            .gen_quiets => {
                if (!en[r.op]) continue;
                chess.movegen.generate(.non_tactical_quiets, &st.position, &st.moves);
                std.mem.doNotOptimizeAway(&st.moves);
                if (comptime mode == .verify) {
                    const exp: u64 = @intCast(r.arg);
                    if (st.moves.count != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = st.moves.count, .what = "GEN_QUIETS count" };
                        return cs;
                    }
                }
                cs = mix(cs, st.moves.count);
            },
            .gen_captures => {
                if (!en[r.op]) continue;
                chess.movegen.generate(.captures, &st.position, &st.moves);
                std.mem.doNotOptimizeAway(&st.moves);
                if (comptime mode == .verify) {
                    const exp: u64 = @intCast(r.arg);
                    if (st.moves.count != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = st.moves.count, .what = "GEN_CAPTURES count" };
                        return cs;
                    }
                }
                cs = mix(cs, st.moves.count);
            },
            .gen_quiet_checks => {
                if (!en[r.op]) continue;
                chess.movegen.generate(.quiet_checks, &st.position, &st.moves);
                std.mem.doNotOptimizeAway(&st.moves);
                if (comptime mode == .verify) {
                    const exp: u64 = @intCast(r.arg);
                    if (st.moves.count != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = st.moves.count, .what = "GEN_QUIET_CHECKS count" };
                        return cs;
                    }
                }
                cs = mix(cs, st.moves.count);
            },
            .see => {
                if (!en[r.op]) continue;
                const m = chess.move.Move{ .raw_value = r.move };
                const res = chess.see.atLeast(&st.position, m, r.arg, hce_see_values);
                std.mem.doNotOptimizeAway(res);
                if (comptime mode == .verify) {
                    const exp: u8 = r.aux & 1;
                    const act: u8 = @intFromBool(res);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "SEE result" };
                        return cs;
                    }
                }
                cs = mix(cs, @intFromBool(res));
            },
            .gives_direct_check => {
                if (!en[r.op]) continue;
                const m = chess.move.Move{ .raw_value = r.move };
                const res = chess.movegen.givesDirectCheck(&st.position, m);
                std.mem.doNotOptimizeAway(res);
                if (comptime mode == .verify) {
                    const exp: u8 = r.aux & 1;
                    const act: u8 = @intFromBool(res);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "GIVES_DIRECT_CHECK result" };
                        return cs;
                    }
                }
                cs = mix(cs, @intFromBool(res));
            },
            .is_legal => {
                if (!en[r.op]) continue;
                const m = chess.move.Move{ .raw_value = r.move };
                const res = chess.movegen.isLegal(&st.position, m);
                std.mem.doNotOptimizeAway(res);
                if (comptime mode == .verify) {
                    const exp: u8 = r.aux & 1;
                    const act: u8 = @intFromBool(res);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "IS_LEGAL result" };
                        return cs;
                    }
                }
                cs = mix(cs, @intFromBool(res));
            },
            .is_search_draw => {
                if (!en[r.op]) continue;
                const ply: u16 = @intCast(r.arg);
                const res = chess.draw.isSearchDraw(&st.position, ply);
                std.mem.doNotOptimizeAway(res);
                if (comptime mode == .verify) {
                    const exp: u8 = r.aux & 1;
                    const act: u8 = @intFromBool(res);
                    if (act != exp) {
                        mm.?.* = .{ .failed = true, .index = idx, .expected = exp, .actual = act, .what = "IS_SEARCH_DRAW result" };
                        return cs;
                    }
                }
                cs = mix(cs, @intFromBool(res));
            },
            .none => {
                if (comptime mode == .verify) {
                    mm.?.* = .{ .failed = true, .index = idx, .expected = 1, .actual = 0, .what = "unexpected NONE op" };
                    return cs;
                }
            },
        }
    }
    return cs;
}

fn plantFault(recs: []Rec, op: Op) !usize {
    for (recs, 0..) |*r, idx| {
        if (r.op != @backingInt(op)) continue;
        switch (op) {
            .make, .null_make => r.arg ^= 1,
            .gen_all, .gen_tacticals, .gen_quiets, .gen_captures, .gen_quiet_checks => r.arg += 1,
            .see, .gives_direct_check, .is_legal, .is_search_draw => r.aux ^= 1,
            else => return error.UnplantableOp,
        }
        return idx;
    }
    return error.OpNotInTrace;
}

fn parseClassMask(classes: []const u8) ![Op.count]bool {
    var en: [Op.count]bool = @splat(false);
    var it = std.mem.splitScalar(u8, classes, ',');
    while (it.next()) |tok| {
        if (std.mem.eql(u8, tok, "all")) {
            for (&en) |*flag| flag.* = true;
        } else if (std.mem.eql(u8, tok, "none")) {
            // base make/unmake/null only
        } else if (std.mem.eql(u8, tok, "gen")) {
            en[@backingInt(Op.gen_all)] = true;
            en[@backingInt(Op.gen_tacticals)] = true;
            en[@backingInt(Op.gen_quiets)] = true;
            en[@backingInt(Op.gen_captures)] = true;
            en[@backingInt(Op.gen_quiet_checks)] = true;
        } else if (std.mem.eql(u8, tok, "see")) {
            en[@backingInt(Op.see)] = true;
        } else if (std.mem.eql(u8, tok, "gives_check")) {
            en[@backingInt(Op.gives_direct_check)] = true;
        } else if (std.mem.eql(u8, tok, "is_legal")) {
            en[@backingInt(Op.is_legal)] = true;
        } else if (std.mem.eql(u8, tok, "draw")) {
            en[@backingInt(Op.is_search_draw)] = true;
        } else {
            return error.UnknownClass;
        }
    }
    return en;
}

const Options = struct {
    trace_path: []const u8,
    verify: bool = false,
    stub: bool = false,
    passes: usize = 5,
    nodes: u64 = 0,
    classes: []const u8 = "all",
    plant_op: ?[]const u8 = null,
};

fn parseOptions(args: []const []const u8) !Options {
    if (args.len < 2) return error.MissingTrace;
    var opts = Options{ .trace_path = args[1] };
    var idx: usize = 2;
    while (idx < args.len) : (idx += 1) {
        if (std.mem.eql(u8, args[idx], "--verify")) {
            opts.verify = true;
        } else if (std.mem.eql(u8, args[idx], "--stub")) {
            opts.stub = true;
        } else if (std.mem.eql(u8, args[idx], "--classes") and idx + 1 < args.len) {
            idx += 1;
            opts.classes = args[idx];
        } else if (std.mem.eql(u8, args[idx], "--passes") and idx + 1 < args.len) {
            idx += 1;
            opts.passes = try std.fmt.parseInt(usize, args[idx], 10);
        } else if (std.mem.eql(u8, args[idx], "--nodes") and idx + 1 < args.len) {
            idx += 1;
            opts.nodes = try std.fmt.parseInt(u64, args[idx], 10);
        } else if (std.mem.eql(u8, args[idx], "--plant") and idx + 1 < args.len) {
            idx += 1;
            opts.plant_op = args[idx];
        } else {
            return error.UnknownArgument;
        }
    }
    if (opts.passes < 1) return error.InvalidPasses;
    if (opts.plant_op != null and !opts.verify) return error.PlantRequiresVerify;
    if (opts.verify and (opts.stub or !std.mem.eql(u8, opts.classes, "all"))) return error.InvalidVerifyCombination;
    return opts;
}

fn loadTrace(alloc: std.mem.Allocator, io: std.Io, path: []const u8) ![]Rec {
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(4 * 1024 * 1024 * 1024));
    if (raw.len == 0 or raw.len % @sizeOf(Rec) != 0) return error.BadTraceSize;
    const count = raw.len / @sizeOf(Rec);
    const recs = try alloc.alloc(Rec, count);
    @memcpy(std.mem.sliceAsBytes(recs), raw);
    return recs;
}

fn loadFens(alloc: std.mem.Allocator, io: std.Io, path: []const u8) ![]const []const u8 {
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 * 1024 * 1024));
    var list: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        try list.append(alloc, line);
    }
    return list.toOwnedSlice(alloc);
}

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    const opts = parseOptions(args) catch |err| {
        std.debug.print(
            "board_replay: {s}\nusage: manta-board-replay <trace> --verify [--plant OP]\n       manta-board-replay <trace> [--classes LIST] [--passes N] [--stub] [--nodes N]\n",
            .{@errorName(err)},
        );
        return 2;
    };

    const en = parseClassMask(opts.classes) catch |err| {
        std.debug.print("board_replay: {s}\n", .{@errorName(err)});
        return 2;
    };

    var out_buf: [8192]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &out_buf);
    const out = &stdout_writer.interface;

    const fens_path = try std.fmt.allocPrint(alloc, "{s}.fens", .{opts.trace_path});
    const recs = try loadTrace(alloc, init.io, opts.trace_path);
    const fens = try loadFens(alloc, init.io, fens_path);
    const recorded = recs.len;

    const st = try alloc.create(ReplayState);
    st.* = .{};

    if (opts.verify) {
        if (opts.plant_op) |plant_name| {
            const op = Op.parseLabel(plant_name) orelse {
                std.debug.print("unknown op: {s}\n", .{plant_name});
                return 2;
            };
            const planted = try plantFault(recs, op);
            try out.print("planted: a wrong {s} result at record {d}\n", .{ plant_name, planted });
        }
        try out.print("trace: {s}  records: {d}  roots: {d}  [verify]\n", .{ opts.trace_path, recorded, fens.len });
        var by_op: [Op.count]u64 = @splat(0);
        var mm: Mismatch = .{};
        _ = runReplay(.verify, recs, fens, st, &en, &mm, &by_op);
        if (mm.failed) {
            const r = recs[mm.index];
            const op: Op = @fromBackingInt(@intCast(r.op));
            try out.print(
                "verify: FAIL at record {d} (op {s}): {s}: recorded {d}, replayed {d}\n",
                .{ mm.index, op.label(), mm.what, mm.expected, mm.actual },
            );
            try out.print("  record: op={d} aux={d} move={d} arg={d}\n", .{ r.op, r.aux, r.move, r.arg });
            try out.flush();
            return 1;
        }
        try out.print("verify: PASS\n", .{});
        inline for (std.enums.values(Op)) |op| {
            if (op != .none) {
                try out.print("  {s: <20} {d: >12}\n", .{ op.label(), by_op[@backingInt(op)] });
            }
        }
        try out.flush();
        return 0;
    }

    // Filter to active records before timing so disabled classes cost nothing.
    var kept_count: usize = 0;
    for (recs) |r| {
        const op: Op = @fromBackingInt(@intCast(r.op));
        if (op == .root or op == .make or op == .unmake or op == .null_make or op == .null_unmake or en[r.op]) {
            recs[kept_count] = r;
            kept_count += 1;
        }
    }
    const active = recs[0..kept_count];
    try out.print(
        "trace: {s}  records: {d} of {d}  roots: {d}  classes: {s}{s}\n",
        .{ opts.trace_path, active.len, recorded, fens.len, opts.classes, if (opts.stub) "  [stub]" else "" },
    );

    const warmup_cs = if (opts.stub)
        runReplay(.stub, active, fens, st, &en, null, null)
    else
        runReplay(.timing, active, fens, st, &en, null, null);
    try out.print("warm-up checksum: {x:0>16}\n", .{warmup_cs});

    const totals = try alloc.alloc(f64, opts.passes);
    var differs = false;
    const n_f: f64 = @floatFromInt(active.len);
    const nodes_f: f64 = @floatFromInt(opts.nodes);

    for (0..opts.passes) |p| {
        const t0 = std.Io.Clock.awake.now(init.io).nanoseconds;
        const c = if (opts.stub)
            runReplay(.stub, active, fens, st, &en, null, null)
        else
            runReplay(.timing, active, fens, st, &en, null, null);
        const t1 = std.Io.Clock.awake.now(init.io).nanoseconds;
        std.mem.doNotOptimizeAway(c);
        if (c != warmup_cs) differs = true;
        const ns: f64 = @floatFromInt(t1 - t0);
        totals[p] = ns;
        const per_node = if (opts.nodes > 0) ns / nodes_f else 0.0;
        try out.print(
            "pass {d}: total {d:.0} ns  {d:.3} ns/record  {d:.3} ns/node  checksum {x:0>16}{s}\n",
            .{ p + 1, ns, ns / n_f, per_node, c, if (c == warmup_cs) "" else "  (DIFFERS)" },
        );
    }

    std.mem.sort(f64, totals, {}, std.sort.asc(f64));
    const med = if (totals.len % 2 == 1)
        totals[totals.len / 2]
    else
        0.5 * (totals[totals.len / 2 - 1] + totals[totals.len / 2]);
    const med_per_node = if (opts.nodes > 0) med / nodes_f else 0.0;
    try out.print(
        "median: total {d:.0} ns  {d:.3} ns/record  {d:.3} ns/node  (nodes {d})\n",
        .{ med, med / n_f, med_per_node, opts.nodes },
    );
    try out.flush();
    if (differs) {
        std.debug.print("a pass's checksum differs from the warm-up's\n", .{});
        return 1;
    }
    return 0;
}

test "board_replay option and class mask parsing" {
    const opts = try parseOptions(&.{ "manta-board-replay", "foo.trace", "--verify", "--plant", "SEE" });
    try std.testing.expect(opts.verify);
    try std.testing.expectEqualStrings("SEE", opts.plant_op.?);
    const mask = try parseClassMask("gen,see");
    try std.testing.expect(mask[@backingInt(Op.gen_all)]);
    try std.testing.expect(mask[@backingInt(Op.see)]);
    try std.testing.expect(!mask[@backingInt(Op.is_legal)]);
    try std.testing.expectError(error.UnknownClass, parseClassMask("bogus"));
}
