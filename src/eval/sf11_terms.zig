//! Evaluation context, all-color king slider blockers, attack maps, mobility,
//! pieces, king danger, passed pawns, threats, and space for `sf_11` (`9587eeeb`).
const std = @import("std");
const attacks = @import("../chess/attacks.zig");
const position = @import("../chess/position.zig");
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

    pub fn init(pos: *const position.Position, pe: *PawnEntry, p: *const Values) EvalContext {
        var ctx = EvalContext{
            .pos = pos,
            .pe = pe,
            .p = p,
        };
        ctx.blockers_for_king[0] = sliderBlockers(
            pos,
            pos.physical.by_color[1],
            pos.physical.king_square[0].index(),
        );
        ctx.blockers_for_king[1] = sliderBlockers(
            pos,
            pos.physical.by_color[0],
            pos.physical.king_square[1].index(),
        );
        ctx.initializeSide(.white);
        ctx.initializeSide(.black);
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
        const occ = pos.physical.occupied();
        const all_queens = pos.physical.by_type[types.PieceType.queen.index()];
        const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
        const ksq_us: usize = pos.physical.king_square[us_idx].index();

        var score: Tapered = .{};
        self.attacked_by[us_idx][pt_idx] = 0;

        var bb_pieces = pos.physical.pieces(us, pt);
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

            if ((b & self.king_ring[them_idx]) != 0) {
                self.king_attackers_count[us_idx] += 1;
                self.king_attackers_weight[us_idx] += p.king_attack_weights[pt_idx - 2];
                self.king_attacks_count[us_idx] += @intCast(@popCount(b & self.attacked_by[them_idx][types.PieceType.king.index()]));
            } else if (pt == .rook and (sf11_pawns.fileBb(sq & 7) & self.king_ring[them_idx]) != 0) {
                score.addScore2(p.rook_on_king_ring);
            } else if (pt == .bishop and (attacks.bishop(sq_enum, all_pawns) & self.king_ring[them_idx]) != 0) {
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

                    if (sf11_pawns.moreThanOne(attacks.bishop(sq_enum, all_pawns) & center)) {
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
                const enemy_minor_major_sliders = pos.physical.pieces(them, .rook) |
                    pos.physical.pieces(them, .bishop);
                if (sliderBlockers(pos, enemy_minor_major_sliders, sq) != 0) {
                    score.subScore2(p.weak_queen);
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
};
