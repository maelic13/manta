//! Deterministic random-position move-set and SEE properties.
const std = @import("std");
const manta = @import("manta");
const support = @import("support/chess.zig");
const seeds = @import("support/seeds.zig");

const chess = manta.chess;
const walk_plies = 16;

const see_values = chess.see.PieceValues{
    .pawn = 100,
    .knight = 320,
    .bishop = 330,
    .rook = 500,
    .queen = 900,
    .king = 20_000,
};

test "deterministic random positions agree with exhaustive legal move validation" {
    var rng = support.Rng.init(seeds.chess_state_properties);
    var checked_positions: usize = 0;

    for (support.roots) |root_fen| {
        var root: chess.position.PositionState = .{};
        var value = try chess.fen.parse(root_fen, &root);
        try std.testing.expect(chess.state.isConsistent(&value));
        const initial_physical = value.physical;
        const initial_root = root;
        const initial_side = value.side_to_move;
        const initial_ply = value.game_ply;
        var states: [walk_plies]chess.position.PositionState = undefined;
        var moves: [walk_plies]chess.move.Move = undefined;
        var played: usize = 0;

        while (played < walk_plies) {
            try expectExactMoveSet(&value);
            try expectSeeProperties(&value);
            try expectQuietCheckSet(&value);
            checked_positions += 1;

            var legal = chess.position.MoveList.init();
            chess.movegen.generate(.all, &value, &legal);
            if (legal.count == 0) break;
            const selected = legal.slice()[rng.below(legal.count)];
            moves[played] = selected;
            chess.transition.makeMove(&value, selected, &states[played]);
            try std.testing.expect(chess.state.isConsistent(&value));
            played += 1;
        }

        while (played != 0) {
            played -= 1;
            chess.transition.unmakeMove(&value, moves[played]);
        }
        try std.testing.expectEqualDeep(initial_physical, value.physical);
        try std.testing.expect(initial_root.eqlSemantic(root));
        try std.testing.expectEqual(initial_side, value.side_to_move);
        try std.testing.expectEqual(initial_ply, value.game_ply);
        try std.testing.expect(value.current == &root);
        try std.testing.expect(chess.state.isConsistent(&value));
    }

    try std.testing.expect(checked_positions >= 100);
}

fn expectExactMoveSet(value: *const chess.position.Position) !void {
    var generated: [std.math.maxInt(u16) + 1]bool = @splat(false);
    var legal = chess.position.MoveList.init();
    chess.movegen.generate(.all, value, &legal);
    for (legal.slice()) |chess_move| {
        try std.testing.expect(chess.movegen.isLegal(value, chess_move));
        try std.testing.expect(!generated[chess_move.raw()]);
        generated[chess_move.raw()] = true;
    }

    var raw: u32 = 0;
    while (raw <= std.math.maxInt(u16)) : (raw += 1) {
        const candidate = chess.move.Move{ .raw_value = @intCast(raw) };
        const independently_legal = chess.movegen.isLegal(value, candidate);
        if (generated[raw] != independently_legal) {
            var buffer: [chess.fen.max_length]u8 = undefined;
            const fen_text = try chess.fen.write(value, &buffer);
            std.debug.print(
                "move-set mismatch at raw {d} in {s}: generated={} independent={}\n",
                .{ raw, fen_text, generated[raw], independently_legal },
            );
            return error.MoveSetMismatch;
        }
    }
}

/// ADR-0071 F's generator, checked both ways against an independent oracle.
///
/// Soundness: every generated move is a legal non-tactical quiet that really
/// gives check, verified by making it and reading the resulting check state
/// rather than by re-deriving the attack sets the generator used.
///
/// Completeness: every legal non-tactical quiet that gives check with the
/// moved piece as the sole checker must be generated. The sole-checker
/// condition is what separates a direct check from a discovered one, which
/// the generator deliberately omits; a discovery leaves a checker that is not
/// on the destination square.
fn expectQuietCheckSet(value: *const chess.position.Position) !void {
    var generated = chess.position.MoveList.init();
    chess.movegen.generate(.quiet_checks, value, &generated);

    var quiets = chess.position.MoveList.init();
    chess.movegen.generate(.non_tactical_quiets, value, &quiets);

    for (generated.slice()) |chess_move| {
        try std.testing.expect(chess.movegen.isLegal(value, chess_move));
        try std.testing.expect(!chess.movegen.isCapture(value, chess_move));
        try std.testing.expect(chess_move.kind() != .promotion);
        try std.testing.expect(chess_move.kind() != .castling);
        try std.testing.expect(containsMove(quiets.slice(), chess_move));

        var child_state: chess.position.PositionState = undefined;
        var child = value.*;
        chess.transition.makeMove(&child, chess_move, &child_state);
        try std.testing.expect(child.current.checkers != 0);
        // Direct check: the mover itself is the checker, and it is alone.
        try std.testing.expectEqual(
            @as(u32, 1),
            @popCount(child.current.checkers),
        );
        try std.testing.expectEqual(
            chess_move.to().bit(),
            child.current.checkers,
        );
    }

    for (quiets.slice()) |chess_move| {
        var child_state: chess.position.PositionState = undefined;
        var child = value.*;
        chess.transition.makeMove(&child, chess_move, &child_state);
        const sole_direct_check = child.current.checkers == chess_move.to().bit();
        if (!sole_direct_check) continue;
        // A king move can never be a direct check, and castling is excluded by
        // construction; both are outside the subset by design.
        const mover = value.physical.pieceOn(chess_move.from()).pieceType();
        if (mover == .king or chess_move.kind() == .castling) continue;
        try std.testing.expect(containsMove(generated.slice(), chess_move));
    }
}

fn containsMove(haystack: []const chess.move.Move, needle: chess.move.Move) bool {
    for (haystack) |candidate| {
        if (candidate.raw() == needle.raw()) return true;
    }
    return false;
}

fn expectSeeProperties(value: *const chess.position.Position) !void {
    var legal = chess.position.MoveList.init();
    chess.movegen.generate(.all, value, &legal);
    for (legal.slice()) |chess_move| {
        try std.testing.expect(chess.see.atLeast(value, chess_move, -40_000, see_values));
        try std.testing.expect(!chess.see.atLeast(value, chess_move, 40_000, see_values));
        // Castling keeps the conventional zero value: it moves two pieces and
        // the king is never capturable, so there is no exchange to price. Every
        // other legal move, quiet moves included, is priced by the exchange on
        // its destination and must satisfy the properties below.
        if (chess_move.kind() == .castling) continue;

        var seen_false = false;
        var threshold: i32 = -1_200;
        while (threshold <= 1_200) : (threshold += 100) {
            const accepted = chess.see.atLeast(value, chess_move, threshold, see_values);
            if (accepted and seen_false) return error.NonMonotonicSee;
            if (!accepted) seen_false = true;
        }

        const captured_value = if (chess_move.kind() == .en_passant)
            see_values.pawn
        else blk: {
            const captured = value.physical.pieceOn(chess_move.to());
            break :blk if (captured == .none) 0 else see_values.of(captured.pieceType());
        };
        const moving = value.physical.pieceOn(chess_move.from()).pieceType();
        // Worst case: the mover is taken on its destination and nothing is
        // recaptured. For a quiet move `captured_value` is zero, so this is the
        // floor of minus the mover's value that ADR-0071 F's filter relies on.
        //
        // On the promotion ranks one more loss is possible: the recapturing
        // pawn promotes, so the exchange costs the mover plus the upgrade from
        // a pawn to a queen. That is a property of the exact gain-array path
        // this function already used for those ranks, not of quiet pricing --
        // a capture landing on rank one or eight has always been able to reach
        // it; quiet moves simply arrive there far more often.
        const promotable_rank =
            chess_move.to().rank() == .one or chess_move.to().rank() == .eight;
        const promotion_headroom: i32 =
            if (promotable_rank) see_values.queen - see_values.pawn else 0;
        const guaranteed_floor =
            captured_value - see_values.of(moving) - promotion_headroom;
        try std.testing.expect(chess.see.atLeast(
            value,
            chess_move,
            guaranteed_floor,
            see_values,
        ));
    }
}

test "static exchange prices a quiet move that hangs its mover" {
    // The case that motivated ADR-0071 F's review decision. Black king g8,
    // black pawn h3 attacking g2, black pawn d5 blocking the long diagonal,
    // white queen a2. Qa2-g2 is a legal quiet check onto a square the pawn
    // attacks with no white defender, so the exchange on g2 costs a queen and
    // wins nothing. The oracle is the position, not the implementation: a
    // filter that admits this move admits every spite check.
    var root: chess.position.PositionState = .{};
    var value = try chess.fen.parse("6k1/8/8/3p4/8/7p/Q7/4K3 w - - 0 1", &root);
    const quiet_check = chess.move.Move.normal(.a2, .g2);
    try std.testing.expect(chess.movegen.isLegal(&value, quiet_check));
    try std.testing.expect(!chess.movegen.isCapture(&value, quiet_check));

    try std.testing.expect(!chess.see.atLeast(&value, quiet_check, 0, see_values));
    try std.testing.expect(chess.see.atLeast(&value, quiet_check, -see_values.queen, see_values));
    try std.testing.expect(chess.see.atLeast(&value, quiet_check, -900, see_values));

    // A quiet move to a square the opponent does not attack loses nothing, so
    // the same function must accept it at zero. Qa2-b2 is unattacked.
    const safe_quiet = chess.move.Move.normal(.a2, .b2);
    try std.testing.expect(chess.movegen.isLegal(&value, safe_quiet));
    try std.testing.expect(chess.see.atLeast(&value, safe_quiet, 0, see_values));
}

test "static exchange matches all 192 fixtures in see_v1.tsv" {
    const fixture_text = @embedFile("data/see_v1.tsv");
    const contract_values = chess.see.PieceValues{
        .pawn = 100,
        .knight = 300,
        .bishop = 300,
        .rook = 500,
        .queen = 900,
        .king = 20_000,
    };
    const zero_king_values = chess.see.PieceValues{
        .pawn = 100,
        .knight = 300,
        .bishop = 300,
        .rook = 500,
        .queen = 900,
        .king = 0,
    };

    var lines = std.mem.splitScalar(u8, fixture_text, '\n');
    var checked: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r \t");
        if (line.len == 0 or line[0] == '#') continue;

        var fields = std.mem.splitScalar(u8, line, '|');
        _ = fields.next() orelse return error.MalformedSeeFixture;
        _ = fields.next() orelse return error.MalformedSeeFixture;
        const fen_text = fields.next() orelse return error.MalformedSeeFixture;
        const uci_text = fields.next() orelse return error.MalformedSeeFixture;
        const tree_text = fields.next() orelse return error.MalformedSeeFixture;
        const lva_text = fields.next() orelse return error.MalformedSeeFixture;
        _ = fields.next() orelse return error.MalformedSeeFixture;
        _ = fields.next() orelse return error.MalformedSeeFixture;

        const expected_tree = try std.fmt.parseInt(i32, tree_text, 10);
        const expected_lva = try std.fmt.parseInt(i32, lva_text, 10);
        try std.testing.expectEqual(expected_tree, expected_lva);

        var root: chess.position.PositionState = .{};
        const value = try chess.fen.parse(fen_text, &root);
        const chess_move = try chess.notation.parseLegal(&value, uci_text);

        inline for (.{ contract_values, zero_king_values }) |vals| {
            try std.testing.expectEqual(expected_lva, chess.see.of(&value, chess_move, vals));
            try std.testing.expect(chess.see.atLeast(&value, chess_move, expected_lva - 1, vals));
            try std.testing.expect(chess.see.atLeast(&value, chess_move, expected_lva, vals));
            try std.testing.expect(!chess.see.atLeast(&value, chess_move, expected_lva + 1, vals));
        }
        checked += 1;
    }
    try std.testing.expectEqual(@as(usize, 192), checked);
}

test "givesCheck matches makeMove checkers across direct, discovered, promo, EP, and castling" {
    const fens = [_][]const u8{
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        // Promotion through origin: e7-e8=R/Q checks Ke5 along the vacated e7 square.
        "8/4P3/8/4k3/8/8/8/4K3 w - - 0 1",
        // En passant horizontal discovered check and diagonal discovered check.
        "8/8/8/k2pP2R/8/8/8/4K3 w - d6 0 1",
        "7k/8/8/3pP3/8/2B5/8/4K3 w - d6 0 1",
        // Kingside and queenside castling checks.
        "5k2/8/8/8/8/8/8/R3K2R w KQ - 0 1",
        "3k4/8/8/8/8/8/8/R3K2R w KQ - 0 1",
        "r3k2r/8/8/8/8/8/8/3K4 b kq - 0 1",
        "r3k2r/8/8/8/8/8/8/5K2 b kq - 0 1",
        // Discovered checks + pins + double check.
        "4rk2/8/5N2/8/8/8/4R3/4KR2 w - - 0 1",
        "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    };

    for (fens) |fen_text| {
        var root: chess.position.PositionState = .{};
        var value = try chess.fen.parse(fen_text, &root);
        var legal = chess.position.MoveList.init();
        chess.movegen.generate(.all, &value, &legal);
        for (legal.slice()) |m| {
            // Test with cold check_info cache on first move and warm thereafter.
            const predicted = chess.movegen.givesCheck(&value, m);
            var child: chess.position.PositionState = .{};
            chess.transition.makeMove(&value, m, &child);
            const actual = value.current.checkers != 0;
            chess.transition.unmakeMove(&value, m);
            try std.testing.expectEqual(actual, predicted);
        }
    }
}

test "ray-guarded isLegal agrees between cold and warm pinned caches and movegen" {
    const fens = [_][]const u8{
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        // Double check (only king moves legal).
        "4r1k1/8/8/1b6/8/8/4R3/4K3 w - - 0 1",
        // Single check with pinned piece.
        "4r1k1/8/8/8/1b6/8/3R4/4K3 w - - 0 1",
        // En passant horizontal pin edge case.
        "8/8/8/K2pP2r/8/8/8/7k w - d6 0 1",
        // Pinned rook on e2 can move along e-file, cannot leave e-file.
        "4rk2/8/5N2/8/8/8/4R3/4KR2 w - - 0 1",
    };

    for (fens, 0..) |fen_text, idx| {
        var root: chess.position.PositionState = .{};
        var value = try chess.fen.parse(fen_text, &root);
        var legal = chess.position.MoveList.init();
        chess.movegen.generate(.all, &value, &legal);

        // Also gather candidate moves from another position to exercise bogus TT rejections.
        var other_root: chess.position.PositionState = .{};
        var other = try chess.fen.parse(fens[(idx + 1) % fens.len], &other_root);
        var other_legal = chess.position.MoveList.init();
        chess.movegen.generate(.all, &other, &other_legal);

        for (legal.slice()) |m| {
            root.cache_flags = 0;
            try std.testing.expect(chess.movegen.isLegal(&value, m));
            _ = chess.queries.pinnedPieces(&value);
            try std.testing.expect(chess.movegen.isLegal(&value, m));
        }
        for (other_legal.slice()) |m| {
            const expected = containsMove(legal.slice(), m);
            root.cache_flags = 0;
            try std.testing.expectEqual(expected, chess.movegen.isLegal(&value, m));
            _ = chess.queries.pinnedPieces(&value);
            try std.testing.expectEqual(expected, chess.movegen.isLegal(&value, m));
        }
    }
}
