//! Independent contracts for the built-in whole-search benchmark.
//!
//! `bench 13` is Manta's deterministic one-thread tree-shape fingerprint across
//! the frozen 40-position corpus. It was re-baselined to `23,533,118` nodes
//! (geomean EBF `2.830`) when `MAN-E22` (`B.1.2`, wide `[0,10]` SPRT H1 at
//! `+184.5` Elo, `+141.5` Elo at `50k` fixed nodes) promoted the rebuilt
//! `sf_11` classical HCE and retired legacy `MAN-E19`.
const std = @import("std");
const builtin = @import("builtin");
const manta = @import("manta");
const bench = manta.engine.bench;
const chess = manta.chess;

test "bench corpus is the frozen ordered set of forty legal positions" {
    // A malformed or illegal FEN changes the search workload before any node
    // fingerprint can reveal why, so every input is parsed independently.
    try std.testing.expectEqual(@as(usize, 40), bench.positions.len);
    for (bench.positions) |fen_text| {
        var state: chess.position.PositionState = .{};
        _ = try chess.fen.parse(fen_text, &state);
    }
}

test "bench aggregate metrics use upper median and fixed decimal scales" {
    var report = bench.Report.init(.{ .depth = 1 });
    for (&report.positions, 1..) |*record, nodes| {
        record.* = .{ .nodes = nodes, .completed_depth = 1 };
        report.runs[0].nodes += nodes;
    }
    report.finishFirstRun();
    try std.testing.expectEqual(@as(u64, 820), report.fingerprint_nodes);
    try std.testing.expectEqual(@as(u64, 21), report.median_nodes);
    try std.testing.expectEqual(@as(u64, 40), report.maximum_nodes);
    try std.testing.expectEqual(@as(u64, 48_780), report.top_share_million);
    try std.testing.expectEqual(@as(u64, 49), bench.topShareTenthsPercent(&report));
    try std.testing.expectEqual(@as(u64, 15_769), report.geomean_ebf_milli);
}

test "bench repeats reset shared search state" {
    // Every mode exercises the complete corpus twice at a cheap depth so the
    // equality check is independent of wall time and optimization mode.
    var hash = try manta.engine.runtime.HashResource.init(
        std.testing.allocator,
        bench.hash_bytes / (1024 * 1024),
    );
    defer hash.deinit(std.testing.allocator);
    var thread = manta.search.types.ThreadState.init();
    var ordering: manta.search.ordering.State = .{};
    var control: manta.search.types.NeverStop = .{};
    var clock = IncrementingClock{};
    const report = bench.run(
        .{ .depth = 1, .repeats = 2 },
        &clock,
        &control,
        &thread,
        &hash.table,
        &ordering,
    );
    try std.testing.expect(!report.cancelled and !report.failed);
    try std.testing.expectEqual(@as(u16, 2), report.completed_runs);
    try std.testing.expect(report.fingerprint_nodes != 0);
    try std.testing.expectEqual(report.fingerprint_nodes, report.runs[1].nodes);
}

test "optimized safety and production modes preserve the accepted bench 13 fingerprint" {
    if (builtin.mode == .debug) return;
    var hash = try manta.engine.runtime.HashResource.init(
        std.testing.allocator,
        bench.hash_bytes / (1024 * 1024),
    );
    defer hash.deinit(std.testing.allocator);
    var thread = manta.search.types.ThreadState.init();
    var ordering: manta.search.ordering.State = .{};
    var control: manta.search.types.NeverStop = .{};
    var clock = IncrementingClock{};
    const report = bench.runWithFeatures(
        .{},
        .{ .depth = bench.fingerprint_depth },
        &clock,
        &control,
        &thread,
        &hash.table,
        &ordering,
    );
    try std.testing.expect(!report.cancelled and !report.failed);
    try std.testing.expectEqual(@as(u64, 23_533_118), report.fingerprint_nodes);
    try std.testing.expectEqual(@as(u64, 2_830), report.geomean_ebf_milli);
}

test "bench cancellation publishes no incomplete position as completed" {
    var hash = try manta.engine.runtime.HashResource.init(std.testing.allocator, 1);
    defer hash.deinit(std.testing.allocator);
    var thread = manta.search.types.ThreadState.init();
    var ordering: manta.search.ordering.State = .{};
    var control = ImmediateStop{};
    var clock = IncrementingClock{};
    const report = bench.run(.{ .depth = 1 }, &clock, &control, &thread, &hash.table, &ordering);
    try std.testing.expect(report.cancelled);
    try std.testing.expectEqual(@as(u16, 0), report.completed_positions);
    try std.testing.expectEqual(@as(u64, 0), report.current_nodes);
}

const IncrementingClock = struct {
    value: u64 = 0,

    pub fn nowNs(self: *@This()) u64 {
        self.value += std.time.ns_per_ms;
        return self.value;
    }
};

const ImmediateStop = struct {
    pub fn shouldStop(_: *@This()) bool {
        return true;
    }
};
