//! Evaluation context, all-color king slider blockers, attack maps, mobility,
//! pieces, king danger, passed pawns, threats, and space for `sf_11` (`9587eeeb`).
const std = @import("std");
const attacks = @import("../chess/attacks.zig");
const position = @import("../chess/position.zig");
const queries = @import("../chess/queries.zig");
const types = @import("../chess/types.zig");
const sf11_params = @import("sf11_params.zig");
const sf11_pawns = @import("sf11_pawns.zig");

const Bitboard = types.Bitboard;
const Tapered = sf11_params.Tapered;
const Values = sf11_params.Values;
const PawnEntry = sf11_pawns.PawnEntry;

pub const dark_squares: Bitboard = 0xAA55_AA55_AA55_AA55;
pub const light_squares: Bitboard = ~dark_squares;
pub const queen_side: Bitboard = 0x0F0F_0F0F_0F0F_0F0F;
pub const king_side: Bitboard = 0xF0F0_F0F0_F0F0_F0F0;
pub const center_files: Bitboard = 0x3C3C_3C3C_3C3C_3C3C;
pub const center: Bitboard = ((sf11_pawns.file_a << 3) | (sf11_pawns.file_a << 4)) &
    (sf11_pawns.rankBb(3) | sf11_pawns.rankBb(4));

pub const king_flank = [8]Bitboard{
    queen_side ^ sf11_pawns.fileBb(3),
    queen_side,
    queen_side,
    center_files,
    center_files,
    king_side,
    king_side,
    king_side ^ sf11_pawns.fileBb(4),
};

/// Returns a bitboard of ALL pieces (both colors) blocking `sliders` from
/// attacking `sq`, matching `9587eeeb` `Position::slider_blockers` including
/// battery snipers (`occ = occupied ^ snipers`).
pub fn sliderBlockers(pos: *const position.Position, sliders: Bitboard, sq: usize) Bitboard {
    const rq = pos.physical.by_type[types.PieceType.rook.index()] |
        pos.physical.by_type[types.PieceType.queen.index()];
    const bq = pos.physical.by_type[types.PieceType.bishop.index()] |
        pos.physical.by_type[types.PieceType.queen.index()];
    var snipers = ((attacks.rook_rays[sq] & rq) | (attacks.bishop_rays[sq] & bq)) & sliders;
    const occ = pos.physical.occupied() ^ snipers;
    var blockers: Bitboard = 0;
    while (snipers != 0) {
        const sniper_sq: usize = @intCast(@ctz(snipers));
        snipers &= snipers - 1;
        const b = attacks.between[sq][sniper_sq] & occ;
        if (b != 0 and !sf11_pawns.moreThanOne(b)) {
            blockers |= b;
        }
    }
    return blockers;
}

pub const EvalContext = struct {
    pos: *const position.Position,
    pe: *PawnEntry,
    p: *const Values,
    blockers_for_king: [2]Bitboard = .{ 0, 0 },
    mobility_area: [2]Bitboard = .{ 0, 0 },
    mobility: [2]Tapered = .{ .{}, .{} },
    /// Index 0 = ALL_PIECES, 1..6 = PieceType (pawn..king)
    attacked_by: [2][7]Bitboard = @splat(@splat(0)),
    attacked_by2: [2]Bitboard = .{ 0, 0 },
    king_ring: [2]Bitboard = .{ 0, 0 },
    king_attackers_count: [2]i32 = .{ 0, 0 },
    king_attackers_weight: [2]i32 = .{ 0, 0 },
    king_attacks_count: [2]i32 = .{ 0, 0 },

    pub fn initInPlace(self: *EvalContext, pos: *const position.Position, pe: *PawnEntry, p: *const Values) void {
        self.pos = pos;
        self.pe = pe;
        self.p = p;
        self.mobility = .{ .{}, .{} };
        const stm_idx = pos.side_to_move.index();
        const opp_idx = stm_idx ^ 1;
        // When not in check, no enemy slider has an empty ray to the side-to-move
        // king, so `queries.kingBlockersForStm` is identical to `sliderBlockers`
        // and shares `PositionState.pinned` two ways with `isLegal`.
        const stm_blockers = if (pos.current.checkers == 0) blk: {
            const cached = queries.kingBlockersForStm(pos);
            if (std.debug.runtime_safety) {
                const exact = sliderBlockers(
                    pos,
                    pos.physical.by_color[opp_idx],
                    pos.physical.king_square[stm_idx].index(),
                );
                std.debug.assert(cached == exact);
            }
            break :blk cached;
        } else sliderBlockers(
            pos,
            pos.physical.by_color[opp_idx],
            pos.physical.king_square[stm_idx].index(),
        );
        const opp_blockers = sliderBlockers(
            pos,
            pos.physical.by_color[stm_idx],
            pos.physical.king_square[opp_idx].index(),
        );
        if (pos.side_to_move == .white) {
            self.blockers_for_king[0] = stm_blockers;
            self.blockers_for_king[1] = opp_blockers;
        } else {
            self.blockers_for_king[0] = opp_blockers;
            self.blockers_for_king[1] = stm_blockers;
        }
        self.initializeSide(.white);
        self.initializeSide(.black);
    }

    pub fn init(pos: *const position.Position, pe: *PawnEntry, p: *const Values) EvalContext {
        // SAFETY: `initInPlace` initializes all fields read before `piecesSide`,
        // and `attacked_by[side][2..6]` is zeroed before use by `piecesSide`.
        var ctx: EvalContext = undefined;
        ctx.initInPlace(pos, pe, p);
        return ctx;
    }

    fn initializeSide(self: *EvalContext, comptime us: types.Color) void {
        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const low_ranks: Bitboard = if (us == .white)
            sf11_pawns.rankBb(1) | sf11_pawns.rankBb(2)
        else
            sf11_pawns.rankBb(6) | sf11_pawns.rankBb(5);

        const ksq: usize = self.pos.physical.king_square[us_idx].index();
        const our_pawns = self.pos.physical.pieces(us, .pawn);
        const dbl_attack_by_pawn = sf11_pawns.pawnDoubleAttacksBb(us, our_pawns);

        const blocked_or_low = our_pawns & (sf11_pawns.shiftDown(us, self.pos.physical.occupied()) | low_ranks);

        self.mobility_area[us_idx] = ~(blocked_or_low |
            self.pos.physical.pieces(us, .king) |
            self.pos.physical.pieces(us, .queen) |
            self.blockers_for_king[us_idx] |
            self.pe.pawn_attacks[them_idx]);

        const king_att = attacks.king[ksq];
        const pawn_att = self.pe.pawn_attacks[us_idx];
        self.attacked_by[us_idx][types.PieceType.king.index()] = king_att;
        self.attacked_by[us_idx][types.PieceType.pawn.index()] = pawn_att;
        self.attacked_by[us_idx][0] = king_att | pawn_att;
        self.attacked_by2[us_idx] = dbl_attack_by_pawn | (king_att & pawn_att);

        const kf = std.math.clamp(ksq & 7, 1, 6);
        const kr = std.math.clamp(ksq >> 3, 1, 6);
        const ring_center = kr * 8 + kf;
        const ring = attacks.king[ring_center] | (@as(Bitboard, 1) << @intCast(ring_center));
        self.king_ring[us_idx] = ring;

        // Count pawn attackers BEFORE removing doubly-pawn-defended ring squares.
        self.king_attackers_count[them_idx] = @intCast(@popCount(ring & self.pe.pawn_attacks[them_idx]));
        self.king_attacks_count[them_idx] = 0;
        self.king_attackers_weight[them_idx] = 0;

        self.king_ring[us_idx] &= ~dbl_attack_by_pawn;
    }

    pub fn piecesSide(self: *EvalContext, comptime us: types.Color, comptime pt: types.PieceType) Tapered {
        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const pt_idx = comptime pt.index();
        const outpost_ranks: Bitboard = if (us == .white)
            sf11_pawns.rankBb(3) | sf11_pawns.rankBb(4) | sf11_pawns.rankBb(5)
        else
            sf11_pawns.rankBb(4) | sf11_pawns.rankBb(3) | sf11_pawns.rankBb(2);

        const pos = self.pos;
        const p = self.p;
        self.attacked_by[us_idx][pt_idx] = 0;

        var bb_pieces = pos.physical.pieces(us, pt);
        if (bb_pieces == 0) return .{};

        const occ = pos.physical.occupied();
        const all_queens = pos.physical.by_type[types.PieceType.queen.index()];
        const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
        const ksq_us: usize = pos.physical.king_square[us_idx].index();

        var score: Tapered = .{};
        while (bb_pieces != 0) {
            const sq: usize = @intCast(@ctz(bb_pieces));
            bb_pieces &= bb_pieces - 1;
            const sq_enum = types.Square.fromIndex(@intCast(sq));
            const sq_bit: Bitboard = @as(Bitboard, 1) << @intCast(sq);

            var b: Bitboard = switch (pt) {
                .knight => attacks.knight[sq],
                .bishop => attacks.bishop(sq_enum, occ ^ all_queens),
                .rook => attacks.rook(sq_enum, occ ^ all_queens ^ pos.physical.pieces(us, .rook)),
                .queen => attacks.queen(sq_enum, occ),
                else => unreachable,
            };

            if ((self.blockers_for_king[us_idx] & sq_bit) != 0) {
                b &= attacks.line[ksq_us][sq];
            }

            self.attacked_by2[us_idx] |= self.attacked_by[us_idx][0] & b;
            self.attacked_by[us_idx][pt_idx] |= b;
            self.attacked_by[us_idx][0] |= b;

            const bishop_pawn_xray: Bitboard = if (pt == .bishop) attacks.bishop(sq_enum, all_pawns) else 0;
            if ((b & self.king_ring[them_idx]) != 0) {
                self.king_attackers_count[us_idx] += 1;
                self.king_attackers_weight[us_idx] += p.king_attack_weights[pt_idx - 2];
                self.king_attacks_count[us_idx] += @intCast(@popCount(b & self.attacked_by[them_idx][types.PieceType.king.index()]));
            } else if (pt == .rook and (sf11_pawns.fileBb(sq & 7) & self.king_ring[them_idx]) != 0) {
                score.addScore2(p.rook_on_king_ring);
            } else if (pt == .bishop and (bishop_pawn_xray & self.king_ring[them_idx]) != 0) {
                score.addScore2(p.bishop_on_king_ring);
            }

            const mob: usize = @intCast(@popCount(b & self.mobility_area[us_idx]));
            const mob_bonus = switch (pt) {
                .knight => p.mobility_knight[mob],
                .bishop => p.mobility_bishop[mob],
                .rook => p.mobility_rook[mob],
                .queen => p.mobility_queen[mob],
                else => unreachable,
            };
            self.mobility[us_idx].addScore2(mob_bonus);

            if (pt == .knight or pt == .bishop) {
                const outpost_bb = outpost_ranks &
                    self.attacked_by[us_idx][types.PieceType.pawn.index()] &
                    ~self.pe.pawn_attacks_span[them_idx];
                const targets = pos.physical.by_color[them_idx] & ~all_pawns;

                if (pt == .knight and
                    (outpost_bb & sq_bit & ~center_files) != 0 and
                    (b & targets) == 0 and
                    !sf11_pawns.moreThanOne(targets & (if ((sq_bit & queen_side) != 0) queen_side else king_side)))
                {
                    score.addScore2(p.bad_outpost);
                } else if ((outpost_bb & sq_bit) != 0) {
                    score.addScore2(p.outpost[if (pt == .bishop) 1 else 0]);
                } else if (pt == .knight and (outpost_bb & b & ~pos.physical.by_color[us_idx]) != 0) {
                    score.addScore2(p.reachable_outpost);
                }

                if ((sf11_pawns.shiftDown(us, all_pawns) & sq_bit) != 0) {
                    score.addScore2(p.minor_behind_pawn);
                }

                score.subScaled(
                    p.king_protector[if (pt == .bishop) 1 else 0],
                    sf11_pawns.chebyshevDist(ksq_us, sq),
                );

                if (pt == .bishop) {
                    const our_pawns = pos.physical.pieces(us, .pawn);
                    const blocked = our_pawns & sf11_pawns.shiftDown(us, occ);
                    const sq_color_mask = if ((dark_squares & sq_bit) != 0) dark_squares else light_squares;
                    const pawns_same_color: i32 = @intCast(@popCount(our_pawns & sq_color_mask));
                    const unguarded: i32 = @intFromBool((self.attacked_by[us_idx][types.PieceType.pawn.index()] & sq_bit) == 0);
                    const blocked_center: i32 = @intCast(@popCount(blocked & center_files));
                    score.subScaled(p.bishop_pawns, pawns_same_color * (unguarded + blocked_center));

                    const xray_pawns: i32 = @intCast(@popCount(attacks.bishop_rays[sq] & pos.physical.pieces(them, .pawn)));
                    score.subScaled(p.bishop_xray_pawns, xray_pawns);

                    if (sf11_pawns.moreThanOne(bishop_pawn_xray & center)) {
                        score.addScore2(p.long_diagonal_bishop);
                    }
                }
            } else if (pt == .rook) {
                const f_bb = sf11_pawns.fileBb(sq & 7);
                if ((f_bb & all_queens) != 0) {
                    score.addScore2(p.rook_on_queen_file);
                }

                if ((pos.physical.pieces(us, .pawn) & f_bb) == 0) {
                    const fully_open: usize = @intFromBool((pos.physical.pieces(them, .pawn) & f_bb) == 0);
                    score.addScore2(p.rook_on_file[fully_open]);
                } else if (mob <= 3) {
                    const kf = ksq_us & 7;
                    const rf = sq & 7;
                    if ((kf < 4) == (rf < kf)) {
                        const mult: i32 = 1 + @as(i32, @intFromBool(sf11_pawns.castlingFor(us, pos.current.castling_rights) == 0));
                        score.subScaled(p.trapped_rook, mult);
                    }
                }
            } else if (pt == .queen) {
                var snipers = (attacks.rook_rays[sq] & pos.physical.pieces(them, .rook)) |
                    (attacks.bishop_rays[sq] & pos.physical.pieces(them, .bishop));
                if (snipers != 0) {
                    const occ_no_snipers = occ ^ snipers;
                    while (snipers != 0) {
                        const sniper_sq: usize = @intCast(@ctz(snipers));
                        snipers &= snipers - 1;
                        const between_occ = attacks.between[sq][sniper_sq] & occ_no_snipers;
                        if (between_occ != 0 and !sf11_pawns.moreThanOne(between_occ)) {
                            score.subScore2(p.weak_queen);
                            break;
                        }
                    }
                }
                if (sf11_pawns.relativeRank(us, sq >> 3) > 3 and
                    (~self.pe.pawn_attacks_span[them_idx] & sq_bit) != 0)
                {
                    score.addScore2(p.queen_infiltration);
                }
            }
        }

        return score;
    }

    pub fn kingSide(self: *const EvalContext, comptime us: types.Color) Tapered {
        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const camp: Bitboard = if (us == .white)
            ~(sf11_pawns.rankBb(5) | sf11_pawns.rankBb(6) | sf11_pawns.rankBb(7))
        else
            ~(sf11_pawns.rankBb(0) | sf11_pawns.rankBb(1) | sf11_pawns.rankBb(2));

        const pos = self.pos;
        const p = self.p;
        const s = sf11_params.structure_defaults;
        const ksq_enum = pos.physical.king_square[us_idx];
        const ksq: usize = ksq_enum.index();

        var score = self.pe.kingSafety(us, pos, p);

        const weak = self.attacked_by[them_idx][0] &
            ~self.attacked_by2[us_idx] &
            (~self.attacked_by[us_idx][0] |
                self.attacked_by[us_idx][types.PieceType.king.index()] |
                self.attacked_by[us_idx][types.PieceType.queen.index()]);

        const safe = ~pos.physical.by_color[them_idx] &
            (~self.attacked_by[us_idx][0] | (weak & self.attacked_by2[them_idx]));

        const occ_no_own_q = pos.physical.occupied() ^ pos.physical.pieces(us, .queen);
        const b1_rays = attacks.rook(ksq_enum, occ_no_own_q);
        const b2_rays = attacks.bishop(ksq_enum, occ_no_own_q);

        var king_danger: i32 = 0;
        var unsafe_checks: Bitboard = 0;

        const rook_checks = b1_rays & self.attacked_by[them_idx][types.PieceType.rook.index()] & safe;
        if (rook_checks != 0) {
            king_danger += p.safe_check[2][@intFromBool(sf11_pawns.moreThanOne(rook_checks))];
        } else {
            unsafe_checks |= b1_rays & self.attacked_by[them_idx][types.PieceType.rook.index()];
        }

        const queen_checks = (b1_rays | b2_rays) &
            self.attacked_by[them_idx][types.PieceType.queen.index()] &
            safe &
            ~(self.attacked_by[us_idx][types.PieceType.queen.index()] | rook_checks);
        if (queen_checks != 0) {
            king_danger += p.safe_check[3][@intFromBool(sf11_pawns.moreThanOne(queen_checks))];
        }

        const bishop_checks = b2_rays &
            self.attacked_by[them_idx][types.PieceType.bishop.index()] &
            safe &
            ~queen_checks;
        if (bishop_checks != 0) {
            king_danger += p.safe_check[1][@intFromBool(sf11_pawns.moreThanOne(bishop_checks))];
        } else {
            unsafe_checks |= b2_rays & self.attacked_by[them_idx][types.PieceType.bishop.index()];
        }

        const knight_checks = attacks.knight[ksq] & self.attacked_by[them_idx][types.PieceType.knight.index()];
        if ((knight_checks & safe) != 0) {
            king_danger += p.safe_check[0][@intFromBool(sf11_pawns.moreThanOne(knight_checks & safe))];
        } else {
            unsafe_checks |= knight_checks;
        }

        const kf_camp = king_flank[ksq & 7] & camp;
        const fb1 = self.attacked_by[them_idx][0] & kf_camp;
        const fb2 = fb1 & self.attacked_by2[them_idx];
        const fb3 = self.attacked_by[us_idx][0] & kf_camp;

        const king_flank_attack: i32 = @intCast(@popCount(fb1) + @popCount(fb2));
        const king_flank_defense: i32 = @intCast(@popCount(fb3));

        const no_enemy_queen: i32 = @intFromBool(
            pos.physical.piece_count[types.Piece.make(them, .queen).index()] == 0,
        );
        const knight_defender: i32 = @intFromBool(
            (self.attacked_by[us_idx][types.PieceType.knight.index()] &
                self.attacked_by[us_idx][types.PieceType.king.index()]) != 0,
        );

        king_danger += self.king_attackers_count[them_idx] * self.king_attackers_weight[them_idx] +
            @as(i32, p.kd_weak_ring) * @as(i32, @intCast(@popCount(self.king_ring[us_idx] & weak))) +
            @as(i32, p.kd_unsafe_checks) * @as(i32, @intCast(@popCount(unsafe_checks))) +
            @as(i32, p.kd_blockers) * @as(i32, @intCast(@popCount(self.blockers_for_king[us_idx]))) +
            @as(i32, p.kd_king_attacks) * self.king_attacks_count[them_idx] +
            @divTrunc(@as(i32, p.kd_flank_attack_sq_num) * king_flank_attack * king_flank_attack, 8) +
            (self.mobility[them_idx].mg - self.mobility[us_idx].mg) -
            @as(i32, p.kd_no_queen) * no_enemy_queen -
            @as(i32, p.kd_knight_defender) * knight_defender -
            @divTrunc(@as(i32, p.kd_shelter_mg_num) * score.mg, 8) -
            @as(i32, p.kd_flank_defense) * king_flank_defense +
            @as(i32, p.kd_offset);

        if (king_danger > s.king_danger_threshold) {
            score.mg -= @divTrunc(king_danger * king_danger, s.king_danger_mg_div);
            score.eg -= @divTrunc(king_danger, s.king_danger_eg_div);
        }

        if ((pos.physical.by_type[types.PieceType.pawn.index()] & king_flank[ksq & 7]) == 0) {
            score.subScore2(p.pawnless_flank);
        }

        score.subScaled(p.flank_attacks, king_flank_attack);
        return score;
    }

    pub fn passedSide(self: *const EvalContext, comptime us: types.Color) Tapered {
        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const pos = self.pos;
        const p = self.p;

        const ksq_us: usize = pos.physical.king_square[us_idx].index();
        const ksq_them: usize = pos.physical.king_square[them_idx].index();
        const rq_all = pos.physical.by_type[types.PieceType.rook.index()] |
            pos.physical.by_type[types.PieceType.queen.index()];

        var b = self.pe.passed_pawns[us_idx];
        const blocked_passers = b & sf11_pawns.shiftDown(us, pos.physical.pieces(them, .pawn));
        if (blocked_passers != 0) {
            const helpers = sf11_pawns.shiftUp(us, pos.physical.pieces(us, .pawn)) &
                ~pos.physical.by_color[them_idx] &
                (~self.attacked_by2[them_idx] | self.attacked_by[us_idx][0]);
            b &= ~blocked_passers | sf11_pawns.shiftWest(helpers) | sf11_pawns.shiftEast(helpers);
        }

        var score: Tapered = .{};
        while (b != 0) {
            const sq: usize = @intCast(@ctz(b));
            b &= b - 1;

            const r = sf11_pawns.relativeRank(us, sq >> 3);
            var bonus = Tapered.fromScore2(p.passed_rank[r]);

            if (r > 2) {
                const ri = r - 3;
                const block_sq: usize = if (us == .white) sq + 8 else sq - 8;

                const prox_them: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_them, block_sq), 5));
                const prox_us: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_us, block_sq), 5));
                if (prox_them != 0) bonus.eg += p.passed_king_them_eg[ri][prox_them - 1];
                if (prox_us != 0) bonus.eg += p.passed_king_us_eg[ri][prox_us - 1];

                if (r != 6) {
                    const block_sq2: usize = if (us == .white) block_sq + 8 else block_sq - 8;
                    const prox_us2: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_us, block_sq2), 5));
                    if (prox_us2 != 0) bonus.eg += p.passed_king_us2_eg[ri][prox_us2 - 1];
                }

                if (pos.physical.board[block_sq] == .none) {
                    const squares_to_queen = sf11_pawns.forwardFileBb(us, sq);
                    var unsafe_squares = sf11_pawns.passedPawnSpan(us, sq);
                    const bb = sf11_pawns.forwardFileBb(them, sq) & rq_all;

                    if ((pos.physical.by_color[them_idx] & bb) == 0) {
                        unsafe_squares &= self.attacked_by[them_idx][0];
                    }

                    const block_bit: Bitboard = @as(Bitboard, 1) << @intCast(block_sq);
                    const path_state: usize = if (unsafe_squares == 0)
                        3
                    else if ((unsafe_squares & squares_to_queen) == 0)
                        2
                    else if ((unsafe_squares & block_bit) == 0)
                        1
                    else
                        0;

                    const defended: usize = @intFromBool(
                        (pos.physical.by_color[us_idx] & bb) != 0 or
                            (self.attacked_by[us_idx][0] & block_bit) != 0,
                    );

                    bonus.addScore2(p.passed_free[ri][path_state * 2 + defended]);
                }
            }

            score.add(bonus);
            score.subScaled(p.passed_file, @intCast(sf11_params.edgeDistance(sq & 7)));
        }

        return score;
    }

    pub fn threatsSide(self: *const EvalContext, comptime us: types.Color) Tapered {
        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const trank3: Bitboard = if (us == .white) sf11_pawns.rankBb(2) else sf11_pawns.rankBb(5);

        const pos = self.pos;
        const p = self.p;
        const occ = pos.physical.occupied();
        const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
        const non_pawn_enemies = pos.physical.by_color[them_idx] & ~all_pawns;

        const strongly_protected = self.attacked_by[them_idx][types.PieceType.pawn.index()] |
            (self.attacked_by2[them_idx] & ~self.attacked_by2[us_idx]);
        const defended = non_pawn_enemies & strongly_protected;
        const weak = pos.physical.by_color[them_idx] & ~strongly_protected & self.attacked_by[us_idx][0];

        var score: Tapered = .{};

        if ((defended | weak) != 0) {
            var b = (defended | weak) &
                (self.attacked_by[us_idx][types.PieceType.knight.index()] |
                    self.attacked_by[us_idx][types.PieceType.bishop.index()]);
            while (b != 0) {
                const sq: usize = @intCast(@ctz(b));
                b &= b - 1;
                const pt = pos.physical.board[sq].pieceType();
                if (pt != .king) score.addScore2(p.threat_by_minor[pt.index()]);
            }

            b = weak & self.attacked_by[us_idx][types.PieceType.rook.index()];
            while (b != 0) {
                const sq: usize = @intCast(@ctz(b));
                b &= b - 1;
                const pt = pos.physical.board[sq].pieceType();
                if (pt != .king) score.addScore2(p.threat_by_rook[pt.index()]);
            }

            if ((weak & self.attacked_by[us_idx][types.PieceType.king.index()]) != 0) {
                score.addScore2(p.threat_by_king);
            }

            const hang_mask = ~self.attacked_by[them_idx][0] |
                (non_pawn_enemies & self.attacked_by2[us_idx]);
            score.addScaled(p.hanging, @intCast(@popCount(weak & hang_mask)));

            score.addScaled(
                p.weak_queen_protection,
                @intCast(@popCount(weak & self.attacked_by[them_idx][types.PieceType.queen.index()])),
            );
        }

        const restricted = self.attacked_by[them_idx][0] & ~strongly_protected & self.attacked_by[us_idx][0];
        score.addScaled(p.restricted_piece, @intCast(@popCount(restricted)));

        const safe = ~self.attacked_by[them_idx][0] | self.attacked_by[us_idx][0];

        const safe_pawn_threats = sf11_pawns.pawnAttacksBb(us, pos.physical.pieces(us, .pawn) & safe) &
            non_pawn_enemies;
        score.addScaled(p.threat_by_safe_pawn, @intCast(@popCount(safe_pawn_threats)));

        var push = sf11_pawns.shiftUp(us, pos.physical.pieces(us, .pawn)) & ~occ;
        push |= sf11_pawns.shiftUp(us, push & trank3) & ~occ;
        push &= ~self.attacked_by[them_idx][types.PieceType.pawn.index()] & safe;
        const push_threats = sf11_pawns.pawnAttacksBb(us, push) & non_pawn_enemies;
        score.addScaled(p.threat_by_pawn_push, @intCast(@popCount(push_threats)));

        if (pos.physical.piece_count[types.Piece.make(them, .queen).index()] == 1) {
            const queen_imbalance = pos.physical.piece_count[types.Piece.make(us, .queen).index()] == 0;
            const qsq: usize = @intCast(@ctz(pos.physical.pieces(them, .queen)));
            const qsq_enum = types.Square.fromIndex(@intCast(qsq));
            const qsafe = self.mobility_area[us_idx] & ~pos.physical.pieces(us, .pawn) & ~strongly_protected;
            const mult: i32 = 1 + @as(i32, @intFromBool(queen_imbalance));

            const knight_on_q = self.attacked_by[us_idx][types.PieceType.knight.index()] &
                attacks.knight[qsq] & qsafe;
            score.addScaled(p.knight_on_queen, @as(i32, @intCast(@popCount(knight_on_q))) * mult);

            const slider_on_q = ((self.attacked_by[us_idx][types.PieceType.bishop.index()] & attacks.bishop(qsq_enum, occ)) |
                (self.attacked_by[us_idx][types.PieceType.rook.index()] & attacks.rook(qsq_enum, occ))) &
                qsafe & self.attacked_by2[us_idx];
            score.addScaled(p.slider_on_queen, @as(i32, @intCast(@popCount(slider_on_q))) * mult);
        }

        return score;
    }

    pub fn spaceSide(self: *const EvalContext, comptime us: types.Color, npm_total: i32) Tapered {
        const s = sf11_params.structure_defaults;
        if (npm_total < s.space_threshold) return .{};

        const them = comptime us.opposite();
        const us_idx = comptime us.index();
        const them_idx = comptime them.index();
        const space_mask: Bitboard = center_files & if (us == .white)
            (sf11_pawns.rankBb(1) | sf11_pawns.rankBb(2) | sf11_pawns.rankBb(3))
        else
            (sf11_pawns.rankBb(6) | sf11_pawns.rankBb(5) | sf11_pawns.rankBb(4));

        const pos = self.pos;
        const our_pawns = pos.physical.pieces(us, .pawn);
        const safe = space_mask &
            ~our_pawns &
            ~self.attacked_by[them_idx][types.PieceType.pawn.index()];

        // Covers 0, 1, 2, and 3 squares behind friendly pawns (exact 9587eeeb 2-shift cascade).
        var behind = our_pawns;
        behind |= sf11_pawns.shiftDown(us, behind);
        behind |= sf11_pawns.shiftDown(us, sf11_pawns.shiftDown(us, behind));

        const bonus: i32 = @intCast(@popCount(safe) +
            @popCount(behind & safe & ~self.attacked_by[them_idx][0]));
        const all_pieces_us: i32 = @intCast(@popCount(pos.physical.by_color[us_idx]));
        const weight: i32 = all_pieces_us - 3 + @min(@as(i32, self.pe.blocked_count), 9);

        return .{
            .mg = @divTrunc(bonus * weight * weight * @as(i32, self.p.space_weight_num), 256),
            .eg = 0,
        };
    }
};
