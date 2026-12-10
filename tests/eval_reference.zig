//! Production evaluator corpus and score-foundation contracts.
const std = @import("std");
const manta = @import("manta");

const hce = manta.eval.hce;
const chess = manta.chess;
const TraceBuffer = manta.eval.trace.Buffer(hce.TraceValue, 32);

const Case = struct {
    fen: []const u8,
    expected_total: i32,
};

const corpus = [_]Case{
    .{ .fen = chess.fen.start_position, .expected_total = 14 },
    .{ .fen = "r3k2r/p1ppqpb1/bn2pnp1/2pP4/1p2P3/2N2N2/PPQBBPPP/R3K2R w KQkq - 0 1", .expected_total = -77 },
    .{ .fen = "8/2p5/3p4/1P1P4/8/4k3/8/4K3 w - - 0 40", .expected_total = -33 },
    .{ .fen = "4k3/8/8/3P4/8/8/4K3/8 w - - 0 1", .expected_total = 0 },
    .{ .fen = "4k3/8/8/8/8/2n5/3P4/4K3 b - - 0 1", .expected_total = 0 },
};

test "production HCE matches the frozen corpus and traced equals plain" {
    for (corpus) |expected| {
        var root_state: chess.position.PositionState = .{};
        const value = try chess.fen.parse(expected.fen, &root_state);
        var state: hce.Hce.State = .{};
        var traced = TraceBuffer.init();
        const traced_score = hce.Hce.evaluate(TraceBuffer, &.{}, &state, &value, &traced);
        var disabled: manta.eval.trace.Disabled = .{};
        const plain_score = hce.Hce.evaluate(
            manta.eval.trace.Disabled,
            &.{},
            &state,
            &value,
            &disabled,
        );

        try std.testing.expectEqual(expected.expected_total, traced_score.raw());
        try std.testing.expectEqual(traced_score, plain_score);
        try std.testing.expect(!traced.truncated);
        try std.testing.expect(traced.slice().len >= 2);
        try std.testing.expectEqual(
            expected.expected_total,
            traced.slice()[traced.slice().len - 1].value.total,
        );
    }
}

test "static evaluation scales by the fifty-move clock without claiming a draw" {
    // SCORE-001 forbids the evaluator from manufacturing terminal, repetition
    // or rule-draw evidence; halfmove scaling reduces a genuine advantage while
    // keeping the result inside the ordinary score band.
    var fresh_state: chess.position.PositionState = .{};
    var old_state: chess.position.PositionState = .{};
    const fresh = try chess.fen.parse("4k3/8/3K4/3P4/8/8/8/8 w - - 0 1", &fresh_state);
    const old = try chess.fen.parse("4k3/8/3K4/3P4/8/8/8/8 w - - 99 80", &old_state);
    var evaluator_state: hce.Hce.State = .{};
    var sink: manta.eval.trace.Disabled = .{};
    const fresh_score = hce.Hce.evaluate(manta.eval.trace.Disabled, &.{}, &evaluator_state, &fresh, &sink);
    const old_score = hce.Hce.evaluate(manta.eval.trace.Disabled, &.{}, &evaluator_state, &old, &sink);
    try std.testing.expect(fresh_score.raw() > 0);
    try std.testing.expect(old_score.raw() >= 0);
    try std.testing.expect(old_score.raw() < fresh_score.raw());
    try std.testing.expect(old_score.isOrdinary() and fresh_score.isOrdinary());
}

test "an advantage its holder cannot force mate with is scored as drawn" {
    const drawn = [_][]const u8{
        "4k3/8/8/8/8/8/8/KNN5 w - - 0 1",
        "4k3/8/8/8/8/8/8/KN6 w - - 0 1",
        "4k3/8/8/8/8/8/8/KB6 w - - 0 1",
        "4k3/8/8/8/8/2n5/3P4/4K3 b - - 0 1",
    };
    var evaluator_state: hce.Hce.State = .{};
    var sink: manta.eval.trace.Disabled = .{};
    for (drawn) |fen_text| {
        var root: chess.position.PositionState = .{};
        const value = try chess.fen.parse(fen_text, &root);
        const result = hce.Hce.evaluate(manta.eval.trace.Disabled, &.{}, &evaluator_state, &value, &sink);
        try std.testing.expectEqual(@as(i32, 0), result.raw());
    }

    const winnable = [_][]const u8{
        "4k3/8/8/8/8/8/8/KBN5 w - - 0 1",
        "4k3/8/8/8/8/8/8/KQ6 w - - 0 1",
        "4k3/8/8/8/8/8/8/KR6 w - - 0 1",
    };
    for (winnable) |fen_text| {
        var root: chess.position.PositionState = .{};
        const value = try chess.fen.parse(fen_text, &root);
        const result = hce.Hce.evaluate(manta.eval.trace.Disabled, &.{}, &evaluator_state, &value, &sink);
        try std.testing.expect(result.raw() > 0);
    }
}
