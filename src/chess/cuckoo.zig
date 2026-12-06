//! Compile-time Marcel van Kervinck Cuckoo tables for O(1) upcoming repetition detection.
//!
//! Built once at compile time over every reversible non-pawn piece move between
//! two squares (`3,668` entries in an `8,192`-slot Cuckoo table). Given a
//! position and search ply, `upcomingRepetition` checks in O(reversible plies)
//! with O(1) per-ply hash lookups whether the side to move has a reversible
//! piece move that repeats an earlier position in the search tree (or a
//! third-occurrence repetition across the root).
const std = @import("std");
const attacks = @import("attacks.zig");
const draw = @import("draw.zig");
const fen = @import("fen.zig");
const history = @import("history.zig");
const move = @import("move.zig");
const movegen = @import("movegen.zig");
const position = @import("position.zig");
const transition = @import("transition.zig");
const types = @import("types.zig");
const zobrist = @import("zobrist.zig");

pub const table_size: usize = 8192;
const table_mask: usize = table_size - 1;
pub const expected_entries: usize = 3668;

pub const Tables = struct {
    keys: [table_size]types.Key,
    moves: [table_size]move.Move,
};

pub inline fn h1(key: types.Key) usize {
    return @intCast((key >> 32) & table_mask);
}

pub inline fn h2(key: types.Key) usize {
    return @intCast((key >> 48) & table_mask);
}

pub const tables: Tables = makeTables();

fn makeTables() Tables {
    @setEvalBranchQuota(2_000_000);
    var result = Tables{
        .keys = @splat(0),
        .moves = @splat(.none),
    };
    var count: usize = 0;

    inline for ([_]types.Color{ .white, .black }) |color| {
        inline for ([_]types.PieceType{ .knight, .bishop, .rook, .queen, .king }) |piece_type| {
            const piece = types.Piece.make(color, piece_type);
            for (0..64) |s1_idx| {
                const s1 = types.Square.fromIndex(@intCast(s1_idx));
                for (s1_idx + 1..64) |s2_idx| {
                    const s2 = types.Square.fromIndex(@intCast(s2_idx));
                    const reach = switch (piece_type) {
                        .knight => attacks.knight[s1_idx],
                        .bishop => attacks.bishop_rays[s1_idx],
                        .rook => attacks.rook_rays[s1_idx],
                        .queen => attacks.bishop_rays[s1_idx] | attacks.rook_rays[s1_idx],
                        .king => attacks.king[s1_idx],
                        else => unreachable,
                    };
                    if ((reach & s2.bit()) == 0) continue;

                    var chess_move = move.Move.normal(s1, s2);
                    var key = zobrist.tables.piece_square[piece.index()][s1_idx] ^
                        zobrist.tables.piece_square[piece.index()][s2_idx] ^
                        zobrist.tables.side;
                    var slot = h1(key);
                    var steps: usize = 0;
                    while (true) {
                        std.mem.swap(types.Key, &result.keys[slot], &key);
                        std.mem.swap(move.Move, &result.moves[slot], &chess_move);
                        if (chess_move.raw() == move.Move.none.raw()) break;
                        slot = if (slot == h1(key)) h2(key) else h1(key);
                        steps += 1;
                        if (steps > table_size) @compileError("cuckoo table insertion cycle");
                    }
                    count += 1;
                }
            }
        }
    }

    if (count != expected_entries) {
        @compileError("unexpected cuckoo reversible move count");
    }
    return result;
}

/// Reports whether the side to move has a reversible piece move that reaches
/// an earlier position inside the search tree (or a third occurrence across the
/// root), following Stockfish's Marcel van Kervinck algorithm.
///
/// Matches Manta's `draw.isSearchRepetition(child, search_ply + 1)` root
/// boundary (`i <= search_ply` for single-prior search cycles; an earlier
/// occurrence at `k = i + 4, ... <= limit` for pre-root repetitions).
/// Note: like Stockfish's `upcoming_repetition`, this checks piece occupancy
/// and sliding-ray clearance without solving pins/checks; callers in alpha-beta
/// search treat it as a fast draw-cycle detector at non-check nodes.
pub fn upcomingRepetition(value: *const position.Position, search_ply: u16) bool {
    const current = value.current;
    const limit: usize = @min(current.rule50, current.plies_from_null);
    if (limit < 3) return false;

    const prev1 = current.previous orelse return false;
    var st_prev = prev1.previous orelse return false;
    var st_i = st_prev.previous orelse return false;

    const original_key = current.key;
    var other = original_key ^ prev1.key ^ zobrist.tables.side;
    const occupied = value.physical.occupied();
    const friendly = value.physical.by_color[value.side_to_move.index()];

    var i: usize = 3;
    while (true) {
        other ^= st_prev.key ^ st_i.key ^ zobrist.tables.side;
        if (other == 0) {
            const move_key = original_key ^ st_i.key;
            var slot = h1(move_key);
            if (tables.keys[slot] != move_key) {
                slot = h2(move_key);
            }
            if (tables.keys[slot] == move_key) {
                const candidate = tables.moves[slot];
                const from = candidate.from();
                const to = candidate.to();
                if ((attacks.between[from.index()][to.index()] & occupied) == 0 and
                    (friendly & (from.bit() | to.bit())) != 0)
                {
                    if (i <= @as(usize, search_ply)) return true;
                    // Ancestor lies before the search root: require an even
                    // earlier occurrence of `st_i.key` within the reversible
                    // window so the upcoming move reaches a threefold draw.
                    var k: usize = i + 4;
                    var cursor_opt: ?*const position.PositionState = st_i;
                    var step: usize = 0;
                    while (step < 4 and cursor_opt != null) : (step += 1) {
                        cursor_opt = cursor_opt.?.previous;
                    }
                    while (k <= limit and cursor_opt != null) : (k += 2) {
                        if (cursor_opt.?.key == st_i.key) return true;
                        const odd = cursor_opt.?.previous orelse break;
                        cursor_opt = odd.previous;
                    }
                }
            }
        }
        if (i + 2 > limit) break;
        st_prev = st_i.previous orelse break;
        st_i = st_prev.previous orelse break;
        i += 2;
    }
    return false;
}

fn bruteForceUpcomingRepetition(value: *position.Position, search_ply: u16) bool {
    var list = position.MoveList.init();
    movegen.generate(.all, value, &list);
    var child: position.PositionState = .{};
    for (list.slice()) |candidate| {
        transition.makeMove(value, candidate, &child);
        const repeated = draw.isSearchRepetition(value, search_ply + 1);
        transition.unmakeMove(value, candidate);
        if (repeated) return true;
    }
    return false;
}

test "cuckoo table holds every reversible non-pawn move uniquely" {
    var populated: usize = 0;
    for (tables.keys, tables.moves) |key, chess_move| {
        if (chess_move.raw() != move.Move.none.raw()) {
            try std.testing.expect(key != 0);
            populated += 1;
        } else {
            try std.testing.expectEqual(@as(types.Key, 0), key);
        }
    }
    try std.testing.expectEqual(expected_entries, populated);
}

test "upcomingRepetition agrees with 1-ply brute force on search cycles and pre-root repeats" {
    // Three moves into a knight cycle: `f6g8` immediately repeats the start
    // position (distance 4 at child ply 4).
    const three_plies = [_][]const u8{ "g1f3", "g8f6", "f3g1" };
    var states: [12]position.PositionState = undefined;
    var moves: [11]move.Move = undefined;

    var game3 = try history.build(fen.start_position, &three_plies, states[0..4], moves[0..3]);
    // Pre-root (search_ply = 0, 1, 2): start position appeared only once, so
    // repeating it once is NOT yet a threefold draw.
    for (0..3) |ply| {
        const sp: u16 = @intCast(ply);
        try std.testing.expectEqual(
            bruteForceUpcomingRepetition(&game3.position, sp),
            upcomingRepetition(&game3.position, sp),
        );
        try std.testing.expect(!upcomingRepetition(&game3.position, sp));
    }
    // Inside search (search_ply = 3): returning to the root is a search cycle.
    try std.testing.expect(bruteForceUpcomingRepetition(&game3.position, 3));
    try std.testing.expect(upcomingRepetition(&game3.position, 3));

    // Seven plies: start position already occurred twice (ply 0 and ply 4), so
    // `f6g8` completes a threefold draw even at search_ply = 0 (at the root).
    const seven_plies = [_][]const u8{ "g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1" };
    var game7 = try history.build(fen.start_position, &seven_plies, states[0..8], moves[0..7]);
    for (0..8) |ply| {
        const sp: u16 = @intCast(ply);
        try std.testing.expectEqual(
            bruteForceUpcomingRepetition(&game7.position, sp),
            upcomingRepetition(&game7.position, sp),
        );
        try std.testing.expect(upcomingRepetition(&game7.position, sp));
    }

    // Irreversible pawn move fences the window: no upcoming repetition.
    const fenced = [_][]const u8{ "g1f3", "g8f6", "e2e4", "f6g8", "f3g1" };
    var game_fenced = try history.build(fen.start_position, &fenced, states[0..6], moves[0..5]);
    try std.testing.expect(!bruteForceUpcomingRepetition(&game_fenced.position, 5));
    try std.testing.expect(!upcomingRepetition(&game_fenced.position, 5));

    // Null move fences the window: no upcoming repetition across a null move.
    var null_state: position.PositionState = .{};
    transition.makeNull(&game3.position, &null_state);
    try std.testing.expect(!upcomingRepetition(&game3.position, 4));
    transition.unmakeNull(&game3.position);
}

test "upcomingRepetition checks ray clearance for sliding moves" {
    // White Ra1 -> a4 -> a1 while Black maneuvers, then a knight blocks a2 so
    // Ra4 -> a1 is blocked and must NOT report an upcoming repetition.
    const blocked_line = [_][]const u8{ "a1a4", "b8c6", "b1a3", "c6b8", "a3c2", "b8c6", "c2a3" };
    var states: [blocked_line.len + 1]position.PositionState = undefined;
    var moves: [blocked_line.len]move.Move = undefined;
    const base_fen = "rn2k3/8/8/8/8/8/8/RN2K3 w - - 0 1";
    var game = try history.build(base_fen, &blocked_line, &states, &moves);
    try std.testing.expectEqual(
        bruteForceUpcomingRepetition(&game.position, @intCast(blocked_line.len)),
        upcomingRepetition(&game.position, @intCast(blocked_line.len)),
    );
}
