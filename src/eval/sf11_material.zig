//! Material info, phase, pawnless scale factors, polynomial imbalance, and
//! piece-square accumulation for the rebuilt `sf_11` (`9587eeeb`) HCE (`B.1.1`).
const std = @import("std");
const position = @import("../chess/position.zig");
const types = @import("../chess/types.zig");
const sf11_params = @import("sf11_params.zig");

const Tapered = sf11_params.Tapered;
const Values = sf11_params.Values;

pub const MaterialInfo = struct {
    npm: [2]u16 = @splat(0),
    imbalance: i32 = 0,
    factor: [2]u8 = .{ 64, 64 },
    phase: u8 = 0,
    queens_mask: u2 = 0,
    phase_bucket: u3 = 0,
};

inline fn pieceCount(pos: *const position.Position, side: types.Color, pt: types.PieceType) i32 {
    return pos.physical.piece_count[types.Piece.make(side, pt).index()];
}

fn imbalanceSide(comptime us: usize, pc: [2][6]i32, p: *const Values) i32 {
    const them: usize = us ^ 1;
    var bonus: i32 = 0;
    inline for (0..6) |pt1| {
        const c1 = pc[us][pt1];
        if (c1 != 0) {
            var v: i32 = @as(i32, p.quadratic_ours[pt1][pt1]) * c1;
            inline for (0..pt1) |pt2| {
                v += @as(i32, p.quadratic_ours[pt1][pt2]) * pc[us][pt2] +
                    @as(i32, p.quadratic_theirs[pt1][pt2]) * pc[them][pt2];
            }
            bonus += c1 * v;
        }
    }
    return bonus;
}

/// Computes `MaterialInfo` inline from `pos.physical.piece_count` with zero
/// `PositionState` growth and zero allocations.
pub fn computeMaterialInfo(pos: *const position.Position, p: *const Values) MaterialInfo {
    const s = sf11_params.structure_defaults;

    const wp = pieceCount(pos, .white, .pawn);
    const wn = pieceCount(pos, .white, .knight);
    const wb = pieceCount(pos, .white, .bishop);
    const wr = pieceCount(pos, .white, .rook);
    const wq = pieceCount(pos, .white, .queen);

    const bp = pieceCount(pos, .black, .pawn);
    const bn = pieceCount(pos, .black, .knight);
    const bb = pieceCount(pos, .black, .bishop);
    const br = pieceCount(pos, .black, .rook);
    const bq = pieceCount(pos, .black, .queen);

    const npm_w: i32 = wn * sf11_params.npm_ref[1] +
        wb * sf11_params.npm_ref[2] +
        wr * sf11_params.npm_ref[3] +
        wq * sf11_params.npm_ref[4];
    const npm_b: i32 = bn * sf11_params.npm_ref[1] +
        bb * sf11_params.npm_ref[2] +
        br * sf11_params.npm_ref[3] +
        bq * sf11_params.npm_ref[4];

    const npm_clamped: i32 = std.math.clamp(npm_w + npm_b, s.endgame_limit, s.midgame_limit);
    const ph: u8 = @intCast(@divTrunc((npm_clamped - s.endgame_limit) * 128, s.midgame_limit - s.endgame_limit));

    const bishop_val: i32 = sf11_params.npm_ref[2];
    const rook_val: i32 = sf11_params.npm_ref[3];

    var factor = [2]u8{ 64, 64 };
    if (wp == 0 and npm_w - npm_b <= bishop_val) {
        factor[0] = if (npm_w < rook_val)
            s.sf_pawnless_draw
        else if (npm_b <= bishop_val)
            s.sf_pawnless_small
        else
            s.sf_pawnless_medium;
    }
    if (bp == 0 and npm_b - npm_w <= bishop_val) {
        factor[1] = if (npm_b < rook_val)
            s.sf_pawnless_draw
        else if (npm_w <= bishop_val)
            s.sf_pawnless_small
        else
            s.sf_pawnless_medium;
    }

    const pc = [2][6]i32{
        .{ @intFromBool(wb > 1), wp, wn, wb, wr, wq },
        .{ @intFromBool(bb > 1), bp, bn, bb, br, bq },
    };
    const imb = @divTrunc(imbalanceSide(0, pc, p) - imbalanceSide(1, pc, p), 16);

    const queens_mask: u2 = @as(u2, @intFromBool(wq > 0)) | (@as(u2, @intFromBool(bq > 0)) << 1);
    const phase_bucket: u3 = @intCast(@min(@as(u16, ph) >> 4, 7));

    return .{
        .npm = .{
            @intCast(@min(npm_w, std.math.maxInt(u16))),
            @intCast(@min(npm_b, std.math.maxInt(u16))),
        },
        .imbalance = imb,
        .factor = factor,
        .phase = ph,
        .queens_mask = queens_mask,
        .phase_bucket = phase_bucket,
    };
}

/// Computes exact `sf_11` `psq_score` (material + 64-square PST) from White's POV
/// in separate 32-bit `mg`/`eg` accumulators.
pub fn computePsq(pos: *const position.Position, p: *const Values) Tapered {
    var total: Tapered = .{};
    inline for ([_]types.PieceType{ .pawn, .knight, .bishop, .rook, .queen, .king }) |pt| {
        const pt_idx = pt.index() - 1;
        const val_mg: i32 = p.piece_mg[pt_idx];
        const val_eg: i32 = p.piece_eg[pt_idx];

        var wb = pos.physical.pieces(.white, pt);
        while (wb != 0) {
            const sq: usize = @intCast(@ctz(wb));
            wb &= wb - 1;
            total.mg += val_mg + p.pst_mg[pt_idx][sq];
            total.eg += val_eg + p.pst_eg[pt_idx][sq];
        }

        var bb = pos.physical.pieces(.black, pt);
        while (bb != 0) {
            const sq: usize = @intCast(@ctz(bb));
            bb &= bb - 1;
            const rel_sq = sq ^ 56;
            total.mg -= val_mg + p.pst_mg[pt_idx][rel_sq];
            total.eg -= val_eg + p.pst_eg[pt_idx][rel_sq];
        }
    }
    return total;
}
