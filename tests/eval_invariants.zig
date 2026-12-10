//! Classical HCE domain invariants derived from chess and score-domain contracts.
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;
const hce = manta.eval.hce;
const Disabled = manta.eval.trace.Disabled;
const TraceBuffer = manta.eval.trace.Buffer(hce.TraceValue, 32);

const positions = [_][]const u8{
    chess.fen.start_position,
    "r3k2r/p1ppqpb1/bn2pnp1/2pP4/1p2P3/2N2N2/PPQBBPPP/R3K2R w KQkq - 0 1",
    "8/2p5/3p4/1P1P4/8/4k3/8/4K3 w - - 0 40",
    "4k3/8/8/3P4/8/8/4K3/8 w - - 0 1",
    "4k3/8/8/8/8/2n5/3P4/4K3 b - - 0 1",
};

test "rank flip plus color and side swap preserves relative evaluation" {
    // A color-relative chess feature has equal side-to-move meaning after the
    // complete board symmetry; every white-centric trace component negates.
    for (positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        const original = try chess.fen.parse(fen_text, &root);
        var twin_root: chess.position.PositionState = .{};
        const twin = try colorFlip(&original, &twin_root);

        var original_state: hce.Hce.State = .{};
        var twin_state: hce.Hce.State = .{};
        var original_trace = TraceBuffer.init();
        var twin_trace = TraceBuffer.init();
        const original_score = hce.Hce.evaluate(
            TraceBuffer,
            &.{},
            &original_state,
            &original,
            &original_trace,
        );
        const twin_score = hce.Hce.evaluate(
            TraceBuffer,
            &.{},
            &twin_state,
            &twin,
            &twin_trace,
        );

        try std.testing.expect(chess.state.isConsistent(&twin));
        try std.testing.expectEqual(original_score, twin_score);
        try std.testing.expectEqual(original_trace.slice().len, twin_trace.slice().len);
        const components = original_trace.slice().len - 2;
        for (original_trace.slice()[0..components], twin_trace.slice()[0..components]) |left, right| {
            try std.testing.expectEqualStrings(left.label, right.label);
            try std.testing.expectEqual(-left.value.tapered.middlegame, right.value.tapered.middlegame);
            try std.testing.expectEqual(-left.value.tapered.endgame, right.value.tapered.endgame);
        }
        try std.testing.expectEqual(
            original_trace.slice()[components].value.phase,
            twin_trace.slice()[components].value.phase,
        );
        try std.testing.expectEqual(
            original_trace.slice()[components + 1].value.total,
            twin_trace.slice()[components + 1].value.total,
        );
    }
}

test "castling and en-passant rights alter static evidence only through documented consumers" {
    // En-passant rights have no static-evaluation consumer. Castling rights
    // affect only middlegame king shelter and trapped-rook penalties, so the
    // pawnless and symmetric pairs below must remain identical while an active
    // middlegame kingside shelter right strictly improves White's score.
    const pairs = [_][2][]const u8{
        .{
            "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1",
            "r3k2r/8/8/8/8/8/8/R3K2R w - - 0 1",
        },
        .{
            "rnbqkbnr/ppp1pppp/8/8/3pP3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
            "rnbqkbnr/ppp1pppp/8/8/3pP3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1",
        },
    };
    for (pairs) |pair| {
        var left_root: chess.position.PositionState = .{};
        var right_root: chess.position.PositionState = .{};
        const left = try chess.fen.parse(pair[0], &left_root);
        const right = try chess.fen.parse(pair[1], &right_root);
        try std.testing.expectEqual(left.physical, right.physical);
        try std.testing.expectEqual(evaluate(&left), evaluate(&right));
    }

    const with_fen = "r2qk2r/5ppp/8/8/8/8/5PPP/R2QK2R w K - 0 1";
    const without_fen = "r2qk2r/5ppp/8/8/8/8/5PPP/R2QK2R w - - 0 1";
    var with_root: chess.position.PositionState = .{};
    var without_root: chess.position.PositionState = .{};
    const with_right = try chess.fen.parse(with_fen, &with_root);
    const without_right = try chess.fen.parse(without_fen, &without_root);
    try std.testing.expectEqual(with_right.physical, without_right.physical);
    try std.testing.expect(evaluate(&without_right).raw() < evaluate(&with_right).raw());
}

test "the halfmove clock scales an advantage only as the allowance runs out" {
    const fen_prefix = "r3k2r/8/8/8/8/8/8/R3K3 w kq - ";
    var fresh_root: chess.position.PositionState = .{};
    const fresh = try chess.fen.parse(fen_prefix ++ "0 1", &fresh_root);
    const baseline = evaluate(&fresh).raw();
    try std.testing.expect(baseline != 0);

    var early_root: chess.position.PositionState = .{};
    const early = try chess.fen.parse(fen_prefix ++ "40 30", &early_root);
    try std.testing.expectEqual(baseline, evaluate(&early).raw());

    var mid_root: chess.position.PositionState = .{};
    var late_root: chess.position.PositionState = .{};
    const mid = try chess.fen.parse(fen_prefix ++ "80 60", &mid_root);
    const late = try chess.fen.parse(fen_prefix ++ "99 70", &late_root);
    const mid_value = evaluate(&mid).raw();
    const late_value = evaluate(&late).raw();
    try std.testing.expect(@abs(mid_value) < @abs(baseline));
    try std.testing.expect(@abs(late_value) < @abs(mid_value));
}

test "endgame signals remain ordinary and terminal proof stays search-owned" {
    var bare = try parsed("7k/8/8/8/8/8/8/4K3 w - - 0 1");
    var bishop_knight = try parsed("7k/8/8/8/8/8/3BN3/4K3 w - - 0 1");
    var queen = try parsed("7k/8/8/8/8/8/4Q3/4K3 w - - 0 1");
    bare.value.rebind(&bare.root);
    bishop_knight.value.rebind(&bishop_knight.root);
    queen.value.rebind(&queen.root);
    const bare_score = evaluate(&bare.value);
    const minor_score = evaluate(&bishop_knight.value);
    const queen_score = evaluate(&queen.value);
    try std.testing.expect(chess.draw.isDeadPosition(&bare.value));
    try std.testing.expect(minor_score.raw() > bare_score.raw());
    try std.testing.expect(queen_score.raw() > minor_score.raw());

    const terminals = [_][]const u8{
        "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1",
        "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1",
    };
    for (terminals) |fen_text| {
        var terminal = try parsed(fen_text);
        terminal.value.rebind(&terminal.root);
        var moves = chess.position.MoveList.init();
        chess.movegen.generate(.all, &terminal.value, &moves);
        try std.testing.expectEqual(@as(usize, 0), moves.slice().len);
        const static_score = evaluate(&terminal.value);
        try std.testing.expect(static_score.isOrdinary());
        try std.testing.expect(!static_score.isMate());
        try std.testing.expect(!static_score.isTablebase());
    }
}

test "pawn cache is exact across hits misses and index collisions" {
    // Full-key validation makes low-bit index collisions evict and recompute,
    // never serving another pawn structure's cached values.
    var first = try parsed("8/2p5/3p4/1P1P4/8/4k3/8/4K3 w - - 0 40");
    var second = try parsed("4k3/8/8/3P4/8/8/4K3/8 w - - 0 1");
    first.value.rebind(&first.root);
    second.value.rebind(&second.root);
    first.root.pawn_key = 0x10;
    second.root.pawn_key = 0x20;

    var cached_state: hce.Hce.State = .{};
    var sink: Disabled = .{};
    const first_expected = evaluate(&first.value);
    const second_expected = evaluate(&second.value);
    try std.testing.expectEqual(
        first_expected,
        hce.Hce.evaluate(Disabled, &.{}, &cached_state, &first.value, &sink),
    );
    try std.testing.expectEqual(
        second_expected,
        hce.Hce.evaluate(Disabled, &.{}, &cached_state, &second.value, &sink),
    );
    try std.testing.expectEqual(
        first_expected,
        hce.Hce.evaluate(Disabled, &.{}, &cached_state, &first.value, &sink),
    );
}

test "maximum promotion material cannot collide with decisive score bands" {
    var promoted = try parsed("k7/8/8/8/8/3BB3/1QQQRRNN/1QQQQQQK w - - 0 1");
    promoted.value.rebind(&promoted.root);
    const value = evaluate(&promoted.value);
    try std.testing.expect(value.isOrdinary());
    try std.testing.expect(@abs(value.raw()) < manta.score.tablebase_min_raw);
}

test "king safety responds to shelter and to converging attackers" {
    const sheltered = "rnbq1rk1/ppp2ppp/3b1n2/8/8/3B1N2/PPP2PPP/RNBQ1RK1 w - - 0 8";
    const stripped = "rnbq1rk1/ppp3p1/3b1n2/8/8/3B1N2/PPP2PPP/RNBQ1RK1 w - - 0 8";
    var a_root: chess.position.PositionState = .{};
    var b_root: chess.position.PositionState = .{};
    const intact = try chess.fen.parse(sheltered, &a_root);
    const holed = try chess.fen.parse(stripped, &b_root);
    try std.testing.expect(evaluate(&holed).raw() > evaluate(&intact).raw());

    const quiet_fen = "4k3/8/8/8/8/8/8/3QK3 w - - 0 1";
    const swarm_fen = "4k3/8/8/8/8/4q3/4r3/4K3 w - - 0 1";
    var quiet_root: chess.position.PositionState = .{};
    var swarm_root: chess.position.PositionState = .{};
    const quiet = try chess.fen.parse(quiet_fen, &quiet_root);
    const swarm = try chess.fen.parse(swarm_fen, &swarm_root);
    try std.testing.expect(chess.state.isConsistent(&quiet));
    try std.testing.expect(evaluate(&swarm).raw() < 0);
}

test "an undefended piece under fire scores worse than a defended one" {
    const undefended = "3rk3/8/8/8/8/8/3RK3/8 w - - 0 1";
    const defended = "3rk3/3r4/8/8/8/8/3RK3/8 w - - 0 1";
    var a_root: chess.position.PositionState = .{};
    var b_root: chess.position.PositionState = .{};
    const loose = try chess.fen.parse(undefended, &a_root);
    const held = try chess.fen.parse(defended, &b_root);
    try std.testing.expect(chess.state.isConsistent(&loose));
    try std.testing.expect(chess.state.isConsistent(&held));
    try std.testing.expect(evaluate(&held).raw() < evaluate(&loose).raw());
}

const Parsed = struct {
    root: chess.position.PositionState,
    value: chess.position.Position,
};

fn parsed(fen_text: []const u8) !Parsed {
    // SAFETY: both fields are initialized below; callers immediately rebind
    // the returned position to the relocated root before reading it.
    var result: Parsed = undefined;
    result.root = .{};
    result.value = try chess.fen.parse(fen_text, &result.root);
    return result;
}

fn evaluate(value: *const chess.position.Position) manta.score.Score {
    var state: hce.Hce.State = .{};
    var sink: Disabled = .{};
    return hce.Hce.evaluate(Disabled, &.{}, &state, value, &sink);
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
