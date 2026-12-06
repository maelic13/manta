//! Configurable, allocation-free static exchange evaluation.
const std = @import("std");
const attacks = @import("attacks.zig");
const fen = @import("fen.zig");
const move = @import("move.zig");
const movegen = @import("movegen.zig");
const position = @import("position.zig");
const queries = @import("queries.zig");
const state = @import("state.zig");
const transition = @import("transition.zig");
const types = @import("types.zig");

/// SEE is a board service, so evaluation owns the values and supplies them.
/// This prevents the board layer from freezing provisional HCE constants.
pub const PieceValues = struct {
    pawn: i32,
    knight: i32,
    bishop: i32,
    rook: i32,
    queen: i32,
    king: i32,

    pub inline fn of(self: PieceValues, piece_type: types.PieceType) i32 {
        return switch (piece_type) {
            .none => 0,
            .pawn => self.pawn,
            .knight => self.knight,
            .bishop => self.bishop,
            .rook => self.rook,
            .queen => self.queen,
            .king => self.king,
        };
    }

    pub fn isValid(self: PieceValues) bool {
        return self.pawn >= 0 and self.knight >= 0 and self.bishop >= 0 and
            self.rook >= 0 and self.queen >= 0 and self.king >= 0;
    }
};

/// Reports whether a legal move meets `threshold` under static exchange.
///
/// A quiet move is priced by the same exchange as a capture, with no initial
/// gain: the mover arrives on an empty square and the opponent may take it
/// there. Castling keeps the conventional zero value.
///
/// Recaptures are filtered by full king safety (dynamic absolute pins along
/// the exchange occupancy and unfiltered king-recapture legality). `.king` is
/// always ordered last regardless of `values.king`.
pub fn atLeast(
    value: *const position.Position,
    chess_move: move.Move,
    threshold: i32,
    comptime values: PieceValues,
) bool {
    std.debug.assert(values.isValid());
    if (std.debug.runtime_safety) {
        std.debug.assert(movegen.isLegal(value, chess_move));
    }

    const kind = chess_move.kind();
    if (kind == .castling) {
        return threshold <= 0;
    }

    const target = chess_move.to();
    const initial_gain: i32 = values.of(capturedType(value, chess_move)) +
        promotionBonusForMove(chess_move, values);
    var balance: i32 = initial_gain - threshold;
    if (balance < 0) return false;

    const from = chess_move.from();
    const moving = value.physical.pieceOn(from).pieceType();
    // A legal king move cannot be recaptured, regardless of `values.king`.
    if (moving == .king) return true;

    const occupant = if (kind == .promotion)
        chess_move.promotionPiece()
    else
        moving;
    const promo_sq = target.rank() == .one or target.rank() == .eight;
    balance = values.of(occupant) - balance;
    if (balance <= 0 and !promo_sq) return true;

    const us = value.side_to_move;
    const them = us.opposite();
    const from_bit = from.bit();
    const target_bit = target.bit();

    var occupied = value.physical.occupied() ^ from_bit;
    if (kind == .en_passant) {
        occupied ^= enPassantCapturedSquare(target, us).bit();
    } else {
        occupied &= ~target_bit;
    }

    var attackers = queries.attackersTo(value, target, occupied);
    // Nobody of the opponent side attacks `target`: pin filtering only removes
    // attackers, so exiting here is exact and skips all pin/sniper work.
    if ((attackers & value.physical.by_color[them.index()]) == 0) return true;

    const snipers = computeSnipers(value);
    if (discoversCheckAwayFromTarget(value, from, target_bit, us, occupied, snipers)) {
        return true;
    }
    if (promo_sq and
        balance + promoThreat(value, attackers, them, occupied, target_bit, snipers, values) <= 0)
    {
        return true;
    }

    const order = comptime nonKingPieceOrder(values);
    const bishops_queens = value.physical.by_type[types.PieceType.bishop.index()] |
        value.physical.by_type[types.PieceType.queen.index()];
    const rooks_queens = value.physical.by_type[types.PieceType.rook.index()] |
        value.physical.by_type[types.PieceType.queen.index()];

    var side = us;
    var result: i32 = 1;
    while (true) {
        side = side.opposite();
        attackers &= occupied;
        const side_attackers = attackers & value.physical.by_color[side.index()];
        if (side_attackers == 0) break;

        const side_snipers = snipers[side.index()] & occupied;
        var attacker_bb: types.Bitboard = 0;
        var attacker_type: types.PieceType = .none;
        inline for (order) |pt| {
            const raw = side_attackers & value.physical.by_type[pt.index()];
            if (raw != 0) {
                const candidates = if (side_snipers != 0)
                    pinFilteredSnipers(value, raw, side, occupied, target_bit, side_snipers)
                else
                    raw;
                if (candidates != 0) {
                    attacker_bb = candidates;
                    attacker_type = pt;
                    break;
                }
            }
        }
        if (attacker_type == .none) {
            // King recapture is always last and legal iff the opponent has no
            // remaining attackers on `target` (unfiltered so a pinned defender
            // still forbids a king capture).
            if ((side_attackers & value.physical.by_type[types.PieceType.king.index()]) != 0 and
                (attackers & value.physical.by_color[side.opposite().index()]) == 0)
            {
                result ^= 1;
            }
            break;
        }

        result ^= 1;
        balance = values.of(attacker_type) - balance;
        if (balance < result and !promo_sq) break;

        const lva_bit = attacker_bb & (~attacker_bb +% 1);
        occupied ^= lva_bit;
        if ((snipers[side.opposite().index()] & occupied) != 0) {
            const lva_sq = types.Square.fromIndex(@intCast(@ctz(lva_bit)));
            if (discoversCheckAwayFromTarget(value, lva_sq, target_bit, side, occupied, snipers)) {
                break;
            }
        }
        attackers &= occupied;
        if (attacker_type == .pawn or attacker_type == .bishop or attacker_type == .queen) {
            attackers |= attacks.bishop(target, occupied) & bishops_queens & occupied;
        }
        if (attacker_type == .rook or attacker_type == .queen) {
            attackers |= attacks.rook(target, occupied) & rooks_queens & occupied;
        }
        if (promo_sq and
            balance + promoThreat(value, attackers, side.opposite(), occupied, target_bit, snipers, values) < result)
        {
            break;
        }
    }
    return result != 0;
}

/// Computes the exact static exchange score of a legal move under `values`.
pub fn of(
    value: *const position.Position,
    chess_move: move.Move,
    comptime values: PieceValues,
) i32 {
    std.debug.assert(values.isValid());
    if (std.debug.runtime_safety) {
        std.debug.assert(movegen.isLegal(value, chess_move));
    }

    const kind = chess_move.kind();
    if (kind == .castling) return 0;

    const us = value.side_to_move;
    const from = chess_move.from();
    const target = chess_move.to();
    const from_bit = from.bit();
    const target_bit = target.bit();
    const moving = value.physical.pieceOn(from).pieceType();
    var occupant = if (kind == .promotion)
        chess_move.promotionPiece()
    else
        moving;

    var gains: [32]i32 = undefined;
    gains[0] = values.of(capturedType(value, chess_move)) +
        promotionBonusForMove(chess_move, values);
    if (moving == .king) return gains[0];

    var occupied = value.physical.occupied() ^ from_bit;
    if (kind == .en_passant) {
        occupied ^= enPassantCapturedSquare(target, us).bit();
    } else {
        occupied &= ~target_bit;
    }

    var attackers = queries.attackersTo(value, target, occupied) & occupied;
    if ((attackers & value.physical.by_color[us.opposite().index()]) == 0) return gains[0];

    const snipers = computeSnipers(value);
    if (discoversCheckAwayFromTarget(value, from, target_bit, us, occupied, snipers)) {
        return gains[0];
    }

    const order = comptime nonKingPieceOrder(values);
    const bishops_queens = value.physical.by_type[types.PieceType.bishop.index()] |
        value.physical.by_type[types.PieceType.queen.index()];
    const rooks_queens = value.physical.by_type[types.PieceType.rook.index()] |
        value.physical.by_type[types.PieceType.queen.index()];

    var side = us.opposite();
    var depth: usize = 0;
    while (true) {
        attackers &= occupied;
        const side_attackers = attackers & value.physical.by_color[side.index()];
        if (side_attackers == 0) break;

        var attacker_bb: types.Bitboard = 0;
        var attacker_type: types.PieceType = .none;
        inline for (order) |pt| {
            const candidates = pinFiltered(
                value,
                side_attackers & value.physical.by_type[pt.index()],
                side,
                occupied,
                target_bit,
                snipers,
            );
            if (candidates != 0) {
                attacker_bb = candidates;
                attacker_type = pt;
                break;
            }
        }
        if (attacker_type == .none) {
            if ((side_attackers & value.physical.by_type[types.PieceType.king.index()]) != 0 and
                (attackers & value.physical.by_color[side.opposite().index()]) == 0)
            {
                std.debug.assert(depth + 1 < gains.len);
                depth += 1;
                gains[depth] = values.of(occupant) - gains[depth - 1];
            }
            break;
        }

        std.debug.assert(depth + 1 < gains.len);
        depth += 1;
        const promotes = attacker_type == .pawn and
            types.relativeRank(side, target.rank()) == .eight;
        gains[depth] = values.of(occupant) +
            promotionBonus(promotes, .queen, values) - gains[depth - 1];
        occupant = if (promotes) .queen else attacker_type;

        const lva_bit = attacker_bb & (~attacker_bb +% 1);
        const lva_sq = types.Square.fromIndex(@intCast(@ctz(lva_bit)));
        occupied ^= lva_bit;
        if (discoversCheckAwayFromTarget(value, lva_sq, target_bit, side, occupied, snipers)) {
            break;
        }
        attackers &= occupied;
        if (attacker_type == .pawn or attacker_type == .bishop or attacker_type == .queen) {
            attackers |= attacks.bishop(target, occupied) & bishops_queens & occupied;
        }
        if (attacker_type == .rook or attacker_type == .queen) {
            attackers |= attacks.rook(target, occupied) & rooks_queens & occupied;
        }
        side = side.opposite();
    }

    while (depth != 0) {
        gains[depth - 1] = -@max(-gains[depth - 1], gains[depth]);
        depth -= 1;
    }
    return gains[0];
}

inline fn computeSnipers(value: *const position.Position) [2]types.Bitboard {
    const physical = &value.physical;
    const rq = physical.by_type[types.PieceType.rook.index()] |
        physical.by_type[types.PieceType.queen.index()];
    const bq = physical.by_type[types.PieceType.bishop.index()] |
        physical.by_type[types.PieceType.queen.index()];
    const wk = queries.kingSquare(value, .white).index();
    const bk = queries.kingSquare(value, .black).index();
    return .{
        ((attacks.rook_rays[wk] & rq) | (attacks.bishop_rays[wk] & bq)) &
            physical.by_color[types.Color.black.index()],
        ((attacks.rook_rays[bk] & rq) | (attacks.bishop_rays[bk] & bq)) &
            physical.by_color[types.Color.white.index()],
    };
}

noinline fn pinFilteredSnipers(
    value: *const position.Position,
    bb: types.Bitboard,
    color: types.Color,
    occupied: types.Bitboard,
    target_bit: types.Bitboard,
    initial_snipers: types.Bitboard,
) types.Bitboard {
    var sn = initial_snipers;
    var filtered = bb;
    const king = queries.kingSquare(value, color);
    while (sn != 0) {
        const sniper = types.Square.fromIndex(@intCast(@ctz(sn)));
        sn &= sn - 1;
        const between = attacks.between[king.index()][sniper.index()] & occupied;
        if ((between & filtered) != 0 and
            (between & (between - 1)) == 0 and
            (attacks.line[king.index()][sniper.index()] & target_bit) == 0)
        {
            filtered ^= between;
        }
    }
    return filtered;
}

inline fn pinFiltered(
    value: *const position.Position,
    bb: types.Bitboard,
    color: types.Color,
    occupied: types.Bitboard,
    target_bit: types.Bitboard,
    snipers: [2]types.Bitboard,
) types.Bitboard {
    const sn = snipers[color.index()] & occupied;
    if (sn == 0 or bb == 0) return bb;
    return pinFilteredSnipers(value, bb, color, occupied, target_bit, sn);
}

inline fn promoThreat(
    value: *const position.Position,
    attackers: types.Bitboard,
    color: types.Color,
    occupied: types.Bitboard,
    target_bit: types.Bitboard,
    snipers: [2]types.Bitboard,
    comptime values: PieceValues,
) i32 {
    const pawns = pinFiltered(
        value,
        attackers & value.physical.pieces(color, .pawn),
        color,
        occupied,
        target_bit,
        snipers,
    );
    return if (pawns != 0) @max(@as(i32, 0), values.queen - values.pawn) else 0;
}

/// Returns non-king piece types sorted by ascending `values`. `.king` is never
/// part of this table and is always evaluated last regardless of `values.king`.
fn nonKingPieceOrder(comptime values: PieceValues) [5]types.PieceType {
    var result = [_]types.PieceType{ .pawn, .knight, .bishop, .rook, .queen };
    for (1..result.len) |index| {
        const selected = result[index];
        var insertion = index;
        while (insertion != 0 and values.of(selected) < values.of(result[insertion - 1])) {
            result[insertion] = result[insertion - 1];
            insertion -= 1;
        }
        result[insertion] = selected;
    }
    return result;
}

/// A capture can vacate a slider line and check the opposing king somewhere
/// other than the contested square. A nominal recapture on `target` cannot
/// answer that check, so the exchange ends after the checking capture.
inline fn discoversCheckAwayFromTarget(
    value: *const position.Position,
    from: types.Square,
    target_bit: types.Bitboard,
    mover: types.Color,
    occupied_without_from: types.Bitboard,
    snipers: [2]types.Bitboard,
) bool {
    const enemy = mover.opposite();
    const candidate_snipers = snipers[enemy.index()] & occupied_without_from;
    if (candidate_snipers == 0) return false;
    const enemy_king = queries.kingSquare(value, enemy);
    const from_bit = from.bit();
    if (((attacks.rook_rays[enemy_king.index()] | attacks.bishop_rays[enemy_king.index()]) & from_bit) == 0) {
        return false;
    }
    const occ = occupied_without_from | target_bit;
    if ((attacks.rook_rays[enemy_king.index()] & from_bit) != 0) {
        return (attacks.rook(enemy_king, occ) &
            (value.physical.by_type[types.PieceType.rook.index()] |
                value.physical.by_type[types.PieceType.queen.index()]) &
            candidate_snipers) != 0;
    }
    return (attacks.bishop(enemy_king, occ) &
        (value.physical.by_type[types.PieceType.bishop.index()] |
            value.physical.by_type[types.PieceType.queen.index()]) &
        candidate_snipers) != 0;
}

inline fn capturedType(value: *const position.Position, chess_move: move.Move) types.PieceType {
    if (chess_move.kind() == .en_passant) return .pawn;
    const captured = value.physical.pieceOn(chess_move.to());
    return if (captured == .none) .none else captured.pieceType();
}

inline fn promotionBonus(promotes: bool, promoted: types.PieceType, values: PieceValues) i32 {
    if (!promotes) return 0;
    return values.of(promoted) - values.pawn;
}

inline fn promotionBonusForMove(chess_move: move.Move, values: PieceValues) i32 {
    return if (chess_move.kind() == .promotion)
        promotionBonus(true, chess_move.promotionPiece(), values)
    else
        0;
}

inline fn enPassantCapturedSquare(target: types.Square, capturer: types.Color) types.Square {
    const offset: i8 = if (capturer == .white) -8 else 8;
    return types.Square.fromIndex(@intCast(@as(i8, @intCast(target.index())) + offset));
}

const test_values = PieceValues{
    .pawn = 100,
    .knight = 320,
    .bishop = 330,
    .rook = 500,
    .queen = 900,
    .king = 20_000,
};

const hce_like_zero_king_values = PieceValues{
    .pawn = 100,
    .knight = 300,
    .bishop = 300,
    .rook = 500,
    .queen = 900,
    .king = 0,
};

/// Independent exact legal-capture minimax used only by tests. Unlike the
/// production swap-list implementation, it makes moves and generates every
/// legal recapture to the contested square.
fn oracleReply(value: *position.Position, target: types.Square, values: PieceValues) i32 {
    var captures = position.MoveList.init();
    movegen.generate(.captures, value, &captures);
    var best: i32 = 0;
    for (captures.slice()) |candidate| {
        if (candidate.to() != target) continue;
        const immediate = values.of(capturedType(value, candidate)) +
            promotionBonusForMove(candidate, values);
        var child: position.PositionState = .{};
        transition.makeMove(value, candidate, &child);
        const result = immediate - oracleReply(value, target, values);
        transition.unmakeMove(value, candidate);
        best = @max(best, result);
    }
    return best;
}

fn oracleScore(value: *position.Position, chess_move: move.Move, values: PieceValues) i32 {
    const immediate = values.of(capturedType(value, chess_move)) +
        promotionBonusForMove(chess_move, values);
    const target = chess_move.to();
    var child: position.PositionState = .{};
    transition.makeMove(value, chess_move, &child);
    const result = immediate - oracleReply(value, target, values);
    transition.unmakeMove(value, chess_move);
    return result;
}

test "threshold SEE agrees with legal exchange oracle" {
    const fixtures = [_]struct { fen_text: []const u8, move_text: []const u8 }{
        .{ .fen_text = "4k3/8/8/3q4/4P3/8/8/4K3 w - - 0 1", .move_text = "e4d5" },
        .{ .fen_text = "4k3/8/8/3p4/4P3/8/6b1/4K3 w - - 0 1", .move_text = "e4d5" },
        .{ .fen_text = "4k3/4p3/3n4/2B5/8/8/8/K3R3 w - - 0 1", .move_text = "c5d6" },
        .{ .fen_text = "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1", .move_text = "e5d6" },
        .{ .fen_text = "1r5k/P7/8/8/8/8/8/7K w - - 0 1", .move_text = "a7b8q" },
        // Bxb3 vacates a2 and discovers Ra1+ away from b3. The d4 knight
        // attacks b3 geometrically, but cannot recapture while its king is in
        // check. The make/generate oracle independently enforces that rule.
        .{ .fen_text = "k7/8/8/8/3n4/1p6/B7/R6K w - - 0 1", .move_text = "a2b3" },
    };
    for (fixtures) |fixture| {
        var root: position.PositionState = .{};
        var value = try fen.parse(fixture.fen_text, &root);
        try std.testing.expect(state.isConsistent(&value));
        const chess_move = try @import("notation.zig").parseLegal(&value, fixture.move_text);
        const expected = oracleScore(&value, chess_move, test_values);
        try std.testing.expect(state.isConsistent(&value));
        try std.testing.expectEqual(expected, of(&value, chess_move, test_values));

        var threshold: i32 = -1_000;
        while (threshold <= 1_200) : (threshold += 25) {
            try std.testing.expectEqual(
                expected >= threshold,
                atLeast(&value, chess_move, threshold, test_values),
            );
        }
    }
}

test "pinned recapturer is excluded from SEE" {
    var root: position.PositionState = .{};
    const value = try fen.parse(
        "4k3/4p3/3n4/2B5/8/8/8/K3R3 w - - 0 1",
        &root,
    );
    const chess_move = try @import("notation.zig").parseLegal(&value, "c5d6");
    try std.testing.expect(atLeast(&value, chess_move, 300, test_values));
    try std.testing.expect(!atLeast(&value, chess_move, 325, test_values));
}

test "king recapture is admitted only when the exchange square is safe" {
    const fixtures = [_]struct { fen_text: []const u8, expected: i32 }{
        .{ .fen_text = "4k3/4p3/8/8/8/8/4R3/4K3 w - - 0 1", .expected = -400 },
        .{ .fen_text = "4k3/4p3/8/8/1B6/8/4R3/4K3 w - - 0 1", .expected = 100 },
    };
    for (fixtures) |fixture| {
        var root: position.PositionState = .{};
        const value = try fen.parse(fixture.fen_text, &root);
        try std.testing.expect(state.isConsistent(&value));
        const chess_move = try @import("notation.zig").parseLegal(&value, "e2e7");
        try std.testing.expect(atLeast(&value, chess_move, fixture.expected, test_values));
        try std.testing.expect(!atLeast(&value, chess_move, fixture.expected + 1, test_values));
        try std.testing.expect(atLeast(&value, chess_move, fixture.expected, hce_like_zero_king_values));
        try std.testing.expect(!atLeast(&value, chess_move, fixture.expected + 1, hce_like_zero_king_values));
    }
}

test "king value zero never sorts king ahead of pawn or minor or breaks back-rank promotion" {
    // Regression for A.5.1 defect: with values.king == 0 (Hce.see_values),
    // Black has both an a2 pawn promoting on b1 and a king on c1 attacking b1.
    // The pawn must be chosen before the king, leaving a promoted queen on b1
    // (SEE = 500 - (500 + 800) = -800, not 500 - 500 = 0).
    var root: position.PositionState = .{};
    var value = try fen.parse("7K/8/8/8/8/8/pR6/1rk5 w - - 0 1", &root);
    const chess_move = try @import("notation.zig").parseLegal(&value, "b2b1");
    try std.testing.expectEqual(@as(i32, -800), oracleScore(&value, chess_move, hce_like_zero_king_values));
    try std.testing.expectEqual(@as(i32, -800), of(&value, chess_move, hce_like_zero_king_values));
    try std.testing.expect(atLeast(&value, chess_move, -800, hce_like_zero_king_values));
    try std.testing.expect(!atLeast(&value, chess_move, -799, hce_like_zero_king_values));
}
