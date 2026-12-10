//! Position-level attack and king-safety queries.
const std = @import("std");
const attacks = @import("attacks.zig");
const position = @import("position.zig");
const types = @import("types.zig");

pub const CheckInfo = struct {
    blockers_for_enemy_king: types.Bitboard,
    bishop_checks: types.Bitboard,
    rook_checks: types.Bitboard,

    pub inline fn checkingSquares(
        self: CheckInfo,
        value: *const position.Position,
        piece_type: types.PieceType,
    ) types.Bitboard {
        const them = value.side_to_move.opposite();
        const enemy_king = kingSquare(value, them);
        return switch (piece_type) {
            .pawn => attacks.pawn[them.index()][enemy_king.index()],
            .knight => attacks.knight[enemy_king.index()],
            .bishop => self.bishop_checks,
            .rook => self.rook_checks,
            .queen => self.bishop_checks | self.rook_checks,
            .king, .none => 0,
        };
    }
};

/// Computes all pieces (both colors) that are the sole occupant between
/// `king_color`'s king and a slider of `king_color.opposite()`.
pub fn computeKingBlockers(
    value: *const position.Position,
    king_color: types.Color,
) types.Bitboard {
    const pinner_color = king_color.opposite();
    const king = kingSquare(value, king_color);
    const occupied = value.physical.occupied();
    var snipers = (attacks.bishop_rays[king.index()] &
        (value.physical.pieces(pinner_color, .bishop) | value.physical.pieces(pinner_color, .queen))) |
        (attacks.rook_rays[king.index()] &
            (value.physical.pieces(pinner_color, .rook) | value.physical.pieces(pinner_color, .queen)));
    var blockers_out: types.Bitboard = 0;
    while (snipers != 0) {
        const sniper = types.Square.fromIndex(@intCast(@ctz(snipers)));
        snipers &= snipers - 1;
        const between = attacks.between[king.index()][sniper.index()] & occupied;
        if (between != 0 and (between & (between - 1)) == 0) {
            blockers_out |= between;
        }
    }
    return blockers_out;
}

/// Computes pieces of `blocker_color` that are the sole occupant between
/// `king_color`'s king and a slider of `king_color.opposite()`.
///
/// - When `blocker_color == king_color`, this returns `king_color`'s absolutely
///   pinned pieces.
/// - When `blocker_color == king_color.opposite()`, this returns discovered-check
///   candidates for `blocker_color` against `king_color`'s king.
pub fn computeSliderBlockers(
    value: *const position.Position,
    king_color: types.Color,
    blocker_color: types.Color,
) types.Bitboard {
    return computeKingBlockers(value, king_color) & value.physical.by_color[blocker_color.index()];
}

noinline fn populateKingBlockers(value: *const position.Position) types.Bitboard {
    @branchHint(.cold);
    const current = value.current;
    current.pinned = computeKingBlockers(value, value.side_to_move);
    current.cache_flags |= position.PositionState.cache_pinned;
    return current.pinned;
}

/// Returns all-color slider blockers for the side-to-move king, lazily cached
/// on `PositionState.pinned` on first demand at this node.
pub inline fn kingBlockersForStm(value: *const position.Position) types.Bitboard {
    const current = value.current;
    if ((current.cache_flags & position.PositionState.cache_pinned) == 0) {
        return populateKingBlockers(value);
    }
    return current.pinned;
}

/// Returns the side-to-move's absolutely pinned pieces, lazily cached on
/// `PositionState` on first demand at this node.
pub inline fn pinnedPieces(value: *const position.Position) types.Bitboard {
    return kingBlockersForStm(value) & value.physical.by_color[value.side_to_move.index()];
}

noinline fn populateCheckInfo(value: *const position.Position) void {
    @branchHint(.cold);
    const current = value.current;
    const us = value.side_to_move;
    const them = us.opposite();
    const enemy_king = kingSquare(value, them);
    const occupied = value.physical.occupied();
    current.blockers_for_enemy_king = computeSliderBlockers(value, them, us);
    current.bishop_check_squares = attacks.bishop(enemy_king, occupied);
    current.rook_check_squares = attacks.rook(enemy_king, occupied);
    current.cache_flags |= position.PositionState.cache_check_info;
}

/// Returns the side-to-move's discovered-check blockers and direct slider check
/// squares against the opponent king, lazily cached on `PositionState`.
pub inline fn checkInfo(value: *const position.Position) CheckInfo {
    const current = value.current;
    if ((current.cache_flags & position.PositionState.cache_check_info) == 0) {
        populateCheckInfo(value);
    }
    return .{
        .blockers_for_enemy_king = current.blockers_for_enemy_king,
        .bishop_checks = current.bishop_check_squares,
        .rook_checks = current.rook_check_squares,
    };
}

pub fn kingSquare(value: *const position.Position, color: types.Color) types.Square {
    const square = value.physical.king_square[color.index()];
    std.debug.assert(square != .none and value.physical.pieceOn(square) == types.Piece.make(color, .king));
    return square;
}

pub inline fn attackersTo(
    value: *const position.Position,
    square: types.Square,
    occupied: types.Bitboard,
) types.Bitboard {
    const physical = &value.physical;
    const pawns = physical.by_type[types.PieceType.pawn.index()];
    const knights = physical.by_type[types.PieceType.knight.index()];
    const bishops = physical.by_type[types.PieceType.bishop.index()];
    const rooks = physical.by_type[types.PieceType.rook.index()];
    const queens = physical.by_type[types.PieceType.queen.index()];
    const kings = physical.by_type[types.PieceType.king.index()];
    return ((attacks.pawn[types.Color.black.index()][square.index()] &
        pawns & physical.by_color[types.Color.white.index()]) |
        (attacks.pawn[types.Color.white.index()][square.index()] &
            pawns & physical.by_color[types.Color.black.index()]) |
        (attacks.knight[square.index()] & knights) |
        (attacks.bishop(square, occupied) & (bishops | queens)) |
        (attacks.rook(square, occupied) & (rooks | queens)) |
        (attacks.king[square.index()] & kings)) & occupied;
}

pub fn attackersToBy(
    value: *const position.Position,
    square: types.Square,
    occupied: types.Bitboard,
    color: types.Color,
) types.Bitboard {
    return attackersToByExcluding(value, square, occupied, color, 0);
}

/// Computes attacks after hypothetical captures without mutating the position.
/// `excluded` removes captured pieces whose destination remains occupied by the
/// mover and therefore cannot be represented by occupancy alone.
pub fn attackersToByExcluding(
    value: *const position.Position,
    square: types.Square,
    occupied: types.Bitboard,
    color: types.Color,
    excluded: types.Bitboard,
) types.Bitboard {
    const physical = &value.physical;
    const present = physical.by_color[color.index()] & occupied & ~excluded;
    const pawns = physical.by_type[types.PieceType.pawn.index()] & present;
    const knights = physical.by_type[types.PieceType.knight.index()] & present;
    const bishops = physical.by_type[types.PieceType.bishop.index()] & present;
    const rooks = physical.by_type[types.PieceType.rook.index()] & present;
    const queens = physical.by_type[types.PieceType.queen.index()] & present;
    const kings = physical.by_type[types.PieceType.king.index()] & present;

    return (attacks.pawn[color.opposite().index()][square.index()] & pawns) |
        (attacks.knight[square.index()] & knights) |
        (attacks.bishop(square, occupied) & (bishops | queens)) |
        (attacks.rook(square, occupied) & (rooks | queens)) |
        (attacks.king[square.index()] & kings);
}

pub fn isAttacked(value: *const position.Position, square: types.Square, by: types.Color) bool {
    return isAttackedByExcluding(value, square, value.physical.occupied(), by, 0);
}

/// Boolean king-safety query ordered from cheap leapers to sliding attacks.
/// `excluded` has the same hypothetical-capture meaning as in
/// `attackersToByExcluding`.
pub inline fn isAttackedByExcluding(
    value: *const position.Position,
    square: types.Square,
    occupied: types.Bitboard,
    color: types.Color,
    excluded: types.Bitboard,
) bool {
    const physical = &value.physical;
    const present = physical.by_color[color.index()] & occupied & ~excluded;
    if (attacks.pawn[color.opposite().index()][square.index()] &
        physical.by_type[types.PieceType.pawn.index()] & present != 0) return true;
    if (attacks.knight[square.index()] &
        physical.by_type[types.PieceType.knight.index()] & present != 0) return true;
    if (attacks.king[square.index()] &
        physical.by_type[types.PieceType.king.index()] & present != 0) return true;
    const bq = (physical.by_type[types.PieceType.bishop.index()] |
        physical.by_type[types.PieceType.queen.index()]) & present;
    if (bq != 0 and (attacks.bishop(square, occupied) & bq) != 0) return true;
    const rq = (physical.by_type[types.PieceType.rook.index()] |
        physical.by_type[types.PieceType.queen.index()]) & present;
    return rq != 0 and (attacks.rook(square, occupied) & rq) != 0;
}

pub fn hasLegalEnPassantCapture(
    value: *const position.Position,
    target: types.Square,
    capturer: types.Color,
) bool {
    if (target == .none) return false;
    const candidates = attacks.pawn[capturer.opposite().index()][target.index()] &
        value.physical.pieces(capturer, .pawn);
    var remaining = candidates;
    while (remaining != 0) {
        const from = types.Square.fromIndex(@intCast(@ctz(remaining)));
        if (isLegalEnPassantFrom(value, from, target, capturer)) return true;
        remaining &= remaining - 1;
    }
    return false;
}

pub fn isLegalEnPassantFrom(
    value: *const position.Position,
    from: types.Square,
    target: types.Square,
    capturer: types.Color,
) bool {
    if (from == .none or target == .none) return false;
    const physical = &value.physical;
    const required_rank: types.Rank = if (capturer == .white) .six else .three;
    if (target.rank() != required_rank) return false;
    if (physical.pieceOn(from) != types.Piece.make(capturer, .pawn)) return false;
    if (physical.pieceOn(target) != .none) return false;
    if (attacks.pawn[capturer.index()][from.index()] & target.bit() == 0) return false;

    const capture_offset: i8 = if (capturer == .white) -8 else 8;
    const captured_index: i8 = @as(i8, @intCast(target.index())) + capture_offset;
    if (captured_index < 0 or captured_index >= 64) return false;
    const captured = types.Square.fromIndex(@intCast(captured_index));
    if (physical.pieceOn(captured) != types.Piece.make(capturer.opposite(), .pawn)) return false;
    const origin_index = @as(i8, @intCast(target.index())) - capture_offset;
    const origin = types.Square.fromIndex(@intCast(origin_index));
    if (physical.pieceOn(origin) != .none) return false;

    var occupied = physical.occupied();
    occupied &= ~from.bit();
    occupied &= ~captured.bit();
    occupied |= target.bit();
    return !isAttackedByExcluding(
        value,
        kingSquare(value, capturer),
        occupied,
        capturer.opposite(),
        0,
    );
}

test "attack queries respect color and hypothetical occupancy" {
    // The query is a board fact consumed by FEN validation, legal king/EP
    // handling, move generation and SEE. Removed hypothetical pieces cannot
    // remain attackers merely because their physical bitboard is unchanged.
    var root: position.PositionState = .{};
    var value = position.Position.initEmpty(&root);
    value.physical.board[types.Square.e1.index()] = .white_king;
    value.physical.board[types.Square.e8.index()] = .black_king;
    value.physical.board[types.Square.d2.index()] = .white_pawn;
    value.physical.board[types.Square.b4.index()] = .black_bishop;
    value.physical.by_type[types.PieceType.none.index()] = types.Square.e1.bit() |
        types.Square.e8.bit() | types.Square.d2.bit() | types.Square.b4.bit();
    value.physical.by_type[types.PieceType.pawn.index()] = types.Square.d2.bit();
    value.physical.by_type[types.PieceType.bishop.index()] = types.Square.b4.bit();
    value.physical.by_type[types.PieceType.king.index()] = types.Square.e1.bit() |
        types.Square.e8.bit();
    value.physical.by_color[types.Color.white.index()] = types.Square.e1.bit() |
        types.Square.d2.bit();
    value.physical.by_color[types.Color.black.index()] = types.Square.e8.bit() |
        types.Square.b4.bit();
    value.physical.piece_count[types.Piece.white_king.index()] = 1;
    value.physical.piece_count[types.Piece.black_king.index()] = 1;
    value.physical.piece_count[types.Piece.white_pawn.index()] = 1;
    value.physical.piece_count[types.Piece.black_bishop.index()] = 1;
    value.physical.king_square = .{ .e1, .e8 };

    try std.testing.expect(attackersToBy(&value, .e3, value.physical.occupied(), .white) &
        types.Square.d2.bit() != 0);
    try std.testing.expect(!isAttacked(&value, .e1, .black));
    try std.testing.expect(attackersToBy(
        &value,
        .e1,
        value.physical.occupied() & ~types.Square.d2.bit(),
        .black,
    ) & types.Square.b4.bit() != 0);
    try std.testing.expectEqual(
        @as(types.Bitboard, 0),
        attackersToBy(
            &value,
            .e3,
            value.physical.occupied() & ~types.Square.d2.bit(),
            .white,
        ),
    );
}

test "lazy pinnedPieces and checkInfo caches populate on demand and reset on transition" {
    const fen = @import("fen.zig");
    const move = @import("move.zig");
    const state = @import("state.zig");
    const transition = @import("transition.zig");

    var root: position.PositionState = .{};
    // White Re2 is pinned to Ke1 by Black Re8; White Nf6 blocks White Rf1 from Black Kf8.
    var value = try fen.parse("4rk2/8/5N2/8/8/8/4R3/4KR2 w - - 0 1", &root);
    try std.testing.expectEqual(@as(u8, 0), root.cache_flags);
    try std.testing.expectEqual(types.Square.e2.bit(), pinnedPieces(&value));
    try std.testing.expect((root.cache_flags & position.PositionState.cache_pinned) != 0);
    try std.testing.expect((root.cache_flags & position.PositionState.cache_check_info) == 0);
    try std.testing.expect(state.isConsistent(&value));

    const info = checkInfo(&value);
    try std.testing.expectEqual(types.Square.f6.bit(), info.blockers_for_enemy_king);
    try std.testing.expect((info.rook_checks & types.Square.f7.bit()) != 0);
    try std.testing.expect((root.cache_flags & position.PositionState.cache_check_info) != 0);
    try std.testing.expect(state.isConsistent(&value));

    var child: position.PositionState = .{
        .cache_flags = position.PositionState.cache_pinned | position.PositionState.cache_check_info,
        .pinned = ~@as(types.Bitboard, 0),
        .blockers_for_enemy_king = ~@as(types.Bitboard, 0),
    };
    transition.makeMove(&value, move.Move.normal(.f6, .d7), &child);
    try std.testing.expectEqual(@as(u8, 0), child.cache_flags);
    try std.testing.expect(state.isConsistent(&value));
    _ = pinnedPieces(&value);
    _ = checkInfo(&value);
    try std.testing.expect(state.isConsistent(&value));
    transition.unmakeMove(&value, move.Move.normal(.f6, .d7));
    try std.testing.expect(state.isConsistent(&value));

    // Enemy piece blocking an enemy slider against our king must appear in
    // `kingBlockersForStm` (all-color) but NOT in `pinnedPieces` (friendly only).
    var enemy_root: position.PositionState = .{};
    var enemy_blocker = try fen.parse("4rk2/8/8/8/4n3/8/8/4K3 w - - 0 1", &enemy_root);
    try std.testing.expectEqual(types.Square.e4.bit(), kingBlockersForStm(&enemy_blocker));
    try std.testing.expectEqual(@as(types.Bitboard, 0), pinnedPieces(&enemy_blocker));
    try std.testing.expect(state.isConsistent(&enemy_blocker));
}
