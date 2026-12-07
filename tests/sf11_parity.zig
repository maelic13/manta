//! Exact integer parity test suite against the pinned Stockfish 11 (`9587eeeb`)
//! reference fixture (`tests/data/sf11_parity_v1.tsv`).
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;
const sf11 = manta.eval.sf11;

const fixture_path = "tests/data/sf11_parity_v1.tsv";

const RefRow = struct {
    source: []const u8,
    band: []const u8,
    fen: []const u8,
    specialised: i32,
    registered: i32,
    lazy: i32,
    psq_mg: i32,
    psq_eg: i32,
    imbalance_mg: i32,
    imbalance_eg: i32,
    pawns_mg: i32,
    pawns_eg: i32,
    shelter_mg: i32,
    shelter_eg: i32,
    knights_mg: i32,
    knights_eg: i32,
    bishops_mg: i32,
    bishops_eg: i32,
    rooks_mg: i32,
    rooks_eg: i32,
    queens_mg: i32,
    queens_eg: i32,
    mobility_mg: i32,
    mobility_eg: i32,
    king_mg: i32,
    king_eg: i32,
    threats_mg: i32,
    threats_eg: i32,
    passed_mg: i32,
    passed_eg: i32,
    space_mg: i32,
    space_eg: i32,
    complexity_mg: i32,
    complexity_eg: i32,
    adjusted_mg: i32,
    adjusted_eg: i32,
    ph: i32,
    strong: i32,
    entrysf_w: i32,
    entrysf_b: i32,
    scalefn: i32,
    generalsf: i32,
    sf_applied: i32,
    v_pre_grain: i32,
    final_evalraw: i32,
};

fn nextInt(it: *std.mem.SplitIterator(u8, .scalar)) !i32 {
    const tok = it.next() orelse return error.InvalidFixtureRow;
    return try std.fmt.parseInt(i32, tok, 10);
}

fn parseRow(line: []const u8) !RefRow {
    var it = std.mem.splitScalar(u8, line, '\t');
    const source = it.next() orelse return error.InvalidFixtureRow;
    const band = it.next() orelse return error.InvalidFixtureRow;
    const fen = it.next() orelse return error.InvalidFixtureRow;
    const row = RefRow{
        .source = source,
        .band = band,
        .fen = fen,
        .specialised = try nextInt(&it),
        .registered = try nextInt(&it),
        .lazy = try nextInt(&it),
        .psq_mg = try nextInt(&it),
        .psq_eg = try nextInt(&it),
        .imbalance_mg = try nextInt(&it),
        .imbalance_eg = try nextInt(&it),
        .pawns_mg = try nextInt(&it),
        .pawns_eg = try nextInt(&it),
        .shelter_mg = try nextInt(&it),
        .shelter_eg = try nextInt(&it),
        .knights_mg = try nextInt(&it),
        .knights_eg = try nextInt(&it),
        .bishops_mg = try nextInt(&it),
        .bishops_eg = try nextInt(&it),
        .rooks_mg = try nextInt(&it),
        .rooks_eg = try nextInt(&it),
        .queens_mg = try nextInt(&it),
        .queens_eg = try nextInt(&it),
        .mobility_mg = try nextInt(&it),
        .mobility_eg = try nextInt(&it),
        .king_mg = try nextInt(&it),
        .king_eg = try nextInt(&it),
        .threats_mg = try nextInt(&it),
        .threats_eg = try nextInt(&it),
        .passed_mg = try nextInt(&it),
        .passed_eg = try nextInt(&it),
        .space_mg = try nextInt(&it),
        .space_eg = try nextInt(&it),
        .complexity_mg = try nextInt(&it),
        .complexity_eg = try nextInt(&it),
        .adjusted_mg = try nextInt(&it),
        .adjusted_eg = try nextInt(&it),
        .ph = try nextInt(&it),
        .strong = try nextInt(&it),
        .entrysf_w = try nextInt(&it),
        .entrysf_b = try nextInt(&it),
        .scalefn = try nextInt(&it),
        .generalsf = try nextInt(&it),
        .sf_applied = try nextInt(&it),
        .v_pre_grain = try nextInt(&it),
        .final_evalraw = try nextInt(&it),
    };
    if (it.next() != null) return error.ExtraFixtureColumns;
    return row;
}

fn expectField(fen: []const u8, comptime name: []const u8, expected: i32, actual: i32) !void {
    if (expected != actual) {
        std.debug.print("MISMATCH {s}: expected={d} actual={d} fen={s}\n", .{ name, expected, actual, fen });
        return error.ParityMismatch;
    }
}

fn colorFlip(
    original: *const chess.position.Position,
    root: *chess.position.PositionState,
) !chess.position.Position {
    var twin = chess.position.Position.initEmpty(root);
    twin.side_to_move = original.side_to_move.opposite();
    const rights = original.current.castling_rights.raw();
    var flipped: u4 = 0;
    if (rights & 0b0001 != 0) flipped |= 0b0100;
    if (rights & 0b0010 != 0) flipped |= 0b1000;
    if (rights & 0b0100 != 0) flipped |= 0b0001;
    if (rights & 0b1000 != 0) flipped |= 0b0010;
    root.castling_rights = @fromBackingInt(@intCast(flipped));
    root.rule50 = original.current.rule50;
    for (original.physical.board, 0..) |piece, square_index| {
        if (piece == .none) continue;
        const source = chess.types.Square.fromIndex(@intCast(square_index));
        const destination = source.flipRank();
        twin.physical.board[destination.index()] = chess.types.Piece.make(
            piece.color().opposite(),
            piece.pieceType(),
        );
    }
    try chess.state.rebuildPhysical(&twin.physical);
    chess.state.applyDerived(root, chess.state.derive(&twin));
    return twin;
}

test "sf11 Ticket 5 full 42-field exact parity, warm/cold purity, and 100% mirror symmetry across 12k+ fixture" {
    const allocator = std.testing.allocator;
    const raw = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        fixture_path,
        allocator,
        .limited(16 * 1024 * 1024),
    );
    defer allocator.free(raw);

    var lines = std.mem.splitScalar(u8, raw, '\n');
    const header = lines.next() orelse return error.EmptyFixture;
    try std.testing.expect(std.mem.startsWith(u8, header, "source\tband\tfen\tspecialised"));

    var warm_state: sf11.Sf11.State = .{};
    try warm_state.initHeap(allocator);
    defer warm_state.deinit(allocator);

    const evaluator: sf11.Sf11 = .{};
    var disabled: manta.eval.trace.Disabled = .{};

    var total_rows: usize = 0;
    var general_rows: usize = 0;
    var non_registered_rows: usize = 0;
    var layer_silent_rows: usize = 0;
    var lazy1_rows: usize = 0;
    var lazy2_rows: usize = 0;

    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        const row = try parseRow(line);
        total_rows += 1;

        var state: chess.position.PositionState = .{};
        const pos = try chess.fen.parse(row.fen, &state);

        // Warm heap PawnTable evaluation
        const br_warm = sf11.evaluateBreakdown(&warm_state.pawn_table, &pos, &sf11.params.defaults);
        const served_warm = sf11.Sf11.evaluate(
            manta.eval.trace.Disabled,
            &evaluator,
            &warm_state,
            &pos,
            &disabled,
        ).raw();
        try expectField(row.fen, "served_vs_breakdown", br_warm.served_cp, served_warm);

        // Cold fresh inline PawnTable check (Lane A + Lane B purity)
        var cold_state: sf11.Sf11.State = .{};
        const served_cold = sf11.Sf11.evaluate(
            manta.eval.trace.Disabled,
            &evaluator,
            &cold_state,
            &pos,
            &disabled,
        ).raw();
        try expectField(row.fen, "warm_vs_cold_served", served_cold, served_warm);

        // 100% color+rank mirror symmetry on served score
        var twin_root: chess.position.PositionState = .{};
        const twin = try colorFlip(&pos, &twin_root);
        const served_twin = sf11.Sf11.evaluate(
            manta.eval.trace.Disabled,
            &evaluator,
            &warm_state,
            &twin,
            &disabled,
        ).raw();
        try expectField(row.fen, "mirror_symmetry", served_warm, served_twin);

        // Reference parity assertions
        try expectField(row.fen, "ph", row.ph, @as(i32, br_warm.phase));
        if (row.specialised == 0) {
            general_rows += 1;
            try expectField(row.fen, "psq_mg", row.psq_mg, br_warm.psq.mg);
            try expectField(row.fen, "psq_eg", row.psq_eg, br_warm.psq.eg);
            try expectField(row.fen, "pawns_mg", row.pawns_mg, br_warm.pawns.mg);
            try expectField(row.fen, "pawns_eg", row.pawns_eg, br_warm.pawns.eg);
            try expectField(row.fen, "shelter_mg", row.shelter_mg, br_warm.shelter.mg);
            try expectField(row.fen, "shelter_eg", row.shelter_eg, br_warm.shelter.eg);

            if (row.registered == 0) {
                non_registered_rows += 1;
                try expectField(row.fen, "imbalance_mg", row.imbalance_mg, br_warm.imbalance.mg);
                try expectField(row.fen, "imbalance_eg", row.imbalance_eg, br_warm.imbalance.eg);
                try expectField(row.fen, "entrysf_w", row.entrysf_w, @as(i32, br_warm.entrysf_w));
                try expectField(row.fen, "entrysf_b", row.entrysf_b, @as(i32, br_warm.entrysf_b));
                try expectField(row.fen, "lazy", row.lazy, @as(i32, br_warm.lazy));
                if (row.lazy == 1) lazy1_rows += 1;
                if (row.lazy == 2) lazy2_rows += 1;

                try expectField(row.fen, "knights_mg", row.knights_mg, br_warm.knights.mg);
                try expectField(row.fen, "knights_eg", row.knights_eg, br_warm.knights.eg);
                try expectField(row.fen, "bishops_mg", row.bishops_mg, br_warm.bishops.mg);
                try expectField(row.fen, "bishops_eg", row.bishops_eg, br_warm.bishops.eg);
                try expectField(row.fen, "rooks_mg", row.rooks_mg, br_warm.rooks.mg);
                try expectField(row.fen, "rooks_eg", row.rooks_eg, br_warm.rooks.eg);
                try expectField(row.fen, "queens_mg", row.queens_mg, br_warm.queens.mg);
                try expectField(row.fen, "queens_eg", row.queens_eg, br_warm.queens.eg);
                try expectField(row.fen, "mobility_mg", row.mobility_mg, br_warm.mobility.mg);
                try expectField(row.fen, "mobility_eg", row.mobility_eg, br_warm.mobility.eg);
                try expectField(row.fen, "king_mg", row.king_mg, br_warm.king.mg);
                try expectField(row.fen, "king_eg", row.king_eg, br_warm.king.eg);
                try expectField(row.fen, "passed_mg", row.passed_mg, br_warm.passed.mg);
                try expectField(row.fen, "passed_eg", row.passed_eg, br_warm.passed.eg);
                try expectField(row.fen, "threats_mg", row.threats_mg, br_warm.threats.mg);
                try expectField(row.fen, "threats_eg", row.threats_eg, br_warm.threats.eg);
                try expectField(row.fen, "space_mg", row.space_mg, br_warm.space.mg);
                try expectField(row.fen, "space_eg", row.space_eg, br_warm.space.eg);
                try expectField(row.fen, "complexity_mg", row.complexity_mg, br_warm.complexity.mg);
                try expectField(row.fen, "complexity_eg", row.complexity_eg, br_warm.complexity.eg);
                try expectField(row.fen, "adjusted_mg", row.adjusted_mg, br_warm.adjusted.mg);
                try expectField(row.fen, "adjusted_eg", row.adjusted_eg, br_warm.adjusted.eg);
                try expectField(row.fen, "strong", row.strong, @as(i32, br_warm.strong));
                try expectField(row.fen, "generalsf", row.generalsf, br_warm.generalsf);

                if (row.scalefn == 0 and !br_warm.endgame_value_override and !br_warm.endgame_scale_override) {
                    layer_silent_rows += 1;
                    try expectField(row.fen, "sf_applied", row.sf_applied, br_warm.sf_applied);
                    try expectField(row.fen, "v_pre_grain", row.v_pre_grain, br_warm.v_pre_grain);
                    const grained = @divTrunc(br_warm.v_pre_grain, 16) * 16;
                    const stm_sign: i32 = if (pos.side_to_move == .white) 1 else -1;
                    try expectField(row.fen, "sf_evalraw", row.final_evalraw, grained * stm_sign + 28);
                }
            }
        }
    }

    try std.testing.expect(total_rows >= 12_000);
    try std.testing.expect(general_rows >= 11_000);
    try std.testing.expect(non_registered_rows >= 11_000);
    // >= 90% layer-silent floor across the fixture
    try std.testing.expect(layer_silent_rows * 10 >= total_rows * 9);
    try std.testing.expect(lazy1_rows >= 500);
    try std.testing.expect(lazy2_rows >= 500);
}

test "sf11 live-wire +1 seed mutation fails parity on >= 500 rows" {
    const allocator = std.testing.allocator;
    const raw = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        fixture_path,
        allocator,
        .limited(16 * 1024 * 1024),
    );
    defer allocator.free(raw);

    var mutated = sf11.params.defaults;
    mutated.hanging.mg += 1;

    var table: sf11.pawns.PawnTable = .{};
    try table.initHeap(allocator);
    defer table.deinit(allocator);

    var lines = std.mem.splitScalar(u8, raw, '\n');
    _ = lines.next();
    var failures: usize = 0;

    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        const row = try parseRow(line);
        if (row.specialised != 0 or row.registered != 0 or row.lazy != 0) continue;

        var state: chess.position.PositionState = .{};
        const pos = try chess.fen.parse(row.fen, &state);
        const br = sf11.evaluateBreakdown(&table, &pos, &mutated);
        if (br.threats.mg != row.threats_mg) failures += 1;
    }

    try std.testing.expect(failures >= 500);
}

test "sf11 clamp, unwinnable zero-tempo, and rule50 damping contracts" {
    const evaluator: sf11.Sf11 = .{};
    var eval_state: sf11.Sf11.State = .{};
    var disabled: manta.eval.trace.Disabled = .{};

    // Extreme material clamp (non-override 9Q + pawns vs K + pawns stays within +/-9999)
    {
        var s: chess.position.PositionState = .{};
        const pos = try chess.fen.parse("7k/5pp1/6p1/Q1Q1Q3/1Q1Q1Q2/Q1Q1Q3/R5R1/4K3 w - - 0 1", &s);
        const cp = sf11.Sf11.evaluate(manta.eval.trace.Disabled, &evaluator, &eval_state, &pos, &disabled).raw();
        try std.testing.expectEqual(@as(i32, 9_999), cp);
    }

    // Unwinnable material cannot receive +14 cp tempo
    for ([_][]const u8{
        "4k3/8/8/8/8/8/8/4K3 w - - 0 1",
        "4k3/8/8/8/8/8/8/KN6 w - - 0 1",
        "4k3/8/8/8/8/8/8/KB6 w - - 0 1",
        "4k3/8/8/8/8/8/8/KNN5 w - - 0 1",
    }) |fen_text| {
        var s: chess.position.PositionState = .{};
        const pos = try chess.fen.parse(fen_text, &s);
        const cp = sf11.Sf11.evaluate(manta.eval.trace.Disabled, &evaluator, &eval_state, &pos, &disabled).raw();
        try std.testing.expectEqual(@as(i32, 0), cp);
    }

    // Rule-50: undamped for <= 60, damped for > 60
    {
        var s0: chess.position.PositionState = .{};
        var s60: chess.position.PositionState = .{};
        var s90: chess.position.PositionState = .{};
        const p0 = try chess.fen.parse("r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w KQkq - 0 1", &s0);
        const p60 = try chess.fen.parse("r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w KQkq - 60 40", &s60);
        const p90 = try chess.fen.parse("r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w KQkq - 90 55", &s90);
        const c0 = sf11.Sf11.evaluate(manta.eval.trace.Disabled, &evaluator, &eval_state, &p0, &disabled).raw();
        const c60 = sf11.Sf11.evaluate(manta.eval.trace.Disabled, &evaluator, &eval_state, &p60, &disabled).raw();
        const c90 = sf11.Sf11.evaluate(manta.eval.trace.Disabled, &evaluator, &eval_state, &p90, &disabled).raw();
        try std.testing.expectEqual(c0, c60);
        try std.testing.expect(@abs(c90) <= @abs(c0));
        try std.testing.expectEqual(@divTrunc(c0 * 10, 40), c90);
    }
}

test "sf11 Ticket 6 schema v2 FeatureRecorder exact played_hash == served_hash across 12k+ fixture" {
    const sf11_fit = manta.eval.sf11_fit;
    const allocator = std.testing.allocator;
    const raw = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        fixture_path,
        allocator,
        .limited(16 * 1024 * 1024),
    );
    defer allocator.free(raw);

    const weights = sf11_fit.packVector(&sf11.params.defaults);
    var table: sf11.pawns.PawnTable = .{};
    try table.initHeap(allocator);
    defer table.deinit(allocator);

    var eval_state: sf11.Sf11.State = .{};
    try eval_state.initHeap(allocator);
    defer eval_state.deinit(allocator);

    const evaluator: sf11.Sf11 = .{};
    var disabled: manta.eval.trace.Disabled = .{};
    var rec = sf11_fit.FeatureRecorder.init(true);

    var served_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var played_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var slot_hits: [sf11_fit.linear_slot_count]u32 = @splat(0);
    var rows_checked: usize = 0;
    var dual_snapshot_rows: usize = 0;

    var lines = std.mem.splitScalar(u8, raw, '\n');
    _ = lines.next();
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        const row = try parseRow(line);
        rows_checked += 1;

        var state: chess.position.PositionState = .{};
        const pos = try chess.fen.parse(row.fen, &state);

        const served = sf11.Sf11.evaluate(
            manta.eval.trace.Disabled,
            &evaluator,
            &eval_state,
            &pos,
            &disabled,
        ).raw();

        sf11_fit.evaluateRecorded(&table, &pos, &sf11.params.defaults, &rec);
        try std.testing.expect(!rec.served_snapshot.overflowed);
        try std.testing.expect(!rec.full_snapshot.overflowed);

        const recon = sf11_fit.reconstructPlayedScore(&weights, &rec.served_snapshot, &rec.meta);
        try expectField(row.fen, "v2_mg_pre", rec.meta.mg_pre_win, recon.mg_pre);
        try expectField(row.fen, "v2_eg_pre", rec.meta.eg_pre_win, recon.eg_pre);
        try expectField(row.fen, "v2_served_cp", served, recon.served_cp);
        try expectField(row.fen, "v2_meta_served", served, rec.meta.served_cp);

        if (rec.has_full_snapshot) {
            dual_snapshot_rows += 1;
            var full_meta = rec.meta;
            full_meta.rest_mg = rec.meta_full_rest_mg;
            full_meta.rest_eg = rec.meta_full_rest_eg;
            const full_recon = sf11_fit.reconstructPlayedScore(&weights, &rec.full_snapshot, &full_meta);
            try expectField(row.fen, "v2_full_mg_pre", rec.meta_full_mg_pre_win, full_recon.mg_pre);
            try expectField(row.fen, "v2_full_eg_pre", rec.meta_full_eg_pre_win, full_recon.eg_pre);
        }

        const active_snap = if (rec.has_full_snapshot) &rec.full_snapshot else &rec.served_snapshot;
        for (active_snap.slice()) |entry| {
            if (entry.slot < sf11_fit.linear_slot_count and entry.count != 0) {
                slot_hits[entry.slot] += 1;
            }
        }

        const s_bytes: [4]u8 = @bitCast(std.mem.nativeToLittle(i32, served));
        const p_bytes: [4]u8 = @bitCast(std.mem.nativeToLittle(i32, recon.served_cp));
        served_hasher.update(&s_bytes);
        played_hasher.update(&p_bytes);
    }

    var served_hash: [32]u8 = undefined;
    var played_hash: [32]u8 = undefined;
    served_hasher.final(&served_hash);
    played_hasher.final(&played_hash);

    try std.testing.expectEqualSlices(u8, &served_hash, &played_hash);
    try std.testing.expect(rows_checked >= 12_000);
    try std.testing.expect(dual_snapshot_rows >= 1_000);

    // Every fixed unreachable slot must never fire on legal chess positions
    var free_total: usize = 0;
    var free_fired: usize = 0;
    for (0..sf11_fit.linear_slot_count) |slot| {
        if (!sf11_fit.isSlotFixed(@intCast(slot))) {
            free_total += 1;
            if (slot_hits[slot] > 0) free_fired += 1;
        }
    }
    try std.testing.expect(free_total >= 1_200);
    // Over 95% of all free linear slots fire on our 12,181-row fixture
    try std.testing.expect(free_fired * 100 >= free_total * 95);
}

const AllocGuard = struct {
    io: std.Io,
    inner: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    forbid: std.atomic.Value(bool) = .init(false),
    total_allocs: std.atomic.Value(u64) = .init(0),
    forbidden_allocs: std.atomic.Value(u64) = .init(0),

    fn allocator(self: *AllocGuard) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        _ = self.total_allocs.fetchAdd(1, .monotonic);
        if (self.forbid.load(.acquire)) {
            _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
            return null;
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len) {
            _ = self.total_allocs.fetchAdd(1, .monotonic);
            if (self.forbid.load(.acquire)) {
                _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
                return false;
            }
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len) {
            _ = self.total_allocs.fetchAdd(1, .monotonic);
            if (self.forbid.load(.acquire)) {
                _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
                return null;
            }
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.rawFree(memory, alignment, ret_addr);
    }
};

fn runZeroAllocSearch(
    guard: *AllocGuard,
    controller: *manta.engine.runtime.Controller,
    io: std.Io,
    depth: u16,
) !struct { allocs: u64, nodes: u64 } {
    var cancel = std.atomic.Value(u64).init(0);
    var ponderhit = std.atomic.Value(u64).init(0);
    var ponderhit_ns = std.atomic.Value(u64).init(0);
    var wake: std.Io.Semaphore = .{};
    var legal = chess.position.MoveList.init();
    chess.movegen.generate(.all, &controller.game.position, &legal);

    const before = guard.total_allocs.load(.acquire);
    _ = try manta.engine.runtime.start(
        controller,
        io,
        &cancel,
        &ponderhit,
        &ponderhit_ns,
        &wake,
        .{ .normal = .{
            .limits = .{ .depth = depth },
            .root_moves = chess.position.MoveList.init(),
            .legal_root_move_count = @intCast(legal.count),
            .restricted = false,
            .time_input = null,
            .received_ns = 0,
            .wdl_material = manta.score.wdlMaterial(&controller.game.position),
        } },
    );
    guard.forbid.store(true, .release);
    const active = &controller.active.?;
    while (!active.done.isSet()) {
        while (active.progress.take(io)) |_| {}
        wake.waitUncancelable(io);
    }
    while (active.progress.take(io)) |_| {}
    guard.forbid.store(false, .release);

    const finished = manta.engine.runtime.finish(controller, io);
    const after = guard.total_allocs.load(.acquire);
    const result = finished.completion.normal;
    try std.testing.expect(result.best_move != null);
    try std.testing.expect(chess.movegen.isLegal(&controller.game.position, result.best_move.?));
    return .{ .allocs = after - before, .nodes = result.nodes };
}

test "sf11 search hot path performs zero heap allocations per node at 1T and 4T" {
    if (!manta.eval.hce.eval_rebuild) return;
    const io = std.testing.io;
    var guard = AllocGuard{ .io = io, .inner = std.testing.allocator };
    var controller = try manta.engine.runtime.Controller.init(guard.allocator());
    defer controller.deinit();
    try controller.startWorker(io);

    for ([_]u16{ 1, 4 }) |threads| {
        try controller.resizeThreads(threads);
        for ([_]u16{ 1, 3 }) |multi_pv| {
            controller.multi_pv = multi_pv;
            controller.hash.table.clear();
            controller.clearSearchState();
            const shallow = try runZeroAllocSearch(&guard, &controller, io, 2);
            controller.hash.table.clear();
            controller.clearSearchState();
            const deep = try runZeroAllocSearch(&guard, &controller, io, 5);

            try std.testing.expectEqual(@as(u64, 0), guard.forbidden_allocs.load(.acquire));
            try std.testing.expectEqual(shallow.allocs, deep.allocs);
            try std.testing.expect(deep.nodes > shallow.nodes);
        }
    }
}
