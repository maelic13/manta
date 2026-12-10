//! Rebuilt classical handcrafted evaluation (`B.1.1`) targeting exact integer
//! parity with Stockfish 11 (`9587eeeb`) composed with Manta's endgame,
//! unwinnable clamp, and rule-50 damping layers.
const std = @import("std");
const attacks = @import("../chess/attacks.zig");
const position = @import("../chess/position.zig");
const see = @import("../chess/see.zig");
const types = @import("../chess/types.zig");
const score = @import("../score.zig");
const contract = @import("contract.zig");
const endgame = @import("endgame.zig");
const sf11_material = @import("sf11_material.zig");
const sf11_params = @import("sf11_params.zig");
const sf11_pawns = @import("sf11_pawns.zig");
const sf11_terms = @import("sf11_terms.zig");
const trace = @import("trace.zig");

pub const params = sf11_params;
pub const material = sf11_material;
pub const pawns = sf11_pawns;
pub const terms = sf11_terms;

pub const Tapered = sf11_params.Tapered;
pub const TraceValue = trace.EvalTraceValue;

const rule_fifty_scale_start: u16 = 60;
const rule_fifty_limit: u16 = 100;

/// Exact integer breakdown emitted for parity verification against the pinned
/// Stockfish 11 (`9587eeeb`) reference fixture (`tests/data/sf11_parity_v1.tsv`).
pub const ReferenceBreakdown = struct {
    psq: Tapered = .{},
    imbalance: Tapered = .{},
    pawns: Tapered = .{},
    shelter: Tapered = .{},
    knights: Tapered = .{},
    bishops: Tapered = .{},
    rooks: Tapered = .{},
    queens: Tapered = .{},
    mobility: Tapered = .{},
    king: Tapered = .{},
    threats: Tapered = .{},
    passed: Tapered = .{},
    space: Tapered = .{},
    complexity: Tapered = .{},
    adjusted: Tapered = .{},
    complexity_raw: i32 = 0,
    lazy: u8 = 0,
    phase: u8 = 0,
    strong: u1 = 0,
    entrysf_w: u8 = 64,
    entrysf_b: u8 = 64,
    generalsf: i32 = 64,
    sf_applied: i32 = 64,
    v_pre_grain: i32 = 0,
    undamped_cp: i32 = 0,
    served_cp: i32 = 0,
    endgame_value_override: bool = false,
    endgame_scale_override: bool = false,
};

inline fn lazySkip(score_val: Tapered, threshold: i32, npm_total: i32) bool {
    const abs_sum: i32 = @intCast(@abs(score_val.mg + score_val.eg));
    return @divTrunc(abs_sum, 2) > threshold + @divTrunc(npm_total, 64);
}

inline fn oppositeColors(s1: usize, s2: usize) bool {
    return (((s1 & 7) + (s1 >> 3) + (s2 & 7) + (s2 >> 3)) & 1) != 0;
}

inline fn oppositeBishops(pos: *const position.Position) bool {
    const wb = pos.physical.pieces(.white, .bishop);
    const bb = pos.physical.pieces(.black, .bishop);
    if (@popCount(wb) != 1 or @popCount(bb) != 1) return false;
    return oppositeColors(@intCast(@ctz(wb)), @intCast(@ctz(bb)));
}

inline fn generalScaleFactorCached(
    pos: *const position.Position,
    pe: *const sf11_pawns.PawnEntry,
    mi: *const sf11_material.MaterialInfo,
    strong: types.Color,
) i32 {
    const strong_idx = strong.index();
    const flags = mi.sf_flags;
    if (flags == 0) return mi.pawn_sf[strong_idx];

    const s = sf11_params.structure_defaults;
    if ((flags & sf11_material.sf_flag_one_bishop_each) != 0) {
        const wb = pos.physical.pieces(.white, .bishop);
        const bb = pos.physical.pieces(.black, .bishop);
        if (oppositeColors(@intCast(@ctz(wb)), @intCast(@ctz(bb)))) {
            if ((flags & sf11_material.sf_flag_pure_ocb) != 0) {
                return s.sf_ocb_pure_base +
                    s.sf_ocb_pure_passer * @as(i32, @intCast(@popCount(pe.passed_pawns[strong_idx])));
            }
            return s.sf_ocb_mixed_base +
                s.sf_ocb_mixed_piece * @as(i32, @intCast(@popCount(pos.physical.by_color[strong_idx])));
        }
    }

    if ((flags & sf11_material.sf_flag_pure_rook_each) != 0) {
        const weak = strong.opposite();
        const weak_idx = weak.index();
        const strong_pawn_cnt: i32 = mi.pawn_count[strong_idx];
        const weak_pawn_cnt: i32 = mi.pawn_count[weak_idx];
        const strong_pawns = pos.physical.pieces(strong, .pawn);
        const weak_pawns = pos.physical.pieces(weak, .pawn);
        if (strong_pawn_cnt - weak_pawn_cnt <= 1 and
            ((strong_pawns & sf11_terms.king_side) != 0) != ((strong_pawns & sf11_terms.queen_side) != 0) and
            (attacks.king[pos.physical.king_square[weak_idx].index()] & weak_pawns) != 0)
        {
            return s.sf_rook_one_flank;
        }
    }

    if ((flags & sf11_material.sf_flag_single_queen) != 0) {
        return mi.single_queen_sf;
    }

    return mi.pawn_sf[strong_idx];
}

pub fn generalScaleFactor(
    pos: *const position.Position,
    pe: *const sf11_pawns.PawnEntry,
    npm: [2]u16,
    strong: types.Color,
) i32 {
    const s = sf11_params.structure_defaults;
    const strong_idx = strong.index();
    const weak = strong.opposite();
    const weak_idx = weak.index();

    if (oppositeBishops(pos)) {
        if (npm[0] == sf11_params.npm_ref[2] and npm[1] == sf11_params.npm_ref[2]) {
            return s.sf_ocb_pure_base +
                s.sf_ocb_pure_passer * @as(i32, @intCast(@popCount(pe.passed_pawns[strong_idx])));
        }
        return s.sf_ocb_mixed_base +
            s.sf_ocb_mixed_piece * @as(i32, @intCast(@popCount(pos.physical.by_color[strong_idx])));
    }

    const strong_pawns = pos.physical.pieces(strong, .pawn);
    const weak_pawns = pos.physical.pieces(weak, .pawn);
    const strong_pawn_cnt: i32 = pos.physical.piece_count[types.Piece.make(strong, .pawn).index()];
    const weak_pawn_cnt: i32 = pos.physical.piece_count[types.Piece.make(weak, .pawn).index()];

    if (npm[0] == sf11_params.npm_ref[3] and
        npm[1] == sf11_params.npm_ref[3] and
        strong_pawn_cnt - weak_pawn_cnt <= 1 and
        ((strong_pawns & sf11_terms.king_side) != 0) != ((strong_pawns & sf11_terms.queen_side) != 0) and
        (attacks.king[pos.physical.king_square[weak_idx].index()] & weak_pawns) != 0)
    {
        return s.sf_rook_one_flank;
    }

    const wq: i32 = pos.physical.piece_count[types.Piece.make(.white, .queen).index()];
    const bq: i32 = pos.physical.piece_count[types.Piece.make(.black, .queen).index()];
    if (wq + bq == 1) {
        const opp_minors: i32 = if (wq == 1)
            @as(i32, pos.physical.piece_count[types.Piece.make(.black, .bishop).index()]) +
                @as(i32, pos.physical.piece_count[types.Piece.make(.black, .knight).index()])
        else
            @as(i32, pos.physical.piece_count[types.Piece.make(.white, .bishop).index()]) +
                @as(i32, pos.physical.piece_count[types.Piece.make(.white, .knight).index()]);
        return s.sf_queen_single_base + s.sf_queen_single_minor * opp_minors;
    }

    return @min(@as(i32, 64), s.sf_low_pawn_base + s.sf_low_pawn_per_pawn * strong_pawn_cnt);
}

fn lacksMatingMaterial(pos: *const position.Position, side: types.Color) bool {
    const physical = &pos.physical;
    if (physical.pieces(side, .pawn) != 0) return false;
    if (physical.pieces(side, .rook) != 0) return false;
    if (physical.pieces(side, .queen) != 0) return false;
    const bishop_board = physical.pieces(side, .bishop);
    const bishops = @popCount(bishop_board);
    const knights = @popCount(physical.pieces(side, .knight));
    if (bishops + knights <= 1) return true;
    if (bishops == 0) return knights <= 2;
    if (knights == 0 and (bishop_board & sf11_terms.light_squares == 0 or
        bishop_board & sf11_terms.dark_squares == 0))
    {
        return true;
    }
    return false;
}

pub fn clampUnwinnable(pos: *const position.Position, ordinary: i32) i32 {
    if (ordinary == 0) return 0;
    const leader: types.Color = if ((ordinary > 0) == (pos.side_to_move == .white))
        .white
    else
        .black;
    return if (lacksMatingMaterial(pos, leader)) 0 else ordinary;
}

pub fn scaleByRuleFifty(ordinary: i32, rule50: u16) i32 {
    if (rule50 <= rule_fifty_scale_start) return ordinary;
    const clamped_clock = @min(rule50, rule_fifty_limit);
    const remaining: i32 = @intCast(rule_fifty_limit - clamped_clock);
    const window: i32 = @intCast(rule_fifty_limit - rule_fifty_scale_start);
    return @divTrunc(ordinary * remaining, window);
}

/// Full reference breakdown for parity verification (computes all classical
/// terms plus Manta's endgame composition, conversion, tempo, clamp, and rule-50).
pub fn evaluateBreakdown(
    table: *sf11_pawns.PawnTable,
    pos: *const position.Position,
    p: *const sf11_params.Values,
) ReferenceBreakdown {
    const s = sf11_params.structure_defaults;
    const eg_known = endgame.recognize(pos);

    const mi = sf11_material.computeMaterialInfo(pos, p);
    const npm_total: i32 = @as(i32, mi.npm[0]) + @as(i32, mi.npm[1]);
    const psq = sf11_material.computePsq(pos, p);
    const imb = Tapered{ .mg = mi.imbalance, .eg = mi.imbalance };
    const pe = sf11_pawns.probe(table, pos, p);
    const pwn = Tapered.minus(pe.pawnScore(.white), pe.pawnScore(.black));
    const shl = Tapered.minus(pe.kingSafety(.white, pos, p), pe.kingSafety(.black, pos, p));

    var br = ReferenceBreakdown{
        .psq = psq,
        .imbalance = imb,
        .pawns = pwn,
        .shelter = shl,
        .phase = mi.phase,
        .entrysf_w = mi.factor[0],
        .entrysf_b = mi.factor[1],
    };

    var total = Tapered.plus(Tapered.plus(psq, imb), pwn);
    if (lazySkip(total, s.lazy_threshold_1, npm_total)) {
        br.lazy = 1;
    } else {
        // SAFETY: `initInPlace` initializes all context fields read before
        // `piecesSide`, which initializes `attacked_by[side][2..6]` before reads.
        var ctx: sf11_terms.EvalContext = undefined;
        ctx.initInPlace(pos, pe, p);
        br.knights = Tapered.minus(ctx.piecesSide(.white, .knight), ctx.piecesSide(.black, .knight));
        br.bishops = Tapered.minus(ctx.piecesSide(.white, .bishop), ctx.piecesSide(.black, .bishop));
        br.rooks = Tapered.minus(ctx.piecesSide(.white, .rook), ctx.piecesSide(.black, .rook));
        br.queens = Tapered.minus(ctx.piecesSide(.white, .queen), ctx.piecesSide(.black, .queen));
        br.mobility = Tapered.minus(ctx.mobility[0], ctx.mobility[1]);
        br.king = Tapered.minus(ctx.kingSide(.white), ctx.kingSide(.black));
        br.passed = Tapered.minus(ctx.passedSide(.white), ctx.passedSide(.black));

        total.add(br.knights);
        total.add(br.bishops);
        total.add(br.rooks);
        total.add(br.queens);
        total.add(br.mobility);
        total.add(br.king);
        total.add(br.passed);

        if (lazySkip(total, s.lazy_threshold_2, npm_total)) {
            br.lazy = 2;
        } else {
            br.threats = Tapered.minus(ctx.threatsSide(.white), ctx.threatsSide(.black));
            br.space = Tapered.minus(ctx.spaceSide(.white, npm_total), ctx.spaceSide(.black, npm_total));
            total.add(br.threats);
            total.add(br.space);
        }
    }

    // Winnable complexity & scale factor
    const ksq_w: usize = pos.physical.king_square[0].index();
    const ksq_b: usize = pos.physical.king_square[1].index();
    const f_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w & 7)) - @as(i32, @intCast(ksq_b & 7))));
    const r_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w >> 3)) - @as(i32, @intCast(ksq_b >> 3))));
    const outflanking = f_dist - r_dist;

    const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
    const pawns_both_flanks = (all_pawns & sf11_terms.queen_side) != 0 and
        (all_pawns & sf11_terms.king_side) != 0;
    const almost_unwinnable = outflanking < 0 and !pawns_both_flanks;
    const infiltration = (ksq_w >> 3) > 3 or (ksq_b >> 3) < 4;

    const total_pawns: i32 = @intCast(@popCount(all_pawns));
    const complexity = s.complexity_passed * pe.passedCount() +
        s.complexity_pawn * total_pawns +
        s.complexity_outflanking * outflanking +
        s.complexity_both_flanks * @as(i32, @intFromBool(pawns_both_flanks)) +
        s.complexity_infiltration * @as(i32, @intFromBool(infiltration)) +
        s.complexity_pawn_only * @as(i32, @intFromBool(npm_total == 0)) +
        s.complexity_almost_unwinnable * @as(i32, @intFromBool(almost_unwinnable)) +
        s.complexity_bias;

    const mg = total.mg;
    const eg = total.eg;
    const mg_sign: i32 = @as(i32, @intFromBool(mg > 0)) - @as(i32, @intFromBool(mg < 0));
    const eg_sign: i32 = @as(i32, @intFromBool(eg > 0)) - @as(i32, @intFromBool(eg < 0));
    const abs_mg: i32 = @intCast(@abs(mg));
    const abs_eg: i32 = @intCast(@abs(eg));

    const u = mg_sign * std.math.clamp(complexity + s.complexity_mg_offset, -abs_mg, 0);
    const v_eg = eg_sign * @max(complexity, -abs_eg);
    const mg_adj = mg + u;
    const eg_adj = eg + v_eg;

    const strong: types.Color = if (eg_adj > 0) .white else .black;
    const generalsf = generalScaleFactor(pos, pe, mi.npm, strong);

    var sf_applied: i32 = 64;
    if (eg_known) |recognized| switch (recognized) {
        .value => |known| {
            br.endgame_value_override = true;
            const stm_ov = if (pos.side_to_move == .white) known.white_value else -known.white_value;
            const uncl = clampUnwinnable(pos, stm_ov);
            br.complexity_raw = complexity;
            br.complexity = .{ .mg = u, .eg = v_eg };
            br.adjusted = .{ .mg = mg_adj, .eg = eg_adj };
            br.strong = @intFromBool(strong == .black);
            br.generalsf = generalsf;
            br.undamped_cp = uncl;
            br.served_cp = scaleByRuleFifty(uncl, pos.current.rule50);
            return br;
        },
        .scale => |known| {
            if (eg_adj != 0 and (known.strong_side == null or known.strong_side.? == strong)) {
                br.endgame_scale_override = true;
                sf_applied = known.factor;
            } else {
                const entry_sf: i32 = mi.factor[strong.index()];
                sf_applied = if (entry_sf != 64) entry_sf else generalsf;
            }
        },
    } else {
        const entry_sf: i32 = mi.factor[strong.index()];
        sf_applied = if (entry_sf != 64) entry_sf else generalsf;
    }

    const ph: i32 = mi.phase;
    const v_pre = @divTrunc(mg_adj * ph + @divTrunc(eg_adj * (128 - ph) * sf_applied, 64), 128);

    const white_cp = @divTrunc(v_pre * s.conversion_s, 1024);
    const tempo_cp = @divTrunc(@as(i32, p.tempo) * s.conversion_s, 1024);
    const stm_cp = (if (pos.side_to_move == .white) white_cp else -white_cp) + tempo_cp;
    const bounded = std.math.clamp(stm_cp, -s.general_eval_clamp, s.general_eval_clamp);
    const uncl = clampUnwinnable(pos, bounded);
    const served = scaleByRuleFifty(uncl, pos.current.rule50);

    br.complexity_raw = complexity;
    br.complexity = .{ .mg = u, .eg = v_eg };
    br.adjusted = .{ .mg = mg_adj, .eg = eg_adj };
    br.strong = @intFromBool(strong == .black);
    br.generalsf = generalsf;
    br.sf_applied = sf_applied;
    br.v_pre_grain = v_pre;
    br.undamped_cp = uncl;
    br.served_cp = served;
    return br;
}

pub const Sf11 = struct {
    const Self = @This();

    params_ptr: *const sf11_params.Values = &sf11_params.defaults,

    pub const State = struct {
        pawn_table: sf11_pawns.PawnTable = .{},
        material_table: sf11_material.MaterialTable = .{},

        pub fn initHeap(self: *@This(), allocator: std.mem.Allocator) !void {
            try self.pawn_table.initHeap(allocator);
            errdefer self.pawn_table.deinit(allocator);
            try self.material_table.initHeap(allocator);
        }

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.material_table.deinit(allocator);
            self.pawn_table.deinit(allocator);
        }

        pub fn clear(self: *@This()) void {
            self.pawn_table.clear();
            self.material_table.clear();
        }
    };

    pub const TraceEntry = TraceValue;

    /// Centipawn SEE piece values kept aligned with Manta's current search SEE
    /// thresholds until Phase C retunes search margins.
    pub const see_values: see.PieceValues = .{
        .pawn = 84,
        .knight = 323,
        .bishop = 364,
        .rook = 514,
        .queen = 1085,
        .king = 0,
    };

    pub const backend: contract.Backend = .scalar;

    pub fn refresh(_: *const Self, _: *State, _: *const position.Position) void {}

    pub fn update(
        _: *const Self,
        _: *State,
        _: *const position.Position,
        _: contract.Update,
    ) void {}

    pub fn evaluate(
        comptime Sink: type,
        self: *const Self,
        evaluator_state: *State,
        pos: *const position.Position,
        sink: *Sink,
    ) score.Score {
        const s = sf11_params.structure_defaults;
        const p = self.params_ptr;

        const mi = evaluator_state.material_table.probe(pos, p);

        // Early exit on exact-signature endgame `.value` override (omits sf_11 tempo).
        if (mi.endgame_dispatch == .value) {
            @branchHint(.unlikely);
            const recognized = endgame.recognize(pos) orelse unreachable;
            const known = recognized.value;
            const stm_ov = if (pos.side_to_move == .white) known.white_value else -known.white_value;
            const uncl = clampUnwinnable(pos, stm_ov);
            const served = scaleByRuleFifty(uncl, pos.current.rule50);
            if (comptime Sink != trace.Disabled) {
                sink.emit("phase", TraceValue{ .phase = 0 });
                sink.emit("total", TraceValue{ .total = served });
            }
            return score.Score.fromOrdinary(served) orelse unreachable;
        }

        const npm_total: i32 = @as(i32, mi.npm[0]) + @as(i32, mi.npm[1]);
        const psq = sf11_material.computePsq(pos, p);
        const imb = Tapered{ .mg = mi.imbalance, .eg = mi.imbalance };
        const pe = sf11_pawns.probe(&evaluator_state.pawn_table, pos, p);
        const pwn = Tapered.minus(pe.pawnScore(.white), pe.pawnScore(.black));

        var total = Tapered.plus(Tapered.plus(psq, imb), pwn);

        var kn: Tapered = .{};
        var bi: Tapered = .{};
        var ro: Tapered = .{};
        var qu: Tapered = .{};
        var mob: Tapered = .{};
        var kng: Tapered = .{};
        var pas: Tapered = .{};
        var thr: Tapered = .{};
        var spc: Tapered = .{};

        if (!lazySkip(total, s.lazy_threshold_1, npm_total)) {
            // SAFETY: `initInPlace` initializes all context fields read before
            // `piecesSide`, which initializes `attacked_by[side][2..6]` before reads.
            var ctx: sf11_terms.EvalContext = undefined;
            ctx.initInPlace(pos, pe, p);
            kn = Tapered.minus(ctx.piecesSide(.white, .knight), ctx.piecesSide(.black, .knight));
            bi = Tapered.minus(ctx.piecesSide(.white, .bishop), ctx.piecesSide(.black, .bishop));
            ro = Tapered.minus(ctx.piecesSide(.white, .rook), ctx.piecesSide(.black, .rook));
            qu = Tapered.minus(ctx.piecesSide(.white, .queen), ctx.piecesSide(.black, .queen));
            mob = Tapered.minus(ctx.mobility[0], ctx.mobility[1]);
            kng = Tapered.minus(ctx.kingSide(.white), ctx.kingSide(.black));
            pas = Tapered.minus(ctx.passedSide(.white), ctx.passedSide(.black));

            total.add(kn);
            total.add(bi);
            total.add(ro);
            total.add(qu);
            total.add(mob);
            total.add(kng);
            total.add(pas);

            if (!lazySkip(total, s.lazy_threshold_2, npm_total)) {
                thr = Tapered.minus(ctx.threatsSide(.white), ctx.threatsSide(.black));
                spc = Tapered.minus(ctx.spaceSide(.white, npm_total), ctx.spaceSide(.black, npm_total));
                total.add(thr);
                total.add(spc);
            }
        }

        // Winnable complexity & scale factor
        const ksq_w: usize = pos.physical.king_square[0].index();
        const ksq_b: usize = pos.physical.king_square[1].index();
        const f_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w & 7)) - @as(i32, @intCast(ksq_b & 7))));
        const r_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w >> 3)) - @as(i32, @intCast(ksq_b >> 3))));
        const outflanking = f_dist - r_dist;

        const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
        const pawns_both_flanks = (all_pawns & sf11_terms.queen_side) != 0 and
            (all_pawns & sf11_terms.king_side) != 0;
        const almost_unwinnable = outflanking < 0 and !pawns_both_flanks;
        const infiltration = (ksq_w >> 3) > 3 or (ksq_b >> 3) < 4;

        const total_pawns: i32 = mi.total_pawns;
        const complexity = s.complexity_passed * pe.passedCount() +
            s.complexity_pawn * total_pawns +
            s.complexity_outflanking * outflanking +
            s.complexity_both_flanks * @as(i32, @intFromBool(pawns_both_flanks)) +
            s.complexity_infiltration * @as(i32, @intFromBool(infiltration)) +
            s.complexity_pawn_only * @as(i32, @intFromBool(npm_total == 0)) +
            s.complexity_almost_unwinnable * @as(i32, @intFromBool(almost_unwinnable)) +
            s.complexity_bias;

        const mg = total.mg;
        const eg = total.eg;
        const mg_sign: i32 = @as(i32, @intFromBool(mg > 0)) - @as(i32, @intFromBool(mg < 0));
        const eg_sign: i32 = @as(i32, @intFromBool(eg > 0)) - @as(i32, @intFromBool(eg < 0));
        const abs_mg: i32 = @intCast(@abs(mg));
        const abs_eg: i32 = @intCast(@abs(eg));

        const u = mg_sign * std.math.clamp(complexity + s.complexity_mg_offset, -abs_mg, 0);
        const v_eg = eg_sign * @max(complexity, -abs_eg);
        const mg_adj = mg + u;
        const eg_adj = eg + v_eg;

        const strong: types.Color = if (eg_adj > 0) .white else .black;
        var sf_applied: i32 = 64;
        if (mi.endgame_dispatch == .scale) {
            @branchHint(.unlikely);
            const known = (endgame.recognize(pos) orelse unreachable).scale;
            if (eg_adj != 0 and (known.strong_side == null or known.strong_side.? == strong)) {
                sf_applied = known.factor;
            } else {
                const entry_sf: i32 = mi.factor[strong.index()];
                sf_applied = if (entry_sf != 64) entry_sf else generalScaleFactorCached(pos, pe, &mi, strong);
            }
        } else {
            const entry_sf: i32 = mi.factor[strong.index()];
            sf_applied = if (entry_sf != 64) entry_sf else generalScaleFactorCached(pos, pe, &mi, strong);
        }

        const ph: i32 = mi.phase;
        const v_pre = @divTrunc(mg_adj * ph + @divTrunc(eg_adj * (128 - ph) * sf_applied, 64), 128);
        const white_cp = @divTrunc(v_pre * s.conversion_s, 1024);
        const tempo_cp = @divTrunc(@as(i32, p.tempo) * s.conversion_s, 1024);
        const stm_cp = (if (pos.side_to_move == .white) white_cp else -white_cp) + tempo_cp;
        const bounded = std.math.clamp(stm_cp, -s.general_eval_clamp, s.general_eval_clamp);
        const uncl = clampUnwinnable(pos, bounded);
        const served = scaleByRuleFifty(uncl, pos.current.rule50);

        if (comptime Sink != trace.Disabled) {
            const toEval = struct {
                inline fn f(t: Tapered) trace.EvalTapered {
                    return .{ .middlegame = t.mg, .endgame = t.eg };
                }
            }.f;
            sink.emit("material_pst", TraceValue{ .tapered = toEval(psq) });
            sink.emit("imbalance", TraceValue{ .tapered = toEval(imb) });
            sink.emit("pawns", TraceValue{ .tapered = toEval(pwn) });
            var pieces_sum = Tapered.plus(Tapered.plus(kn, bi), Tapered.plus(ro, qu));
            pieces_sum.add(mob);
            sink.emit("activity", TraceValue{ .tapered = toEval(pieces_sum) });
            sink.emit("passed", TraceValue{ .tapered = toEval(pas) });
            sink.emit("king_safety", TraceValue{ .tapered = toEval(kng) });
            sink.emit("threats_space", TraceValue{ .tapered = toEval(Tapered.plus(thr, spc)) });
            sink.emit("winnability", TraceValue{ .tapered = .{ .middlegame = u, .endgame = v_eg } });
            sink.emit("phase", TraceValue{ .phase = mi.phase });
            sink.emit("total", TraceValue{ .total = served });
        }

        return score.Score.fromOrdinary(served) orelse unreachable;
    }
};

comptime {
    contract.requireEvaluator(Sf11);
}
