//! Independent Step-4.1 TT, ordering, and observability properties.
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;
const search = manta.search;
const EvalBinding = manta.eval.contract.Binding(manta.eval.hce.Hce, manta.eval.trace.Disabled);

const Harness = struct {
    evaluator: manta.eval.hce.Hce = .{},
    evaluator_state: manta.eval.hce.Hce.State = .{},
    sink: manta.eval.trace.Disabled = .{},
    thread: search.types.ThreadState = search.types.ThreadState.init(),

    fn binding(self: *Harness) EvalBinding {
        return .{ .evaluator = &self.evaluator, .state = &self.evaluator_state, .sink = &self.sink };
    }
};

test "warm transposition evidence preserves the exact root result" {
    // Exact TT evidence may reduce work but cannot change the position's score
    // or publish a move that is illegal at the current root.
    var storage: [64]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var heuristics: search.ordering.State = .{};
    var first_counters: search.diagnostics.Counters = .{};
    var second_counters: search.diagnostics.Counters = .{};
    var first_root: chess.position.PositionState = .{};
    var second_root: chess.position.PositionState = .{};
    var first = try chess.fen.parse(chess.fen.start_position, &first_root);
    var second = try chess.fen.parse(chess.fen.start_position, &second_root);
    var first_harness: Harness = .{};
    var second_harness: Harness = .{};
    var first_control: search.types.NeverStop = .{};
    var second_control: search.types.NeverStop = .{};

    const cold = search.baseline.runWith(
        &first,
        first_harness.binding(),
        .{ .depth = 3 },
        &first_control,
        &first_harness.thread,
        &table,
        &heuristics,
        &first_counters,
    );
    const warm = search.baseline.runWith(
        &second,
        second_harness.binding(),
        .{ .depth = 3 },
        &second_control,
        &second_harness.thread,
        &table,
        &heuristics,
        &second_counters,
    );

    try std.testing.expectEqual(cold.evidence.value, warm.evidence.value);
    try std.testing.expect(chess.movegen.isLegal(&second, warm.best_move.?));
    try expectLegalPv(chess.fen.start_position, cold.completed.?.pv.slice());
    try expectLegalPv(chess.fen.start_position, warm.completed.?.pv.slice());
    try std.testing.expect(warm.nodes < cold.nodes);
    // The warm run is cheaper because interior nodes cut, not because the root
    // replayed a stored verdict: the root derives its own, since a record
    // carries neither repetition history nor halfmove clock.
    try std.testing.expectEqual(search.types.Provenance.full_search, warm.evidence.provenance);
    try std.testing.expect(second_counters.tt_usable_by_producer[@backingInt(search.types.Provenance.full_search)] != 0);
    try std.testing.expect(second_counters.tt_lookups_by_outcome[
        @backingInt(search.diagnostics.TableLookup.cutoff_refused)
    ] != 0);
}

test "TT cutoffs cannot splice a stale sibling continuation into the PV" {
    // This root produced a fastchess `Illegal PV move` warning at depth five:
    // every move before the bad suffix was legal, so checking only bestmove or
    // the first PV move could not detect the violated sequential invariant.
    const fen_text = "r2qkbnr/pbpp1p1p/1pn1p1p1/8/2P1PP2/2NB1N2/PP4PP/R1BQ1RK1 b kq - 3 8";
    var storage: [4096]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    var cold_root: chess.position.PositionState = .{};
    var warm_root: chess.position.PositionState = .{};
    var cold_position = try chess.fen.parse(fen_text, &cold_root);
    var warm_position = try chess.fen.parse(fen_text, &warm_root);
    var cold_harness: Harness = .{};
    var warm_harness: Harness = .{};
    var cold_control: search.types.NeverStop = .{};
    var warm_control: search.types.NeverStop = .{};

    const cold = search.baseline.runWithFeatures(
        .{ .null_move = false },
        &cold_position,
        cold_harness.binding(),
        .{ .depth = 5 },
        &cold_control,
        &cold_harness.thread,
        &table,
        &heuristics,
        &observer,
    );
    const warm = search.baseline.runWithFeatures(
        .{ .null_move = false },
        &warm_position,
        warm_harness.binding(),
        .{ .depth = 5 },
        &warm_control,
        &warm_harness.thread,
        &table,
        &heuristics,
        &observer,
    );

    try expectLegalPv(fen_text, cold.completed.?.pv.slice());
    try expectLegalPv(fen_text, warm.completed.?.pv.slice());
}

test "restricted root search cannot consume or publish an unrestricted TT move" {
    // UCI searchmoves changes the root domain: root TT evidence from the full
    // legal set is neither a valid cutoff nor a permitted fallback.
    var storage: [64]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    var first_root: chess.position.PositionState = .{};
    var second_root: chess.position.PositionState = .{};
    var first = try chess.fen.parse(chess.fen.start_position, &first_root);
    var second = try chess.fen.parse(chess.fen.start_position, &second_root);
    var first_harness: Harness = .{};
    var second_harness: Harness = .{};
    var first_control: search.types.NeverStop = .{};
    var second_control: search.types.NeverStop = .{};
    _ = search.baseline.runWith(
        &first,
        first_harness.binding(),
        .{ .depth = 3 },
        &first_control,
        &first_harness.thread,
        &table,
        &heuristics,
        &observer,
    );
    const only = try chess.notation.parseLegal(&second, "d2d4");
    const restricted = search.baseline.runRestricted(
        &second,
        second_harness.binding(),
        .{ .depth = 2 },
        &second_control,
        &second_harness.thread,
        &table,
        &heuristics,
        &observer,
        &.{only},
    );
    try std.testing.expectEqual(only, restricted.best_move.?);
    try std.testing.expectEqual(only, restricted.completed.?.pv.slice()[0]);
}

test "an illegal TT move invalidates the hit before it influences search" {
    // TT data is untrusted ordering evidence until current-position legality is
    // established, even when its key and checksum match.
    var baseline_root: chess.position.PositionState = .{};
    var probed_root: chess.position.PositionState = .{};
    var baseline_position = try chess.fen.parse(chess.fen.start_position, &baseline_root);
    var probed_position = try chess.fen.parse(chess.fen.start_position, &probed_root);
    var baseline_harness: Harness = .{};
    var probed_harness: Harness = .{};
    var baseline_control: search.types.NeverStop = .{};
    var probed_control: search.types.NeverStop = .{};
    const baseline = search.baseline.run(
        &baseline_position,
        baseline_harness.binding(),
        .{ .depth = 2 },
        &baseline_control,
        &baseline_harness.thread,
    );

    var storage: [1]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    _ = table.store(
        probed_position.current.key,
        chess.move.Move.normal(.a1, .a2),
        manta.score.Score.fromOrdinary(12_345).?,
        null,
        12,
        .exact,
        .full_search,
        0,
    );
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    const probed = search.baseline.runWith(
        &probed_position,
        probed_harness.binding(),
        .{ .depth = 2 },
        &probed_control,
        &probed_harness.thread,
        &table,
        &heuristics,
        &observer,
    );
    try std.testing.expectEqual(baseline.evidence.value, probed.evidence.value);
    try std.testing.expect(chess.movegen.isLegal(&probed_position, probed.best_move.?));
}

test "diagnostics enabled and disabled preserve the complete search fingerprint" {
    // Observability is a compile-time consumer of events and has no authority
    // over ordering, bounds, cutoffs, or publication.
    var disabled_storage: [64]search.tt.Cluster = undefined;
    var enabled_storage: [64]search.tt.Cluster = undefined;
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_ordering: search.ordering.State = .{};
    var enabled_ordering: search.ordering.State = .{};
    var disabled_observer: search.diagnostics.Disabled = .{};
    var enabled_observer: search.diagnostics.Counters = .{};
    var disabled_root: chess.position.PositionState = .{};
    var enabled_root: chess.position.PositionState = .{};
    var disabled_position = try chess.fen.parse(chess.fen.start_position, &disabled_root);
    var enabled_position = try chess.fen.parse(chess.fen.start_position, &enabled_root);
    var disabled_harness: Harness = .{};
    var enabled_harness: Harness = .{};
    var disabled_control: search.types.NeverStop = .{};
    var enabled_control: search.types.NeverStop = .{};

    const disabled = search.baseline.runWith(
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 3 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_observer,
    );
    const enabled = search.baseline.runWith(
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 3 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_observer,
    );

    try std.testing.expectEqual(disabled.best_move, enabled.best_move);
    try std.testing.expectEqual(disabled.evidence, enabled.evidence);
    try std.testing.expectEqual(disabled.nodes, enabled.nodes);
    try std.testing.expectEqualSlices(
        chess.move.Move,
        disabled.completed.?.pv.slice(),
        enabled.completed.?.pv.slice(),
    );
    try std.testing.expectEqual(enabled.nodes, enabled_observer.main_nodes + enabled_observer.quiescence_nodes);
    try std.testing.expectEqual(@as(u16, 3), enabled_observer.completed_iterations);
    try std.testing.expectEqual(@as(u64, enabled_observer.completed_iterations), enabled_observer.root_searches);
    try std.testing.expectEqual(@as(u64, 0), enabled_observer.aspiration_searches);
    try std.testing.expect(enabled_observer.generated_moves >= enabled_observer.searched_main_moves);
    try std.testing.expect(enabled_observer.tt_stores_by_producer[@backingInt(search.types.Provenance.full_search)] != 0);
    try std.testing.expect(enabled_observer.max_nodes_between_stop_checks <= 1);
}

test "aspiration is ablatable and publishes only exact completed root evidence" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // SCORE-029/QUAL-014: a narrow root window changes selective search work
    // and may change its score/PV. Each arm must still publish an exact result,
    // a legal PV and a restored root, and retries must not train confidence.
    const cases = [_][]const u8{
        chess.fen.start_position,
        "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w KQ g6 0 20",
    };
    var aspiration_searches: u64 = 0;
    for (cases) |fen_text| {
        var enabled_state: chess.position.PositionState = .{};
        var disabled_state: chess.position.PositionState = .{};
        var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
        var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
        var enabled_harness: Harness = .{};
        var disabled_harness: Harness = .{};
        var enabled_storage: [256]search.tt.Cluster = undefined;
        var disabled_storage: [256]search.tt.Cluster = undefined;
        var enabled_table = search.tt.Table.init(&enabled_storage);
        var disabled_table = search.tt.Table.init(&disabled_storage);
        var enabled_ordering: search.ordering.State = .{};
        var disabled_ordering: search.ordering.State = .{};
        var enabled_counters: search.diagnostics.Counters = .{};
        var disabled_counters: search.diagnostics.Counters = .{};
        var enabled_control: search.types.NeverStop = .{};
        var disabled_control: search.types.NeverStop = .{};

        const enabled = search.baseline.runWithFeatures(
            .{ .selective_core = false, .aspiration = true },
            &enabled_position,
            enabled_harness.binding(),
            .{ .depth = 4 },
            &enabled_control,
            &enabled_harness.thread,
            &enabled_table,
            &enabled_ordering,
            &enabled_counters,
        );
        const disabled = search.baseline.runWithFeatures(
            .{ .selective_core = false, .aspiration = false },
            &disabled_position,
            disabled_harness.binding(),
            .{ .depth = 4 },
            &disabled_control,
            &disabled_harness.thread,
            &disabled_table,
            &disabled_ordering,
            &disabled_counters,
        );

        try std.testing.expectEqual(search.types.Bound.exact, enabled.completed.?.evidence.bound);
        try std.testing.expectEqual(search.types.Bound.exact, disabled.completed.?.evidence.bound);
        try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
        try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&enabled_position));
        try std.testing.expect(chess.state.isConsistent(&disabled_position));
        aspiration_searches += enabled_counters.aspiration_searches;
        try std.testing.expectEqual(@as(u64, 0), disabled_counters.aspiration_searches);
        try std.testing.expectEqual(
            enabled_counters.root_searches,
            enabled_counters.completed_iterations +
                enabled_counters.aspiration_fail_lows + enabled_counters.aspiration_fail_highs,
        );
        for (enabled_harness.thread.root_confidence.moves[0..enabled_harness.thread.root_confidence.count]) |history|
            try std.testing.expectEqual(enabled_harness.thread.root_confidence.completed_iterations, history.observations);
    }
    try std.testing.expect(aspiration_searches != 0);
}

test "decisive root evidence is never narrowed by aspiration" {
    // SCORE-004: mate-distance evidence is already decisive and must not be
    // placed inside an ordinary evaluation uncertainty window.
    var root_state: chess.position.PositionState = .{};
    var position = try chess.fen.parse("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", &root_state);
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    const result = search.baseline.runWithFeatures(
        .{ .aspiration = true },
        &position,
        harness.binding(),
        .{ .depth = 3 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
    );
    try std.testing.expect(result.evidence.value.isMate());
    try std.testing.expectEqual(@as(u64, 0), counters.aspiration_searches);
}

test "verified null move prunes non-pawn positions and excludes pawn-only zugzwang" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // Null-move evidence is a lower bound only after a legal-position search
    // verifies the fail-high. Pawn-only endings are excluded because passing
    // can be worse than moving there, violating the null-move observation.
    // A hanging queen gives a compact, stable verified fail-high without
    // making the test's activation depend on a particular fitted middlegame
    // score. The defender still has major-piece material, so this is not a
    // null-move-sensitive pawn ending.
    const rich_fen = "4k3/8/8/8/8/8/3q4/3RK3 w - - 0 1";
    var rich_state: chess.position.PositionState = .{};
    var rich_position = try chess.fen.parse(rich_fen, &rich_state);
    var rich_harness: Harness = .{};
    var rich_storage: [1024]search.tt.Cluster = undefined;
    var rich_table = search.tt.Table.init(&rich_storage);
    var rich_ordering: search.ordering.State = .{};
    var rich_counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    const rich = search.baseline.runWithFeatures(
        .{ .selective_core = false, .null_move = true, .dynamic_lmr = false, .shallow_selectivity = false, .main_selectivity_sync = true },
        &rich_position,
        rich_harness.binding(),
        .{ .depth = 4 },
        &control,
        &rich_harness.thread,
        &rich_table,
        &rich_ordering,
        &rich_counters,
    );
    try std.testing.expectEqual(search.types.Bound.exact, rich.completed.?.evidence.bound);
    try expectLegalPv(rich_fen, rich.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&rich_position));
    try std.testing.expect(rich_counters.null_move_attempts != 0);
    try std.testing.expectEqual(rich_counters.null_move_attempts, rich_counters.null_move_dynamic_reductions);
    try std.testing.expect(rich_counters.null_move_max_reduction >= 2);
    try std.testing.expectEqual(rich_counters.null_move_fail_highs, rich_counters.null_move_verifications);
    try std.testing.expect(rich_counters.null_move_cutoffs != 0);
    try std.testing.expect(rich_counters.null_move_cutoffs <= rich_counters.null_move_verifications);
    try std.testing.expect(
        rich_counters.tt_stores_by_producer[@backingInt(search.types.Provenance.null_move)] != 0,
    );

    const pawn_fen = "8/pp2k3/8/2p5/2P5/1P2K3/P7/8 w - - 0 1";
    var pawn_state: chess.position.PositionState = .{};
    var pawn_position = try chess.fen.parse(pawn_fen, &pawn_state);
    var pawn_harness: Harness = .{};
    var pawn_counters: search.diagnostics.Counters = .{};
    const pawn = search.baseline.runWithFeatures(
        .{ .selective_core = false, .null_move = true, .dynamic_lmr = false, .shallow_selectivity = false, .main_selectivity_sync = true },
        &pawn_position,
        pawn_harness.binding(),
        .{ .depth = 6 },
        &control,
        &pawn_harness.thread,
        null,
        null,
        &pawn_counters,
    );
    try std.testing.expectEqual(search.types.Bound.exact, pawn.completed.?.evidence.bound);
    try expectLegalPv(pawn_fen, pawn.completed.?.pv.slice());
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.null_move_attempts);
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.null_move_dynamic_reductions);
}

test "verified null move preserves tactical and mate canaries" {
    // Search selectivity may change work, but these independently reasoned
    // legal outcomes protect forcing capture and mate-distance consumers.
    const cases = [_]struct {
        fen: []const u8,
        depth: u16,
        expect_positive: bool = false,
        mate_plies: ?i32 = null,
    }{
        .{
            .fen = "4k3/8/8/8/8/8/3q4/3RK3 w - - 0 1",
            .depth = 4,
            .expect_positive = true,
        },
        .{
            .fen = "7k/8/5KQ1/8/8/8/8/8 w - - 0 1",
            .depth = 4,
            .mate_plies = 1,
        },
    };
    for (cases) |case| {
        var root_state: chess.position.PositionState = .{};
        var position = try chess.fen.parse(case.fen, &root_state);
        var harness: Harness = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            .{ .null_move = true, .shallow_selectivity = false },
            &position,
            harness.binding(),
            .{ .depth = case.depth },
            &control,
            &harness.thread,
            null,
            null,
            &counters,
        );
        if (case.expect_positive) try std.testing.expect(result.evidence.value.raw() > 0);
        if (case.mate_plies) |plies|
            try std.testing.expectEqual(@as(?i32, plies), result.evidence.value.mateDistance());
        try expectLegalPv(case.fen, result.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&position));
    }
}

test "late quiet reductions are ablatable and preserve root publication contracts" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // A reduced fail-low is speculative only. Any alpha-raising probe must be
    // re-searched before it can affect an exact root result, cutoff, or PV.
    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [1024]search.tt.Cluster = undefined;
    var disabled_storage: [1024]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{ .selective_core = false, .lmr = true, .shallow_selectivity = false },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 5 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{ .selective_core = false, .lmr = false, .shallow_selectivity = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 5 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expectEqual(search.types.Bound.exact, enabled.completed.?.evidence.bound);
    try std.testing.expect(chess.movegen.isLegal(&enabled_position, enabled.best_move.?));
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
    try std.testing.expect(enabled_counters.lmr_probes != 0);
    try std.testing.expectEqual(
        enabled_counters.lmr_probes,
        enabled_counters.lmr_accepted + enabled_counters.lmr_researches,
    );
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.lmr_probes);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.lmr_researches);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.lmr_accepted);
}

test "qsearch SEE rejects only losing nonchecking captures" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // SEE is an eligibility oracle only: check evasions, promotions, and
    // checking captures retain full search authority, while every rejected
    // capture is made and unmade before its checking status is decided.
    const fen_text = chess.fen.start_position;
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .qsearch_see = true,
            .shallow_selectivity = false,
            .search_evidence_observation = search.types.search_evidence_observation_compiled,
        },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 5 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{ .selective_core = false, .qsearch_see = false, .shallow_selectivity = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 5 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expect(enabled_counters.qsearch_see_prunes != 0);
    try std.testing.expect(enabled_counters.qsearch_see_check_exemptions != 0);
    try std.testing.expectEqual(
        enabled_counters.qsearch_see_candidates,
        enabled_counters.qsearch_see_prunes + enabled_counters.qsearch_see_check_exemptions,
    );
    try std.testing.expectEqual(
        enabled_counters.qsearch_see_prunes,
        enabled_counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.see)],
    );
    if (comptime search.types.search_evidence_observation_compiled)
        try std.testing.expect(
            enabled_harness.thread.search_evidence.summary().qsearch_outcomes_with_omissions != 0,
        );
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.qsearch_see_candidates);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.see)]);
    try std.testing.expectEqual(search.types.Bound.exact, enabled.evidence.bound);
    try std.testing.expectEqual(search.types.Bound.exact, disabled.evidence.bound);
    try std.testing.expect(chess.movegen.isLegal(&enabled_position, enabled.best_move.?));
    try std.testing.expect(chess.movegen.isLegal(&disabled_position, disabled.best_move.?));
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
}

test "frontier reverse futility is ablatable and keeps speculative evidence out of TT" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // A high static score at a depth-one zero-window node may omit ordinary
    // move expansion only as speculative lower-bound evidence. The root still
    // publishes an exact legal result, and pawn-only positions never enter the
    // heuristic because zugzwang makes pass-like assumptions unreliable.
    const fen_text = chess.fen.start_position;
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .shallow_selectivity = true,
            .reverse_futility = true,
            .quiet_futility = false,
            .late_move_pruning = false,
            .see_pruning = false,
        },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 5 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .shallow_selectivity = true,
            .reverse_futility = false,
            .quiet_futility = false,
            .late_move_pruning = false,
            .see_pruning = false,
        },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 5 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expect(enabled_counters.reverse_futility_candidates != 0);
    try std.testing.expect(enabled_counters.reverse_futility_cutoffs != 0);
    try std.testing.expectEqual(
        enabled_counters.reverse_futility_cutoffs,
        enabled_counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.reverse_futility)],
    );
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.reverse_futility_candidates);
    try std.testing.expectEqual(
        @as(u64, 0),
        enabled_counters.tt_stores_by_producer[@backingInt(search.types.Provenance.speculative_cutoff)],
    );
    try std.testing.expectEqual(search.types.Bound.exact, enabled.evidence.bound);
    try std.testing.expectEqual(search.types.Bound.exact, disabled.evidence.bound);
    try std.testing.expect(chess.movegen.isLegal(&enabled_position, enabled.best_move.?));
    try std.testing.expect(chess.movegen.isLegal(&disabled_position, disabled.best_move.?));
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));

    var pawn_state: chess.position.PositionState = .{};
    var pawn_position = try chess.fen.parse(
        "8/pp2k3/8/2p5/2P5/1P2K3/P7/8 w - - 0 1",
        &pawn_state,
    );
    var pawn_harness: Harness = .{};
    var pawn_counters: search.diagnostics.Counters = .{};
    var pawn_control: search.types.NeverStop = .{};
    _ = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .shallow_selectivity = true,
            .reverse_futility = true,
            .quiet_futility = false,
            .late_move_pruning = false,
            .see_pruning = false,
        },
        &pawn_position,
        pawn_harness.binding(),
        .{ .depth = 4 },
        &pawn_control,
        &pawn_harness.thread,
        null,
        null,
        &pawn_counters,
    );
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.reverse_futility_candidates);
    try std.testing.expect(chess.state.isConsistent(&pawn_position));
}

test "shallow selectivity family is ablatable and preserves legal root publication" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // Step-5.1.4.3: quiet futility, late-move pruning and main-search SEE
    // pruning share one static/improving evidence model and never manufacture
    // TT, PV or terminal authority; disabling the family restores MAN-S10.
    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{ .selective_core = false, .shallow_selectivity = true, .main_selectivity_sync = true },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 6 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{ .selective_core = false, .shallow_selectivity = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 6 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expect(enabled_counters.quiet_futility_candidates != 0);
    try std.testing.expect(enabled_counters.late_move_pruning_candidates != 0);
    try std.testing.expect(enabled_counters.main_see_pruning_candidates != 0);
    try std.testing.expect(enabled_counters.main_see_pruning_prunes != 0);
    try std.testing.expect(
        enabled_counters.selectivity_history_positive +
            enabled_counters.selectivity_history_negative +
            enabled_counters.selectivity_history_neutral != 0,
    );
    try std.testing.expect(enabled_counters.history_pruning_protections != 0);
    try std.testing.expect(enabled_counters.capture_futility_candidates != 0);
    try std.testing.expect(enabled_counters.reverse_futility_candidates != 0);
    try std.testing.expect(enabled_counters.reverse_futility_cutoffs != 0);
    try std.testing.expect(enabled_counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.futility)] != 0);
    try std.testing.expect(enabled_counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.late_move)] != 0);
    // Razoring is a parked component: the default family never triggers it.
    try std.testing.expectEqual(@as(u64, 0), enabled_counters.razoring_candidates);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.quiet_futility_candidates);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.late_move_pruning_candidates);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.main_see_pruning_candidates);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.selectivity_history_positive);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.selectivity_history_negative);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.selectivity_history_neutral);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.capture_futility_candidates);
    try std.testing.expectEqual(
        @as(u64, 0),
        enabled_counters.tt_stores_by_producer[@backingInt(search.types.Provenance.speculative_cutoff)],
    );
    try std.testing.expectEqual(search.types.Bound.exact, enabled.evidence.bound);
    try std.testing.expectEqual(search.types.Bound.exact, disabled.evidence.bound);
    try std.testing.expect(chess.movegen.isLegal(&enabled_position, enabled.best_move.?));
    try std.testing.expect(chess.movegen.isLegal(&disabled_position, disabled.best_move.?));
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));

    var pawn_state: chess.position.PositionState = .{};
    var pawn_position = try chess.fen.parse(
        "8/pp2k3/8/2p5/2P5/1P2K3/P7/8 w - - 0 1",
        &pawn_state,
    );
    var pawn_harness: Harness = .{};
    var pawn_counters: search.diagnostics.Counters = .{};
    var pawn_control: search.types.NeverStop = .{};
    const pawn_result = search.baseline.runWithFeatures(
        .{ .selective_core = false, .shallow_selectivity = true },
        &pawn_position,
        pawn_harness.binding(),
        .{ .depth = 6 },
        &pawn_control,
        &pawn_harness.thread,
        null,
        null,
        &pawn_counters,
    );
    // Zugzwang-sensitive pawn-only material is the shared guard every
    // consumer in the family respects: none may treat a quiet move as
    // speculatively futile when a single tempo can reverse the position.
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.quiet_futility_candidates);
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.late_move_pruning_candidates);
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.selectivity_history_positive);
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.selectivity_history_negative);
    try std.testing.expectEqual(@as(u64, 0), pawn_counters.capture_futility_candidates);
    try std.testing.expect(chess.movegen.isLegal(&pawn_position, pawn_result.best_move.?));
    try std.testing.expect(chess.state.isConsistent(&pawn_position));
}

test "search context is behavior-neutral and accounts for every completed node" {
    // The Step-5.1.4.1 context is descriptive infrastructure: an independently
    // disabled search must preserve the complete root result, PV and node tree.
    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{
            .search_context = true,
            .depth_authority = false,
            .shallow_selectivity = false,
            .contextual_history = false,
        },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 5 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{
            .search_context = false,
            .depth_authority = false,
            .shallow_selectivity = false,
            .contextual_history = false,
        },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 5 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expectEqual(enabled.best_move.?.raw(), disabled.best_move.?.raw());
    try std.testing.expectEqual(enabled.evidence, disabled.evidence);
    try std.testing.expectEqual(enabled.nodes, disabled.nodes);
    try std.testing.expectEqual(enabled.selective_depth, disabled.selective_depth);
    try std.testing.expectEqual(enabled.completed.?.depth, disabled.completed.?.depth);
    try std.testing.expectEqual(enabled.completed.?.nodes, disabled.completed.?.nodes);
    try std.testing.expectEqualSlices(
        chess.move.Move,
        enabled.completed.?.pv.slice(),
        disabled.completed.?.pv.slice(),
    );
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));

    try std.testing.expectEqual(enabled.nodes, enabled_counters.context_nodes);
    try std.testing.expectEqual(enabled.nodes, enabled_counters.outcomes);
    try std.testing.expectEqual(
        enabled_counters.context_nodes,
        sumCounts(enabled_counters.context_by_route),
    );
    try std.testing.expectEqual(
        enabled_counters.context_nodes,
        sumCounts(enabled_counters.context_by_arrival),
    );
    try std.testing.expectEqual(
        enabled_counters.outcomes,
        sumCounts(enabled_counters.outcomes_by_disposition),
    );
    try std.testing.expectEqual(
        enabled_counters.outcomes,
        sumCounts(enabled_counters.outcomes_by_producer),
    );
    try std.testing.expectEqual(
        enabled_counters.quiescence_nodes,
        enabled_counters.context_by_route[@backingInt(search.types.EntryRoute.quiescence)],
    );
    try std.testing.expectEqual(
        enabled_counters.lmr_probes,
        enabled_counters.context_by_route[@backingInt(search.types.EntryRoute.reduced_probe)],
    );
    try std.testing.expectEqual(@as(u64, 0), enabled_counters.extended_depth_intents);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.context_nodes);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.outcomes);
}

test "check extension is independently ablatable and preserves legal evasion publication" {
    // A checked root must search legal evasions one ply farther when the
    // component is enabled; disabling only this producer must leave the rest
    // of the depth-authority family available without leaking board state.
    const fen_text = "4k3/8/8/8/8/8/4R3/4K3 b - - 0 1";
    var enabled_root: chess.position.PositionState = .{};
    var disabled_root: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_root);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_root);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{ .shallow_selectivity = false },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 2 },
        &enabled_control,
        &enabled_harness.thread,
        null,
        null,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{ .check_extension = false, .shallow_selectivity = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 2 },
        &disabled_control,
        &disabled_harness.thread,
        null,
        null,
        &disabled_counters,
    );

    try std.testing.expect(enabled_counters.extensions_by_cause[@backingInt(search.diagnostics.ExtensionCause.check)] != 0);
    try std.testing.expectEqual(
        @as(u64, 0),
        disabled_counters.extensions_by_cause[@backingInt(search.diagnostics.ExtensionCause.check)],
    );
    try std.testing.expectEqual(@as(u16, 2), enabled.completed.?.depth);
    try std.testing.expectEqual(@as(u16, 2), disabled.completed.?.depth);
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
}

const core_features = search.types.Features{ .selective_core = true };

/// Positions with quiet middlegame structure, a tactical shot, an endgame and
/// a check, so a core-arm search has to exercise every exemption.
const core_positions = [_][]const u8{
    chess.fen.start_position,
    "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10",
    "3r1rk1/1ppb1pb1/p2npqnp/P5p1/3P4/1BN1BN1P/1PP2PP1/3RQR1K w - - 3 10",
    "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1",
    "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    "4k3/8/8/8/8/8/4R3/4K3 b - - 0 1",
};

test "every core reduction probe is either accepted as a fail-low or verified" {
    // ADR-0071 B's authority rule, as an accounting property rather than an
    // assertion about any one node: a reduced probe leaves exactly two exits,
    // and the counters are incremented on those two exits only. If a probe
    // could reach PV, cutoff or feedback authority without a full-horizon
    // re-search, some probe would leave through a third exit and the totals
    // would not reconcile.
    for (core_positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 7 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        try std.testing.expectEqual(
            counters.lmr_probes,
            counters.lmr_researches + counters.lmr_accepted,
        );
        // The package is only useful if it actually probes.
        if (std.mem.eql(u8, fen_text, chess.fen.start_position))
            try std.testing.expect(counters.lmr_probes > 0);
        try expectLegalPv(fen_text, result.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
    }
}

test "the core arm keeps legal results, restored roots and terminal precedence" {
    // Deep reductions may reach quiescence, so the whole package is re-checked
    // against the rules rather than against the accepted tree: every published
    // line is sequentially legal from its own root, the root is restored
    // exactly, and a terminal position is still decided by the rules of chess
    // before any selectivity runs.
    for (core_positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 8 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        try expectLegalPv(fen_text, result.completed.?.pv.slice());
        try std.testing.expect(result.best_move != null);
        try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
        try std.testing.expect(result.evidence.value.isValid());
    }

    // Terminal roots keep their rule-derived verdict under the core.
    const terminal = [_]struct { fen: []const u8, expected: manta.score.Score }{
        .{ .fen = "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1", .expected = manta.score.Score.matedIn(0).? },
        .{ .fen = "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", .expected = .zero },
    };
    for (terminal) |case| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(case.fen, &root);
        var harness: Harness = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 6 },
            &control,
            &harness.thread,
            null,
            null,
            &counters,
        );
        try std.testing.expectEqual(case.expected, result.evidence.value);
        try std.testing.expectEqual(search.types.Termination.terminal, result.termination);
    }
}

test "a zero core reduction searches as the ordinary scout" {
    // ADR-0071 B: a zero reduction is not a probe. A node whose every eligible
    // move is protected hard enough to clamp the surface to zero must produce
    // no probe and no re-search at all, which is what distinguishes "reduce by
    // nothing" from "reduce and verify".
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(chess.fen.start_position, &root);
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    // Depth one cannot satisfy the depth-two floor, so nothing is eligible.
    _ = search.baseline.runWithFeatures(
        core_features,
        &position,
        harness.binding(),
        .{ .depth = 1 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
    );
    try std.testing.expectEqual(@as(u64, 0), counters.lmr_probes);
    try std.testing.expectEqual(@as(u64, 0), counters.lmr_researches);
}

test "the core omission rules are live and leave legal published lines" {
    // The gate's own conjuncts are checked as a unit property in baseline.zig.
    // What a real search adds is that the rules actually fire on ordinary
    // positions and that nothing they omit corrupts the published line or the
    // root. A package whose omission rules never trigger would pass every
    // legality test and deliver nothing.
    var total_omissions: u64 = 0;
    for (core_positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 7 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        total_omissions +=
            counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.late_move)] +
            counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.futility)] +
            counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.history)] +
            counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.see)];
        try expectLegalPv(fen_text, result.completed.?.pv.slice());
        try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
    }
    try std.testing.expect(total_omissions > 0);
}

test "a checking move is never omitted and a bad capture outlives the quiet skip" {
    // The two legality exemptions that only show up after `make`. Independent
    // oracle: replay the search with a position whose late quiets are all
    // checks, and confirm the engine still finds the forced mate that only
    // those checking moves deliver. If a checking move could be omitted by a
    // count or a margin, the mate would disappear.
    // The two mate-in-two cases are WAC.001 and its colour mirror. They were
    // withheld while the core lost them and are restored now that ticket E3's
    // probe floor, quiet-check skip exemption and node-proof margins hold.
    const forced = [_]struct { fen: []const u8, distance: i32 }{
        .{ .fen = "r1bq1r2/pp2n3/4N2k/3pPppP/1b1n2Q1/2N5/PP3PP1/R1B1K2R w KQ g6 0 20", .distance = 1 },
        .{ .fen = "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1", .distance = 3 },
        .{ .fen = "r4rk1/ppb4p/2p3q1/2Pp4/3Pn3/1NNQBn1P/PP3PP1/2RR3K b - - 0 1", .distance = 3 },
    };
    for (forced) |case| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(case.fen, &root);
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 8 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        try std.testing.expectEqual(@as(?i32, case.distance), result.evidence.value.mateDistance());
        try expectLegalPv(case.fen, result.completed.?.pv.slice());
    }
}

test "core omission refuses principal nodes, checks and decisive windows" {
    // The gate is a conjunction, so the cheapest independent check is that a
    // search which can never satisfy it produces no omission at all. A
    // one-ply search has no node that has already searched a move at a
    // non-principal interior node, and a mate-bound root window is decisive.
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", &root);
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    const result = search.baseline.runWithFeatures(
        core_features,
        &position,
        harness.binding(),
        .{ .depth = 1 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
    );
    try std.testing.expectEqual(@as(i32, 1), result.evidence.value.mateDistance().?);
    const omissions =
        counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.late_move)] +
        counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.futility)] +
        counters.prunes_by_cause[@backingInt(search.diagnostics.PruneCause.history)];
    try std.testing.expectEqual(@as(u64, 0), omissions);
}

test "first-ply quiescence checks are searched and the filter drops hanging ones" {
    // ADR-0071 F, as an observable property of the wiring rather than of the
    // generator, which `tests/chess_differential.zig` validates in both
    // directions against a make-and-look oracle. If the component were
    // declared but not consumed, the quiescence move count could not move.
    var with: u64 = 0;
    var without: u64 = 0;
    for (core_positions) |fen_text| {
        inline for (.{ false, true }, 0..) |qs_checks, index| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(fen_text, &root);
            const original_key = position.current.key;
            var harness: Harness = .{};
            var storage: [8192]search.tt.Cluster = undefined;
            var table = search.tt.Table.init(&storage);
            var ordering: search.ordering.State = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                .{ .selective_core = true, .core_qs_checks = qs_checks },
                &position,
                harness.binding(),
                .{ .depth = 2 },
                &control,
                &harness.thread,
                &table,
                &ordering,
                &counters,
            );
            if (index == 0) {
                without += counters.searched_quiescence_moves;
            } else {
                with += counters.searched_quiescence_moves;
            }
            try expectLegalPv(fen_text, result.completed.?.pv.slice());
            try std.testing.expect(chess.state.isConsistent(&position));
            try std.testing.expectEqual(original_key, position.current.key);
        }
    }
    // Depth two keeps the comparison sound: every root child is a first-ply
    // quiescence node, the root move list and its initial order are identical
    // between the arms, so the only source of extra quiescence moves is the
    // component itself. Comparing whole trees at a deeper depth would compare
    // two different trees.
    try std.testing.expect(with > without);
}

test "quiet checks never coexist with the witness quiets they are drawn from" {
    // The generated check set is a subset of the non-tactical quiets, so the
    // MAN-S34 terminal witness already covers ADR-0071 F's clause that a
    // non-empty check set is itself a legal-move witness: if a check exists,
    // a quiet exists. This asserts the subset relation directly, which is what
    // makes the witness rule safe to leave unchanged.
    const fixtures = [_][]const u8{
        chess.fen.start_position,
        "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1",
        "4k2N/2Q1p3/2KN3B/8/8/8/8/4R3 b - - 0 1",
        "7k/8/8/8/8/8/8/K7 w - - 0 1",
        "4k3/8/8/8/8/8/3q4/3RK3 w - - 0 1",
        "6k1/5ppp/8/8/8/8/8/3R3K w - - 0 1",
        "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1",
    };
    for (fixtures) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        var checks = chess.position.MoveList.init();
        chess.movegen.generate(.quiet_checks, &position, &checks);
        var quiets = chess.position.MoveList.init();
        chess.movegen.generate(.non_tactical_quiets, &position, &quiets);
        if (checks.count != 0) try std.testing.expect(quiets.count != 0);
        for (checks.slice()) |chess_move| {
            var found = false;
            for (quiets.slice()) |quiet| {
                if (quiet.raw() == chess_move.raw()) found = true;
            }
            try std.testing.expect(found);
        }
    }
}

test "terminal witness verdicts are unchanged with first-ply checks on" {
    // The MAN-S34 witness fixtures, re-run with the component enabled: a
    // stalemate must stay a stalemate and a checkmate a checkmate. The rules
    // of chess decide these before any quiescence policy runs, and adding
    // moves to a quiescence node must not renumber or invent one.
    const cases = [_]struct { fen: []const u8, expected: manta.score.Score }{
        .{ .fen = "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", .expected = .zero },
        // Checkmate, not stalemate: the d6 knight already attacks e8. The
        // MAN-S34 fixture list calls it a pinned pseudo-capture case, which is
        // about the witness, not the verdict.
        .{ .fen = "4k2N/2Q1p3/2KN3B/8/8/8/8/4R3 b - - 0 1", .expected = manta.score.Score.matedIn(0).? },
        .{ .fen = "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1", .expected = manta.score.Score.matedIn(0).? },
    };
    for (cases) |case| {
        inline for (.{ false, true }) |qs_checks| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(case.fen, &root);
            var harness: Harness = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                .{ .selective_core = true, .core_qs_checks = qs_checks },
                &position,
                harness.binding(),
                .{ .depth = 5 },
                &control,
                &harness.thread,
                null,
                null,
                &counters,
            );
            try std.testing.expectEqual(case.expected, result.evidence.value);
            try std.testing.expectEqual(
                search.types.Termination.terminal,
                result.termination,
            );
        }
    }
}

test "core aspiration retains a completed result across window retries" {
    // ADR-0071 E: only an exact attempt commits, and a bounded attempt must
    // reach neither the retained result nor the published line. The oracle is
    // the deepest completed iteration itself -- whatever retries happened
    // underneath, the search must end on an exact score with a legal line from
    // the root, and the root must be restored exactly.
    for (core_positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 8 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        const completed = result.completed.?;
        try std.testing.expectEqual(search.types.Bound.exact, completed.evidence.bound);
        // The requested depth is reached unless a settled mate ended the
        // search first: no deeper iteration can shorten or refute that.
        if (completed.depth != 8) {
            try std.testing.expect(completed.depth < 8);
            try std.testing.expect(completed.evidence.value.isMate());
        }
        try expectLegalPv(fen_text, completed.pv.slice());
        try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
    }
}

/// Stops the search once a node budget is exhausted, so a stop can land at an
/// arbitrary point including inside an aspiration retry.
const NodeBudget = struct {
    thread: *const search.types.ThreadState,
    limit: u64,

    pub fn shouldStop(self: *@This()) bool {
        return self.thread.nodes >= self.limit;
    }
};

test "cancellation during a core aspiration retry keeps the last completed iteration" {
    // A stop that lands inside a retry must publish the previous completed
    // iteration, never the bounded attempt in flight. The oracle is that the
    // returned result is either a complete iteration shallower than requested
    // or the fallback, and in both cases its move is legal at the restored
    // root.
    for ([_]u64{ 64, 256, 1024, 4096 }) |budget| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(
            "3r1rk1/1ppb1pb1/p2npqnp/P5p1/3P4/1BN1BN1P/1PP2PP1/3RQR1K w - - 3 10",
            &root,
        );
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control = NodeBudget{ .thread = &harness.thread, .limit = budget };
        const result = search.baseline.runWithFeatures(
            core_features,
            &position,
            harness.binding(),
            .{ .depth = 12 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        try std.testing.expect(result.best_move != null);
        try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
        if (result.completed) |completed| {
            try std.testing.expectEqual(search.types.Bound.exact, completed.evidence.bound);
            try expectLegalPv(
                "3r1rk1/1ppb1pb1/p2npqnp/P5p1/3P4/1BN1BN1P/1PP2PP1/3RQR1K w - - 3 10",
                completed.pv.slice(),
            );
        }
    }
}

test "production reverse futility and razoring keep speculative evidence out of TT" {
    // The authority half of the pre-core reverse-futility ablation test, which
    // now pins the umbrella off, restated for the production core so that
    // pinning it does not drop the property. A static cutoff is a claim about
    // this node's evaluation, not a searched result, so under ADR-0070 it may
    // end its node but may never be stored as reusable table authority.
    //
    // The oracle is the store site by producer, as in the null-move test
    // below: whatever branch produced it, nothing labelled
    // `speculative_cutoff` may enter the table. Non-vacuity: reverse futility
    // actually cut somewhere in the corpus.
    const producer_index = @backingInt(search.types.Provenance.speculative_cutoff);
    const rfp_index = @backingInt(search.diagnostics.PruneCause.reverse_futility);
    var cuts: u64 = 0;
    for (core_positions) |fen_text| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var storage: [4096]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            .{},
            &position,
            harness.binding(),
            .{ .depth = 7 },
            &control,
            &harness.thread,
            &table,
            &ordering,
            &counters,
        );
        try std.testing.expectEqual(@as(u64, 0), counters.tt_stores_by_producer[producer_index]);
        cuts += counters.prunes_by_cause[rfp_index];
        try expectLegalPv(fen_text, result.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
    }
    try std.testing.expect(cuts != 0);
}

test "an unverified core null cutoff leaves no table authority behind" {
    // The invariant, from ADR-0070 and ADR-0071 D as amended by the first
    // review: a null-move fail-high that no real-move verification confirmed
    // is speculative. It may end its own node and nothing more. Stored as a
    // lower bound at the node's nominal depth it would be read back later as
    // a full-depth cutoff -- at principal nodes, and at nodes where the null
    // move itself is disallowed -- so only a completed verification carries
    // searched authority.
    //
    // Stated without reference to the depth threshold, which is a seed that
    // 6.5.11 may fit: a table entry produced by `null_move` can only follow a
    // verification, so over any search
    //
    //     tt_stores_by_producer[null_move] <= null_move_verifications
    //
    // must hold. The oracle is the store site, not the branch under test:
    // `ttStore` counts what the table actually received, by producer, wherever
    // the call came from. Non-vacuity is asserted separately, because
    // `null_move_cutoffs` counts accepted verifications plus unverified
    // cutoffs, so any excess over `null_move_verifications` can only have come
    // from the unverified branch.
    const producer_index = @backingInt(search.types.Provenance.null_move);
    var unverified_cutoffs: u64 = 0;
    for (core_positions) |fen_text| {
        for ([_]u16{ 5, 7, 9 }) |depth| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(fen_text, &root);
            const original_key = position.current.key;
            var harness: Harness = .{};
            var storage: [4096]search.tt.Cluster = undefined;
            var table = search.tt.Table.init(&storage);
            var ordering: search.ordering.State = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                core_features,
                &position,
                harness.binding(),
                .{ .depth = depth },
                &control,
                &harness.thread,
                &table,
                &ordering,
                &counters,
            );

            try std.testing.expect(
                counters.tt_stores_by_producer[producer_index] <=
                    counters.null_move_verifications,
            );
            unverified_cutoffs += counters.null_move_cutoffs -|
                counters.null_move_verifications;

            // The cutoff ends its node and changes nothing else, so the
            // published line stays legal and the root is restored exactly.
            try expectLegalPv(fen_text, result.completed.?.pv.slice());
            try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
            try std.testing.expect(chess.state.isConsistent(&position));
            try std.testing.expectEqual(original_key, position.current.key);
        }
    }
    // The mechanism under test actually fired somewhere in the corpus.
    try std.testing.expect(unverified_cutoffs != 0);
}

test "mate windows are behavior-identical wherever no mate score enters the window" {
    // The clip removes only scores outside [matedIn(ply), mateIn(ply + 1)], so
    // on searches that never produce a mate score it must change nothing at
    // all. Equal node counts and an equal published PV are the oracle; a
    // production head that moved either would be clipping reachable scores.
    // Production carries the clip and the ablated arm is the superseded
    // crossing-only tree, so the comparison runs the other way round now.
    const quiet = [_][]const u8{
        chess.fen.start_position,
        "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10",
        "3r1rk1/1ppb1pb1/p2npqnp/P5p1/3P4/1BN1BN1P/1PP2PP1/3RQR1K w - - 3 10",
        "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    };
    for (quiet) |fen_text| {
        var baseline_root: chess.position.PositionState = .{};
        var candidate_root: chess.position.PositionState = .{};
        var baseline_position = try chess.fen.parse(fen_text, &baseline_root);
        var candidate_position = try chess.fen.parse(fen_text, &candidate_root);
        var baseline_harness: Harness = .{};
        var candidate_harness: Harness = .{};
        var baseline_storage: [4096]search.tt.Cluster = undefined;
        var candidate_storage: [4096]search.tt.Cluster = undefined;
        var baseline_table = search.tt.Table.init(&baseline_storage);
        var candidate_table = search.tt.Table.init(&candidate_storage);
        var baseline_ordering: search.ordering.State = .{};
        var candidate_ordering: search.ordering.State = .{};
        var baseline_counters: search.diagnostics.Counters = .{};
        var candidate_counters: search.diagnostics.Counters = .{};
        var baseline_control: search.types.NeverStop = .{};
        var candidate_control: search.types.NeverStop = .{};

        const production = search.baseline.runWithFeatures(
            .{},
            &baseline_position,
            baseline_harness.binding(),
            .{ .depth = 6 },
            &baseline_control,
            &baseline_harness.thread,
            &baseline_table,
            &baseline_ordering,
            &baseline_counters,
        );
        const ablated = search.baseline.runWithFeatures(
            .{ .mate_windows = false },
            &candidate_position,
            candidate_harness.binding(),
            .{ .depth = 6 },
            &candidate_control,
            &candidate_harness.thread,
            &candidate_table,
            &candidate_ordering,
            &candidate_counters,
        );

        try std.testing.expect(production.evidence.value.mateDistance() == null);
        try std.testing.expectEqual(production.nodes, ablated.nodes);
        try std.testing.expectEqual(production.evidence, ablated.evidence);
        try std.testing.expectEqual(production.best_move.?, ablated.best_move.?);
        try std.testing.expectEqualSlices(
            chess.move.Move,
            production.completed.?.pv.slice(),
            ablated.completed.?.pv.slice(),
        );
        try std.testing.expectEqual(
            @as(u64, 0),
            baseline_counters.outcomes_by_producer[@backingInt(search.types.Provenance.mate_distance)],
        );
    }
}

test "mate windows keep the proven mate distance for either side to move" {
    // Mate distance is an independent chess fact, so both arms must agree on it
    // exactly and both must publish a legal PV from a restored root. The cases
    // cover both sides to move and mate at several plies, because the clip is
    // derived from the ply and applies to whichever side stands to be mated.
    // Only the amount of work may differ, and on a proven mate it must fall:
    // once the fastest reachable mate is found, no sibling can beat it and the
    // clipped window says so.
    const cases = [_]struct { fen: []const u8, distance: i32 }{
        .{ .fen = "r1bq1r2/pp2n3/4N2k/3pPppP/1b1n2Q1/2N5/PP3PP1/R1B1K2R w KQ g6 0 20", .distance = 1 },
        .{ .fen = "7k/8/5KQ1/8/8/8/8/8 w - - 0 1", .distance = 1 },
        .{ .fen = "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1", .distance = 3 },
        // Black to move, mating in one and in three plies. The second is the
        // colour mirror of the case above it, so the same forced mate must be
        // found with the clip derived for the other side.
        .{ .fen = "8/8/8/8/8/6k1/q7/6K1 b - - 0 1", .distance = 1 },
        .{ .fen = "r4rk1/ppb4p/2p3q1/2Pp4/3Pn3/1NNQBn1P/PP3PP1/2RR3K b - - 0 1", .distance = 3 },
    };
    for (cases) |case| {
        var smaller = false;
        var nodes_before: u64 = 0;
        var distances: [2]?i32 = .{ null, null };
        inline for (.{ false, true }, 0..) |mate_windows, index| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(case.fen, &root);
            const original_key = position.current.key;
            var harness: Harness = .{};
            var storage: [8192]search.tt.Cluster = undefined;
            var table = search.tt.Table.init(&storage);
            var ordering: search.ordering.State = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                .{ .mate_windows = mate_windows },
                &position,
                harness.binding(),
                .{ .depth = 8 },
                &control,
                &harness.thread,
                &table,
                &ordering,
                &counters,
            );
            distances[index] = result.evidence.value.mateDistance();
            try std.testing.expectEqual(search.types.Bound.exact, result.evidence.bound);
            try expectLegalPv(case.fen, result.completed.?.pv.slice());
            try std.testing.expect(chess.state.isConsistent(&position));
            try std.testing.expectEqual(original_key, position.current.key);
            if (index == 0) {
                nodes_before = result.nodes;
            } else {
                smaller = result.nodes < nodes_before;
            }
        }
        try std.testing.expectEqual(@as(?i32, case.distance), distances[0]);
        try std.testing.expectEqual(distances[0], distances[1]);
        try std.testing.expect(smaller);
    }
}

test "the corpus mate positions complete identically in both arms" {
    // Bench corpus indices 6 and 30 are the two positions the branching profile
    // excludes from its ordinary subset, so they are exactly where a mate-window
    // change would be mistaken for general strength. Index 6 is a proven mate
    // at this depth and index 30 is not, and both must complete with the same
    // best move, score and published line under either arm.
    // Production carries the clip; the compared arm is the superseded tree.
    const corpus = [_][]const u8{
        "r1bq1r2/pp2n3/4N2k/3pPppP/1b1n2Q1/2N5/PP3PP1/R1B1K2R w KQ g6 0 20",
        "1Q4bk/3R2pp/p7/3p3P/1p6/1B6/P2q1PP1/6K1 w - - 2 17",
    };
    for (corpus) |fen_text| {
        var baseline_root: chess.position.PositionState = .{};
        var candidate_root: chess.position.PositionState = .{};
        var baseline_position = try chess.fen.parse(fen_text, &baseline_root);
        var candidate_position = try chess.fen.parse(fen_text, &candidate_root);
        var baseline_harness: Harness = .{};
        var candidate_harness: Harness = .{};
        var baseline_storage: [8192]search.tt.Cluster = undefined;
        var candidate_storage: [8192]search.tt.Cluster = undefined;
        var baseline_table = search.tt.Table.init(&baseline_storage);
        var candidate_table = search.tt.Table.init(&candidate_storage);
        var baseline_ordering: search.ordering.State = .{};
        var candidate_ordering: search.ordering.State = .{};
        var baseline_counters: search.diagnostics.Counters = .{};
        var candidate_counters: search.diagnostics.Counters = .{};
        var baseline_control: search.types.NeverStop = .{};
        var candidate_control: search.types.NeverStop = .{};

        const production = search.baseline.runWithFeatures(
            .{},
            &baseline_position,
            baseline_harness.binding(),
            .{ .depth = 6 },
            &baseline_control,
            &baseline_harness.thread,
            &baseline_table,
            &baseline_ordering,
            &baseline_counters,
        );
        const candidate = search.baseline.runWithFeatures(
            .{ .mate_windows = false },
            &candidate_position,
            candidate_harness.binding(),
            .{ .depth = 6 },
            &candidate_control,
            &candidate_harness.thread,
            &candidate_table,
            &candidate_ordering,
            &candidate_counters,
        );

        try std.testing.expectEqual(production.evidence, candidate.evidence);
        try std.testing.expectEqual(production.best_move.?, candidate.best_move.?);
        try std.testing.expectEqualSlices(
            chess.move.Move,
            production.completed.?.pv.slice(),
            candidate.completed.?.pv.slice(),
        );
        try expectLegalPv(fen_text, candidate.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&candidate_position));
    }
}

test "mate evidence stored under a clipped window survives the table round trip" {
    // Mate scores are stored distance-relative, so a bound proven against a
    // clipped window must still read back as the same chess fact. A warm table
    // replays the position with every mate record already present: the second
    // search consumes what the first stored, and both must report the same
    // legal mate at the same distance as the cold production arm.
    const cases = [_][]const u8{
        "r1bq1r2/pp2n3/4N2k/3pPppP/1b1n2Q1/2N5/PP3PP1/R1B1K2R w KQ g6 0 20",
        "2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1",
    };
    for (cases) |fen_text| {
        var expected_root: chess.position.PositionState = .{};
        var expected_position = try chess.fen.parse(fen_text, &expected_root);
        var expected_harness: Harness = .{};
        var expected_control: search.types.NeverStop = .{};
        var expected_counters: search.diagnostics.Counters = .{};
        const expected = search.baseline.runWithFeatures(
            .{ .mate_windows = false },
            &expected_position,
            expected_harness.binding(),
            .{ .depth = 8 },
            &expected_control,
            &expected_harness.thread,
            null,
            null,
            &expected_counters,
        );

        var storage: [8192]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var ordering: search.ordering.State = .{};
        for (0..2) |pass| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(fen_text, &root);
            var harness: Harness = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                .{},
                &position,
                harness.binding(),
                .{ .depth = 8 },
                &control,
                &harness.thread,
                &table,
                &ordering,
                &counters,
            );
            try std.testing.expect(expected.evidence.value.isMate());
            try std.testing.expectEqual(
                expected.evidence.value.mateDistance(),
                result.evidence.value.mateDistance(),
            );
            try std.testing.expectEqual(search.types.Bound.exact, result.evidence.bound);
            try expectLegalPv(fen_text, result.completed.?.pv.slice());
            try std.testing.expect(chess.state.isConsistent(&position));
            // The warm pass must still publish a move, not merely a cached
            // score with no continuation to play.
            try std.testing.expect(result.best_move != null);
            _ = pass;
        }
    }
}

test "mate windows leave terminal roots exactly as the rules decide" {
    // Checkmate and stalemate are decided by the rules before any window is
    // consulted, and the clip may not invent, delay or renumber them. The
    // mate cases above cover the same precedence one ply down, where the
    // checkmated child is a terminal node inside a clipped window.
    const cases = [_]struct { fen: []const u8, expected: manta.score.Score }{
        .{ .fen = "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1", .expected = manta.score.Score.matedIn(0).? },
        .{ .fen = "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", .expected = .zero },
    };
    for (cases) |case| {
        inline for (.{ false, true }) |mate_windows| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(case.fen, &root);
            const original_key = position.current.key;
            var harness: Harness = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const result = search.baseline.runWithFeatures(
                .{ .mate_windows = mate_windows },
                &position,
                harness.binding(),
                .{ .depth = 6 },
                &control,
                &harness.thread,
                null,
                null,
                &counters,
            );
            try std.testing.expectEqual(case.expected, result.evidence.value);
            try std.testing.expectEqual(search.types.Provenance.terminal, result.evidence.provenance);
            try std.testing.expectEqual(search.types.Termination.terminal, result.termination);
            try std.testing.expect(result.best_move == null);
            try std.testing.expect(chess.state.isConsistent(&position));
            try std.testing.expectEqual(original_key, position.current.key);
        }
    }
}

test "MAN-S31 preserves root extension and removes only interior check increments" {
    // The checked root is entered once per completed iteration. With the
    // interior producer disabled, those are the only check-extension events.
    // A non-checked mating root exercises checked children but must emit none.
    const cases = [_]struct { fen: []const u8, root_checked: bool }{
        .{ .fen = "4k3/8/8/8/8/8/4R3/4K3 b - - 0 1", .root_checked = true },
        .{ .fen = "7k/8/5KQ1/8/8/8/8/8 w - - 0 1", .root_checked = false },
    };
    for (cases) |case| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(case.fen, &root);
        const original_key = position.current.key;
        var harness: Harness = .{};
        var counters: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        // The settled-mate stop is pinned off: this test counts root entries
        // per completed iteration, and a mate that ends the loop early would
        // measure the stopping rule instead of the extension producer.
        const result = search.baseline.runWithFeatures(
            .{ .nonroot_check_extension = false, .settled_mate_stop = false },
            &position,
            harness.binding(),
            .{ .depth = 2 },
            &control,
            &harness.thread,
            null,
            null,
            &counters,
        );
        try std.testing.expectEqual(@as(u16, 2), result.completed.?.depth);
        try std.testing.expectEqual(@as(u64, if (case.root_checked) 2 else 0), counters.extensions_by_cause[@backingInt(search.diagnostics.ExtensionCause.check)]);
        try std.testing.expect(counters.context_in_check != 0);
        if (!case.root_checked)
            try std.testing.expectEqual(@as(?i32, 1), result.evidence.value.mateDistance());
        try expectLegalPv(case.fen, result.completed.?.pv.slice());
        try std.testing.expect(chess.state.isConsistent(&position));
        try std.testing.expectEqual(original_key, position.current.key);
    }
}

test "MAN-S31 preserves terminal rules and special-move forcing outcomes" {
    // Independent chess oracles: checkmate/stalemate, a free queen capture,
    // and legal special moves at a restricted root. Both arms must restore
    // the full root and publish a sequentially legal PV; scores need not match.
    const cases = [_]struct {
        fen: []const u8,
        only: ?[]const u8 = null,
        terminal: ?i32 = null,
        positive: bool = false,
    }{
        .{ .fen = "7k/6Q1/5K2/8/8/8/8/8 b - - 100 1", .terminal = -32000 },
        .{ .fen = "7k/5K2/6Q1/8/8/8/8/8 b - - 0 1", .terminal = 0 },
        .{ .fen = "4k3/8/8/8/8/8/3q4/3RK3 w - - 0 1", .positive = true },
        .{ .fen = "4k3/P7/8/8/8/8/8/4K3 w - - 0 1", .only = "a7a8q" },
        .{ .fen = "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1", .only = "e5d6" },
        .{ .fen = "4k3/8/8/8/8/8/8/4K2R w K - 0 1", .only = "e1g1" },
    };
    inline for (.{ true, false }) |nonroot_extension| {
        for (cases) |case| {
            var root: chess.position.PositionState = .{};
            var position = try chess.fen.parse(case.fen, &root);
            const original = root;
            var harness: Harness = .{};
            var counters: search.diagnostics.Counters = .{};
            var control: search.types.NeverStop = .{};
            const only = if (case.only) |text| try chess.notation.parseLegal(&position, text) else chess.move.Move.none;
            const result = search.baseline.runRestrictedWithFeatures(
                .{ .nonroot_check_extension = nonroot_extension },
                &position,
                harness.binding(),
                .{ .depth = 3 },
                &control,
                &harness.thread,
                null,
                null,
                &counters,
                if (case.only != null) &.{only} else null,
            );
            if (case.terminal) |expected| {
                try std.testing.expectEqual(expected, result.evidence.value.raw());
                try std.testing.expectEqual(search.types.Provenance.terminal, result.evidence.provenance);
                try std.testing.expectEqual(@as(?chess.move.Move, null), result.best_move);
            } else {
                if (case.positive) try std.testing.expect(result.evidence.value.raw() > 0);
                if (case.only != null) try std.testing.expectEqual(only, result.best_move.?);
                try expectLegalPv(case.fen, result.completed.?.pv.slice());
            }
            try std.testing.expect(original.eqlSemantic(root));
            try std.testing.expect(chess.state.isConsistent(&position));
        }
    }
}

test "IIR reduces only a non-root PV node without TT move authority" {
    // With no table, the first child of the depth-six restricted root is a
    // non-root depth-five PV node lacking a legal TT move. That is precisely
    // the confidence gap IIR represents; the root iteration itself must still
    // complete at the requested depth.
    const fen_text = "8/8/p1p5/1p5p/1P5P/P1P5/8/K1k5 w - - 0 1";
    var enabled_root: chess.position.PositionState = .{};
    var disabled_root: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_root);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_root);
    const only_enabled = try chess.notation.parseLegal(&enabled_position, "a1a2");
    const only_disabled = try chess.notation.parseLegal(&disabled_position, "a1a2");
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runRestrictedWithFeatures(
        .{ .shallow_selectivity = false },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 6 },
        &enabled_control,
        &enabled_harness.thread,
        null,
        null,
        &enabled_counters,
        &.{only_enabled},
    );
    const disabled = search.baseline.runRestrictedWithFeatures(
        .{ .internal_iterative_reduction = false, .shallow_selectivity = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 6 },
        &disabled_control,
        &disabled_harness.thread,
        null,
        null,
        &disabled_counters,
        &.{only_disabled},
    );

    try std.testing.expect(enabled_counters.internal_iterative_reductions != 0);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.internal_iterative_reductions);
    try std.testing.expectEqual(@as(u16, 6), enabled.completed.?.depth);
    try std.testing.expectEqual(@as(u16, 6), disabled.completed.?.depth);
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
}

test "singular verification excludes only its legal TT move and leaks no TT authority" {
    // A deliberately strong but one-ply-shallow exact TT record is usable for
    // ordering and singular evidence at the depth-seven iteration, not as a
    // cutoff. The artificial score isolates the exclusion contract: every
    // alternative must fail below the threshold before the TT move extends.
    const fen_text = "8/8/p1p5/1p5p/1P5P/P1P5/8/K1k5 w - - 0 1";
    var seed_root: chess.position.PositionState = .{};
    var seed_position = try chess.fen.parse(fen_text, &seed_root);
    const root_move = try chess.notation.parseLegal(&seed_position, "a1a2");
    var child_state: chess.position.PositionState = undefined;
    chess.transition.makeMove(&seed_position, root_move, &child_state);
    const tt_move = try chess.notation.parseLegal(&seed_position, "c1d1");

    var storage: [256]search.tt.Cluster = undefined;
    var candidate_storage: [256]search.tt.Cluster = undefined;
    var disabled_storage: [256]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var candidate_table = search.tt.Table.init(&candidate_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    _ = table.store(
        seed_position.current.key,
        tt_move,
        manta.score.Score.fromOrdinary(1_000).?,
        null,
        5,
        .exact,
        .full_search,
        1,
    );
    _ = disabled_table.store(
        seed_position.current.key,
        tt_move,
        manta.score.Score.fromOrdinary(1_000).?,
        null,
        5,
        .exact,
        .full_search,
        1,
    );
    _ = candidate_table.store(
        seed_position.current.key,
        tt_move,
        manta.score.Score.fromOrdinary(1_000).?,
        null,
        5,
        .exact,
        .full_search,
        1,
    );

    var root_state: chess.position.PositionState = .{};
    var candidate_root_state: chess.position.PositionState = .{};
    var disabled_root_state: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root_state);
    var candidate_position = try chess.fen.parse(fen_text, &candidate_root_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_root_state);
    const only = try chess.notation.parseLegal(&position, "a1a2");
    const candidate_only = try chess.notation.parseLegal(&candidate_position, "a1a2");
    const disabled_only = try chess.notation.parseLegal(&disabled_position, "a1a2");
    var harness: Harness = .{};
    var candidate_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var candidate_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    var candidate_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};
    const result = search.baseline.runRestrictedWithFeatures(
        // Pre-MAN-S37 tree: these counts were measured where principal nodes
        // still consumed stored verdicts, and the contract under test is the
        // exclusion probe, not which nodes cut.
        .{ .shallow_selectivity = false, .pv_table_refusal = false },
        &position,
        harness.binding(),
        .{ .depth = 7 },
        &control,
        &harness.thread,
        &table,
        null,
        &counters,
        &.{only},
    );
    const candidate = search.baseline.runRestrictedWithFeatures(
        .{ .singular_exclusion_horizon = true, .shallow_selectivity = false, .pv_table_refusal = false },
        &candidate_position,
        candidate_harness.binding(),
        .{ .depth = 7 },
        &candidate_control,
        &candidate_harness.thread,
        &candidate_table,
        null,
        &candidate_counters,
        &.{candidate_only},
    );
    const disabled = search.baseline.runRestrictedWithFeatures(
        .{ .singular_extension = false, .shallow_selectivity = false, .pv_table_refusal = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 7 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        null,
        &disabled_counters,
        &.{disabled_only},
    );

    try std.testing.expect(counters.singular_attempts != 0);
    try std.testing.expect(counters.singular_extensions != 0);
    try std.testing.expectEqual(counters.singular_attempts, counters.exclusion_moves_skipped);
    try std.testing.expectEqual(
        counters.singular_attempts,
        counters.context_by_route[@backingInt(search.types.EntryRoute.singular_probe)],
    );
    try std.testing.expectEqual(
        @as(u64, 0),
        counters.tt_stores_by_producer[@backingInt(search.types.Provenance.exclusion_search)],
    );
    try std.testing.expectEqual(@as(u16, 7), result.completed.?.depth);
    try std.testing.expect(candidate_counters.singular_attempts != 0);
    try std.testing.expect(candidate_counters.singular_extensions != 0);
    try std.testing.expectEqual(candidate_counters.singular_attempts, candidate_counters.exclusion_moves_skipped);
    try std.testing.expectEqual(
        @as(u64, 0),
        candidate_counters.tt_stores_by_producer[@backingInt(search.types.Provenance.exclusion_search)],
    );
    try std.testing.expectEqual(@as(u16, 7), candidate.completed.?.depth);
    try std.testing.expect(candidate.nodes > 0 and result.nodes > 0);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.singular_attempts);
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.singular_extensions);
    try std.testing.expectEqual(@as(u16, 7), disabled.completed.?.depth);
    try expectLegalPv(fen_text, result.completed.?.pv.slice());
    try expectLegalPv(fen_text, candidate.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&position));
    try std.testing.expect(chess.state.isConsistent(&candidate_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
}

test "singular exclusion cancellation restores worker and board state" {
    // SCORE-022/QUAL-016: stop is first observed inside the same-position
    // exclusion search. Both the excluded-move marker and every parent chess/
    // evaluator transition must unwind before the incomplete result returns.
    const StopAtSingular = struct {
        counters: *const search.diagnostics.Counters,

        pub fn shouldStop(self: *@This()) bool {
            return self.counters.singular_attempts != 0;
        }
    };
    const fen_text = "8/8/p1p5/1p5p/1P5P/P1P5/8/K1k5 w - - 0 1";
    var seed_root: chess.position.PositionState = .{};
    var seed_position = try chess.fen.parse(fen_text, &seed_root);
    const root_move = try chess.notation.parseLegal(&seed_position, "a1a2");
    var child_state: chess.position.PositionState = undefined;
    chess.transition.makeMove(&seed_position, root_move, &child_state);
    const tt_move = try chess.notation.parseLegal(&seed_position, "c1d1");

    var storage: [256]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    _ = table.store(
        seed_position.current.key,
        tt_move,
        manta.score.Score.fromOrdinary(1_000).?,
        null,
        5,
        .exact,
        .full_search,
        1,
    );

    var root_state: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root_state);
    const original_key = position.current.key;
    const only = try chess.notation.parseLegal(&position, "a1a2");
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control = StopAtSingular{ .counters = &counters };
    const result = search.baseline.runRestrictedWithFeatures(
        .{ .shallow_selectivity = false },
        &position,
        harness.binding(),
        .{ .depth = 7 },
        &control,
        &harness.thread,
        &table,
        null,
        &counters,
        &.{only},
    );

    try std.testing.expectEqual(search.types.Termination.stopped, result.termination);
    try std.testing.expect(counters.singular_attempts != 0);
    try std.testing.expectEqual(chess.move.Move.none.raw(), harness.thread.ply_contexts[1].excluded_move.raw());
    try std.testing.expectEqual(original_key, position.current.key);
    try std.testing.expect(position.current.previous == null);
    try std.testing.expect(chess.state.isConsistent(&position));
}

test "balanced quiet outcomes feed ordering and conservative LMR confidence" {
    // Pre-core ablation: this switch is superseded by ADR-0071's production
    // core, which ignores it, so both arms pin the umbrella off and keep
    // testing the accepted mechanism this test was written against.
    // A full-authority quiet cutoff rewards its move and penalizes only the
    // earlier quiet alternatives that were actually searched. Net-positive
    // history may protect a later quiet from reduction, but it never creates
    // score, PV, terminal, draw, or legality authority.
    const fen_text = "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P4/2NBPN2/PPQ2PPP/R1B1K2R w KQ - 4 8";
    var candidate_state: chess.position.PositionState = .{};
    var legacy_state: chess.position.PositionState = .{};
    var candidate_position = try chess.fen.parse(fen_text, &candidate_state);
    var legacy_position = try chess.fen.parse(fen_text, &legacy_state);
    var candidate_harness: Harness = .{};
    var legacy_harness: Harness = .{};
    var candidate_storage: [1024]search.tt.Cluster = undefined;
    var legacy_storage: [1024]search.tt.Cluster = undefined;
    var candidate_table = search.tt.Table.init(&candidate_storage);
    var legacy_table = search.tt.Table.init(&legacy_storage);
    var candidate_ordering: search.ordering.State = .{};
    var legacy_ordering: search.ordering.State = .{};
    var candidate_counters: search.diagnostics.Counters = .{};
    var legacy_counters: search.diagnostics.Counters = .{};
    var candidate_control: search.types.NeverStop = .{};
    var legacy_control: search.types.NeverStop = .{};

    const candidate = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .balanced_history = true,
            .history_lmr = true,
            .qsearch_see = false,
            .shallow_selectivity = false,
            .contextual_history = false,
        },
        &candidate_position,
        candidate_harness.binding(),
        .{ .depth = 7 },
        &candidate_control,
        &candidate_harness.thread,
        &candidate_table,
        &candidate_ordering,
        &candidate_counters,
    );
    const legacy = search.baseline.runWithFeatures(
        .{
            .selective_core = false,
            .balanced_history = false,
            .history_lmr = false,
            .qsearch_see = false,
            .shallow_selectivity = false,
            .contextual_history = false,
        },
        &legacy_position,
        legacy_harness.binding(),
        .{ .depth = 7 },
        &legacy_control,
        &legacy_harness.thread,
        &legacy_table,
        &legacy_ordering,
        &legacy_counters,
    );

    try std.testing.expect(candidate_counters.history_rewards != 0);
    try std.testing.expect(candidate_counters.history_penalties != 0);
    try std.testing.expect(candidate_counters.lmr_history_protections != 0);
    try std.testing.expectEqual(@as(u64, 0), legacy_counters.history_penalties);
    try std.testing.expectEqual(@as(u64, 0), legacy_counters.lmr_history_protections);
    try std.testing.expectEqual(search.types.Bound.exact, candidate.evidence.bound);
    try std.testing.expectEqual(search.types.Bound.exact, legacy.evidence.bound);
    try std.testing.expect(chess.movegen.isLegal(&candidate_position, candidate.best_move.?));
    try std.testing.expect(chess.movegen.isLegal(&legacy_position, legacy.best_move.?));
    try expectLegalPv(fen_text, candidate.completed.?.pv.slice());
    try expectLegalPv(fen_text, legacy.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&candidate_position));
    try std.testing.expect(chess.state.isConsistent(&legacy_position));
}

test "staged ordering puts a legal TT move before killers and quiet history" {
    // All moves in the initial position are unique quiets. This independently
    // protects one-shot TT emission, stage precedence and stable generation
    // order for equal-ranked tail moves.
    var root_state: chess.position.PositionState = .{};
    var value = try chess.fen.parse(chess.fen.start_position, &root_state);
    var moves = chess.position.MoveList.init();
    chess.movegen.generate(.all, &value, &moves);
    const tt_move = try chess.notation.parseLegal(&value, "e2e4");
    const killer = try chess.notation.parseLegal(&value, "d2d4");
    const history_move = try chess.notation.parseLegal(&value, "g1f3");
    var heuristics: search.ordering.State = .{};
    heuristics.killers[0][0] = killer;
    heuristics.quiet_history[chess.types.Color.white.index()][history_move.from().index()][history_move.to().index()] = 100;
    var harness: Harness = .{};
    const generated = moves;
    var picker = search.ordering.Picker.init(
        true,
        &moves,
        &value,
        harness.binding(),
        tt_move,
        &heuristics,
        .{},
        0,
        null,
        .{},
        true,
        true,
    );
    var selected: [chess.types.move_capacity]chess.move.Move = undefined;
    var selected_count: usize = 0;
    var tt_count: usize = 0;
    while (picker.next()) |selection| {
        try std.testing.expectEqual(selected_count, selection.index);
        selected[selected_count] = selection.chess_move;
        selected_count += 1;
        if (selection.source == .tt) tt_count += 1;
    }
    try std.testing.expectEqual(@as(usize, generated.count), selected_count);
    try std.testing.expectEqual(@as(usize, 1), tt_count);
    try std.testing.expectEqual(tt_move, selected[0]);
    try std.testing.expectEqual(killer, selected[1]);
    try std.testing.expectEqual(history_move, selected[2]);

    var tail_index: usize = 3;
    for (generated.slice()) |generated_move| {
        if (generated_move.raw() == tt_move.raw() or
            generated_move.raw() == killer.raw() or
            generated_move.raw() == history_move.raw()) continue;
        try std.testing.expectEqual(generated_move, selected[tail_index]);
        tail_index += 1;
    }
    try std.testing.expectEqual(selected_count, tail_index);
}

test "picker freezes sibling ranks before descendant history updates" {
    // SCORE-015/FUNC-005/QUAL-014: recursive child searches update shared
    // worker-local history. A parent's already-ranked legal siblings must keep
    // their node-entry order; observing later updates changes the deterministic
    // search tree even when move membership is identical.
    var root_state: chess.position.PositionState = .{};
    var value = try chess.fen.parse(chess.fen.start_position, &root_state);
    var moves = chess.position.MoveList.init();
    chess.movegen.generate(.all, &value, &moves);
    const generated = moves;
    const boosted = generated.moves[@as(usize, generated.count) - 1];
    var heuristics: search.ordering.State = .{};
    var harness: Harness = .{};
    var frozen = search.ordering.Picker.init(
        true,
        &moves,
        &value,
        harness.binding(),
        null,
        &heuristics,
        .{},
        0,
        null,
        .{},
        true,
        true,
    );

    heuristics.quiet_history[value.side_to_move.index()][boosted.from().index()][boosted.to().index()] = 1000;
    const frozen_first = frozen.next().?.chess_move;

    var fresh_moves = generated;
    var fresh = search.ordering.Picker.init(
        true,
        &fresh_moves,
        &value,
        harness.binding(),
        null,
        &heuristics,
        .{},
        0,
        null,
        .{},
        true,
        true,
    );
    const fresh_first = fresh.next().?.chess_move;

    try std.testing.expectEqual(generated.moves[0], frozen_first);
    try std.testing.expectEqual(boosted, fresh_first);
}

test "live-history staging ranks delayed quiets after descendant updates" {
    // Phase 6.5.1b/SCORE-015: a legal quiet TT move proves the node is not
    // terminal without forcing generation of its quiet siblings. Once that
    // move has been searched, the delayed stage must observe newer worker-
    // local history, emit the TT move only once and preserve the full legal
    // move set without allocation.
    var root_state: chess.position.PositionState = .{};
    var value = try chess.fen.parse(chess.fen.start_position, &root_state);
    var expected = chess.position.MoveList.init();
    chess.movegen.generate(.all, &value, &expected);
    const tt_move = try chess.notation.parseLegal(&value, "e2e4");
    const boosted = try chess.notation.parseLegal(&value, "g1f3");
    var staged = chess.position.MoveList.init();
    staged.append(tt_move);
    var heuristics: search.ordering.State = .{};
    var harness: Harness = .{};
    var picker = search.ordering.LiveHistoryPicker.init(
        true,
        &staged,
        &value,
        harness.binding(),
        tt_move,
        &heuristics,
        .{},
        0,
        null,
        .{},
        true,
        true,
        true,
    );

    var emitted: [chess.types.move_capacity]chess.move.Move = undefined;
    var emitted_count: usize = 0;
    emitted[emitted_count] = picker.next().?.chess_move;
    emitted_count += 1;
    try std.testing.expectEqual(tt_move, emitted[0]);
    try std.testing.expect(picker.next() == null);

    heuristics.quiet_history[value.side_to_move.index()][boosted.from().index()][boosted.to().index()] = 1000;
    const generated = picker.enterQuiets(
        true,
        &value,
        harness.binding(),
        tt_move,
        &heuristics,
        .{},
        0,
        null,
        .{},
    ).?;
    try std.testing.expectEqual(expected.count - 1, generated);
    emitted[emitted_count] = picker.next().?.chess_move;
    try std.testing.expectEqual(boosted, emitted[emitted_count]);
    emitted_count += 1;
    while (picker.next()) |selection| {
        emitted[emitted_count] = selection.chess_move;
        emitted_count += 1;
    }

    try std.testing.expectEqual(expected.count, emitted_count);
    for (emitted[0..emitted_count], 0..) |left, index| {
        var found = false;
        for (expected.slice()) |right| {
            if (left.raw() == right.raw()) found = true;
        }
        try std.testing.expect(found);
        for (emitted[index + 1 .. emitted_count]) |right|
            try std.testing.expect(left.raw() != right.raw());
    }
}

test "live-history staged search is deterministic legal and observable" {
    // FUNC-004/FUNC-005/PERF-006: the candidate may change its tree and PV,
    // but two cleared 1T runs must agree exactly, publish a sequentially legal
    // PV, restore the root and populate both delayed-generation stages.
    const fen_text = chess.fen.start_position;
    var first_root: chess.position.PositionState = .{};
    var second_root: chess.position.PositionState = .{};
    var first_position = try chess.fen.parse(fen_text, &first_root);
    var second_position = try chess.fen.parse(fen_text, &second_root);
    var first_harness: Harness = .{};
    var second_harness: Harness = .{};
    var first_storage: [4096]search.tt.Cluster = undefined;
    var second_storage: [4096]search.tt.Cluster = undefined;
    var first_table = search.tt.Table.init(&first_storage);
    var second_table = search.tt.Table.init(&second_storage);
    var first_ordering: search.ordering.State = .{};
    var second_ordering: search.ordering.State = .{};
    var first_counters: search.diagnostics.Counters = .{};
    var second_counters: search.diagnostics.Counters = .{};
    var first_control: search.types.NeverStop = .{};
    var second_control: search.types.NeverStop = .{};
    const candidate = search.types.Features{ .live_history_staging = true };

    const first = search.baseline.runWithFeatures(
        candidate,
        &first_position,
        first_harness.binding(),
        .{ .depth = 6 },
        &first_control,
        &first_harness.thread,
        &first_table,
        &first_ordering,
        &first_counters,
    );
    const second = search.baseline.runWithFeatures(
        candidate,
        &second_position,
        second_harness.binding(),
        .{ .depth = 6 },
        &second_control,
        &second_harness.thread,
        &second_table,
        &second_ordering,
        &second_counters,
    );

    try std.testing.expectEqual(first.nodes, second.nodes);
    try std.testing.expectEqual(first.evidence, second.evidence);
    try std.testing.expectEqual(first.best_move.?, second.best_move.?);
    try std.testing.expectEqualSlices(
        chess.move.Move,
        first.completed.?.pv.slice(),
        second.completed.?.pv.slice(),
    );
    try std.testing.expect(first_counters.live_history_staged_nodes != 0);
    try std.testing.expect(first_counters.live_history_tacticals_generated != 0);
    try std.testing.expect(first_counters.live_history_quiet_stages != 0);
    try std.testing.expect(first_counters.live_history_quiets_generated != 0);
    try std.testing.expectEqual(
        first_counters.live_history_staged_nodes,
        second_counters.live_history_staged_nodes,
    );
    try expectLegalPv(fen_text, first.completed.?.pv.slice());
    try expectLegalPv(fen_text, second.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&first_position));
    try std.testing.expect(chess.state.isConsistent(&second_position));
}

test "full-depth LMR false positives train reply ordering only" {
    // SCORE-002/QUAL-014: a reduced probe is not training evidence. Only its
    // mandatory full-depth upper-bound re-search may penalize the quiet reply;
    // disabling this consumer must remove every such update while both legal
    // searches restore their root positions.
    const fen_text = chess.fen.start_position;
    var enabled_root: chess.position.PositionState = .{};
    var disabled_root: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_root);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_root);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{ .lmr_synchronization = false, .lmr_reply_feedback = true },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 9 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{},
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 9 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expect(enabled_counters.contextual_history_lmr_failures != 0);
    try std.testing.expect(
        enabled_counters.contextual_history_lmr_failures <= enabled_counters.lmr_researches,
    );
    try std.testing.expectEqual(@as(u64, 0), disabled_counters.contextual_history_lmr_failures);
    try expectLegalPv(fen_text, enabled.completed.?.pv.slice());
    try expectLegalPv(fen_text, disabled.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&enabled_position));
    try std.testing.expect(chess.state.isConsistent(&disabled_position));
}

test "immediate stop diagnostics identify zero unpublished node work" {
    const StopNow = struct {
        pub fn shouldStop(_: *@This()) bool {
            return true;
        }
    };
    var root_state: chess.position.PositionState = .{};
    var value = try chess.fen.parse(chess.fen.start_position, &root_state);
    var harness: Harness = .{};
    var control: StopNow = .{};
    var counters: search.diagnostics.Counters = .{};
    const result = search.baseline.runWith(
        &value,
        harness.binding(),
        .{ .depth = 3 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
    );
    try std.testing.expectEqual(search.types.Termination.stopped, result.termination);
    try std.testing.expectEqual(@as(?u64, 0), counters.abort_node);
    try std.testing.expectEqual(@as(u64, 1), counters.stop_checks);
}

test "ProbCut cancellation unwinds the tactical move and evaluator state" {
    // QUAL-014/016: cancellation is first observed inside the qsearch entered
    // after a ProbCut capture has been made. The error path must undo both the
    // chess transition and incremental evaluator update before publication.
    const StopAtProbCut = struct {
        counters: *const search.diagnostics.Counters,

        pub fn shouldStop(self: *@This()) bool {
            return self.counters.probcut_moves != 0;
        }
    };
    var root_state: chess.position.PositionState = .{};
    var position = try chess.fen.parse(chess.fen.start_position, &root_state);
    const original_key = position.current.key;
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control = StopAtProbCut{ .counters = &counters };
    const result = search.baseline.runWith(
        &position,
        harness.binding(),
        .{ .depth = 9 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
    );

    try std.testing.expectEqual(search.types.Termination.stopped, result.termination);
    try std.testing.expect(counters.probcut_moves != 0);
    try std.testing.expectEqual(original_key, position.current.key);
    try std.testing.expect(position.current.previous == null);
    try std.testing.expect(chess.state.isConsistent(&position));
}

fn expectLegalPv(fen_text: []const u8, pv: []const chess.move.Move) !void {
    // Legal PV replay is an independent consumer of the published root line;
    // every move must remain legal after each preceding transition.
    var states: [chess.types.max_ply]chess.position.PositionState = undefined;
    var root_state: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root_state);
    for (pv, 0..) |chess_move, ply| {
        try std.testing.expect(chess.movegen.isLegal(&position, chess_move));
        chess.transition.makeMove(&position, chess_move, &states[ply]);
    }
}

fn sumCounts(values: anytype) @typeInfo(@TypeOf(values)).array.child {
    const Value = @typeInfo(@TypeOf(values)).array.child;
    var total: Value = 0;
    for (values) |value| total += value;
    return total;
}

/// Independent stand-in for a loaded tablebase.
///
/// Real Syzygy files are a multi-hundred-megabyte external asset, so the search
/// integration is exercised against a prober that answers from an explicit
/// rule rather than from disk. This is deliberately not a reimplementation of
/// the format: it asserts only what search is allowed to assume about *any*
/// conforming prober, which is exactly the contract boundary under test.
const StubProber = struct {
    verdict: search.tablebase.Wdl,
    /// When set, `verdict` is interpreted for `side_relative_for` and negated
    /// when the opponent is to move so interior WDL probes remain side-consistent.
    side_relative_for: ?chess.types.Color = null,
    max_pieces: u8 = 5,
    probes: usize = 0,

    pub fn isLoaded(self: *const StubProber) bool {
        _ = self;
        return true;
    }

    pub fn probeWdl(
        self: *StubProber,
        position: *const chess.position.Position,
    ) search.tablebase.ProbeResult {
        self.probes += 1;
        const pieces: u8 = @intCast(@popCount(position.physical.occupied()));
        if (search.tablebase.wdlPrecondition(
            pieces,
            self.max_pieces,
            position.current.castling_rights != .none,
            position.current.rule50,
        )) |reason| return .{ .unavailable = reason };
        const wdl: search.tablebase.Wdl = if (self.side_relative_for) |owner|
            (if (position.side_to_move == owner) self.verdict else self.verdict.negate())
        else
            self.verdict;
        return .{ .available = wdl };
    }
};

test "a loaded tablebase supplies exact evidence with its own provenance" {
    // SCORE-005/FUNC-004: interior tablebase probes must resolve eligible
    // positions with side-consistent WDL evidence, record hits under their own
    // WDL buckets, and publish a legal move, legal PV, and positive score for
    // the winning side.
    const fen_text = "4k3/8/3K4/3P4/8/8/8/8 w - - 0 1";
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root);
    var harness: Harness = .{};
    var storage: [4096]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var heuristics: search.ordering.State = .{};
    var counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    var prober = StubProber{ .verdict = .win, .side_relative_for = .white };

    const result = search.baseline.runRestrictedWithTablebase(
        .{},
        &position,
        harness.binding(),
        .{ .depth = 4 },
        &control,
        &harness.thread,
        &table,
        &heuristics,
        &counters,
        null,
        &prober,
    );

    try std.testing.expect(prober.probes != 0);
    try std.testing.expect(counters.tablebase_hits != 0);
    try std.testing.expectEqual(
        counters.tablebase_hits,
        counters.tablebase_hits_by_wdl[@backingInt(search.tablebase.Wdl.win)] +
            counters.tablebase_hits_by_wdl[@backingInt(search.tablebase.Wdl.loss)],
    );
    // Interior evidence must never be published as the root's own producer.
    try std.testing.expect(result.best_move != null);
    try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
    try expectLegalPv(fen_text, result.completed.?.pv.slice());
    try std.testing.expect(chess.state.isConsistent(&position));
    // The winning side must not be told the position is merely equal.
    try std.testing.expect(result.evidence.value.raw() > 0);
}

test "tablebase probing is inert without a loaded prober" {
    // The accepted MAN-S19 head must be reproduced exactly whenever no
    // tablebase is configured, which is the normal deployment.
    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var enabled_state: chess.position.PositionState = .{};
    var disabled_state: chess.position.PositionState = .{};
    var enabled_position = try chess.fen.parse(fen_text, &enabled_state);
    var disabled_position = try chess.fen.parse(fen_text, &disabled_state);
    var enabled_harness: Harness = .{};
    var disabled_harness: Harness = .{};
    var enabled_storage: [4096]search.tt.Cluster = undefined;
    var disabled_storage: [4096]search.tt.Cluster = undefined;
    var enabled_table = search.tt.Table.init(&enabled_storage);
    var disabled_table = search.tt.Table.init(&disabled_storage);
    var enabled_ordering: search.ordering.State = .{};
    var disabled_ordering: search.ordering.State = .{};
    var enabled_counters: search.diagnostics.Counters = .{};
    var disabled_counters: search.diagnostics.Counters = .{};
    var enabled_control: search.types.NeverStop = .{};
    var disabled_control: search.types.NeverStop = .{};

    const enabled = search.baseline.runWithFeatures(
        .{ .syzygy = true },
        &enabled_position,
        enabled_harness.binding(),
        .{ .depth = 6 },
        &enabled_control,
        &enabled_harness.thread,
        &enabled_table,
        &enabled_ordering,
        &enabled_counters,
    );
    const disabled = search.baseline.runWithFeatures(
        .{ .syzygy = false },
        &disabled_position,
        disabled_harness.binding(),
        .{ .depth = 6 },
        &disabled_control,
        &disabled_harness.thread,
        &disabled_table,
        &disabled_ordering,
        &disabled_counters,
    );

    try std.testing.expectEqual(@as(u64, 0), enabled_counters.tablebase_hits);
    try std.testing.expectEqual(disabled.nodes, enabled.nodes);
    try std.testing.expectEqual(disabled.evidence.value.raw(), enabled.evidence.value.raw());
    try std.testing.expectEqual(disabled.evidence.provenance, enabled.evidence.provenance);
    try std.testing.expectEqual(disabled.best_move.?.raw(), enabled.best_move.?.raw());
    try std.testing.expectEqual(disabled.completed.?.depth, enabled.completed.?.depth);
}

test "a rules-decided draw at the root is not replaced by tablebase evidence" {
    // The fifty-move rule is decided by the rules of chess, not by a table. A
    // prober insisting the position is won must not change the published
    // result, so the root draw check has to precede any probing.
    //
    // Note the interior contrast: once a pawn move or capture resets the
    // halfmove clock, deeper nodes legitimately become probeable again. That
    // is correct, and it is why the clock is a per-node precondition rather
    // than a property of the search as a whole.
    const fen_text = "8/8/8/4k3/8/8/4P3/4K3 w - - 100 60";
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root);
    var harness: Harness = .{};
    var counters: search.diagnostics.Counters = .{};
    var control: search.types.NeverStop = .{};
    var prober = StubProber{ .verdict = .win };

    const result = search.baseline.runRestrictedWithTablebase(
        .{},
        &position,
        harness.binding(),
        .{ .depth = 4 },
        &control,
        &harness.thread,
        null,
        null,
        &counters,
        null,
        &prober,
    );

    try std.testing.expectEqual(search.types.Termination.root_draw, result.termination);
    try std.testing.expectEqual(@as(i32, 0), result.evidence.value.raw());
    try std.testing.expectEqual(search.types.Provenance.terminal, result.evidence.provenance);
    try std.testing.expectEqual(@as(u64, 0), counters.tablebase_hits);
    try std.testing.expect(result.best_move != null);
    try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
    try std.testing.expect(chess.state.isConsistent(&position));
}

test "a nonzero halfmove clock suppresses probing at that node" {
    // Syzygy WDL tables are indexed at a reset clock only. This is the
    // per-node precondition in isolation, independent of any search shape.
    var root: chess.position.PositionState = .{};
    const position = try chess.fen.parse("8/8/8/4k3/8/8/4P3/4K3 w - - 7 40", &root);
    var prober = StubProber{ .verdict = .win };
    try std.testing.expectEqual(
        search.tablebase.ProbeResult{ .unavailable = .halfmove_clock },
        prober.probeWdl(&position),
    );
}

test "search evidence observation preserves the accepted search result" {
    // Step 6.5.9 is diagnostic substrate: enabling it may populate typed facts
    // and paired shadow outcomes, but cannot change nodes, result, PV or the
    // restored root. The test runs only in the explicitly enabled build.
    if (comptime !search.types.search_evidence_observation_compiled)
        return error.SkipZigTest;

    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var observed_root: chess.position.PositionState = .{};
    var control_root: chess.position.PositionState = .{};
    var observed_position = try chess.fen.parse(fen_text, &observed_root);
    var control_position = try chess.fen.parse(fen_text, &control_root);
    const observed_key = observed_position.current.key;
    const control_key = control_position.current.key;
    var observed_harness: Harness = .{};
    var control_harness: Harness = .{};
    var observed_ordering: search.ordering.State = .{};
    var control_ordering: search.ordering.State = .{};
    var observed_observer: search.diagnostics.Disabled = .{};
    var control_observer: search.diagnostics.Disabled = .{};
    var observed_control: search.types.NeverStop = .{};
    var plain_control: search.types.NeverStop = .{};

    const observed = search.baseline.runWithFeatures(
        .{ .search_evidence_observation = true },
        &observed_position,
        observed_harness.binding(),
        .{ .depth = 5 },
        &observed_control,
        &observed_harness.thread,
        null,
        &observed_ordering,
        &observed_observer,
    );
    const plain = search.baseline.runWithFeatures(
        .{},
        &control_position,
        control_harness.binding(),
        .{ .depth = 5 },
        &plain_control,
        &control_harness.thread,
        null,
        &control_ordering,
        &control_observer,
    );

    try std.testing.expectEqual(plain.nodes, observed.nodes);
    try std.testing.expectEqual(plain.evidence.value.raw(), observed.evidence.value.raw());
    try std.testing.expectEqual(plain.evidence.bound, observed.evidence.bound);
    try std.testing.expectEqual(plain.evidence.provenance, observed.evidence.provenance);
    try std.testing.expectEqual(plain.best_move.?.raw(), observed.best_move.?.raw());
    try std.testing.expectEqualSlices(
        chess.move.Move,
        plain.completed.?.pv.slice(),
        observed.completed.?.pv.slice(),
    );
    try std.testing.expectEqual(observed_key, observed_position.current.key);
    try std.testing.expectEqual(control_key, control_position.current.key);
    try std.testing.expect(chess.state.isConsistent(&observed_position));
    try expectLegalPv(fen_text, observed.completed.?.pv.slice());

    const summary = observed_harness.thread.search_evidence.summary();
    try std.testing.expect(summary.static_facts != 0);
    try std.testing.expect(summary.tt_facts != 0);
    try std.testing.expect(summary.windows != 0);
    try std.testing.expect(summary.node_plans != 0);
    try std.testing.expect(summary.move_plans != 0);
    try std.testing.expect(summary.history_facts != 0);
    try std.testing.expect(summary.ranking_history_facts != 0);
    try std.testing.expect(summary.depth_history_facts != 0);
    try std.testing.expect(summary.outcomes != 0);
    try std.testing.expect(summary.reduced_only_outcomes != 0);
    try std.testing.expect(summary.reduced_sibling_outcomes != 0);
    try std.testing.expect(summary.shadow_admitted != 0);
    try std.testing.expect(summary.updates != 0);
    const snapshot = observed_harness.thread.search_evidence.snapshot();
    try std.testing.expect(snapshot.static_facts != null);
    try std.testing.expect(snapshot.tt_facts != null);
    try std.testing.expect(snapshot.window != null);
    try std.testing.expect(snapshot.node_plan != null);
    try std.testing.expect(snapshot.move_facts != null);
    try std.testing.expect(snapshot.move_plan != null);
    try std.testing.expect(snapshot.history != null);
    try std.testing.expectEqual(search.types.HistoryObservationPoint.ranking, snapshot.ranking_history.?.point);
    try std.testing.expectEqual(search.types.HistoryObservationPoint.depth, snapshot.depth_history.?.point);
    try std.testing.expect(snapshot.outcome != null);
    try std.testing.expectEqual(@as(?bool, null), snapshot.tt_facts.?.pv_origin);
    try std.testing.expect(snapshot.move_facts.?.chess_move.isChessMove());
    try std.testing.expect(snapshot.move_facts.?.searched_before <= snapshot.move_facts.?.selected_ordinal);
}

test "the paired relation is trained predominantly at shallow remaining depth" {
    // ADR-0070 D1. An exact result keeps its winner's horizon rather than the
    // shortest searched path anywhere in its subtree, so admission is no longer
    // capped by an unrelated sibling. That correction does not make the
    // relation depth-stratified: the dominant gate is the accepted producer
    // rule, which admits only `full_search`/`pvs_probe` winners. Depth-one
    // nodes therefore never admit, because their child is a qsearch leaf.
    // This asserts that shape, not any exact count, so 6.5.10 cannot quietly
    // assume a depth-balanced sample.
    if (comptime !search.types.search_evidence_observation_compiled)
        return error.SkipZigTest;

    const fen_text = "r2qr1k1/p4ppp/1pn1bn2/2b1p3/4P3/1BN1BN2/PPP2PPP/R2QR1K1 b - - 6 10";
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root);
    var harness: Harness = .{};
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    var control: search.types.NeverStop = .{};

    _ = search.baseline.runWithFeatures(
        .{ .search_evidence_observation = true },
        &position,
        harness.binding(),
        .{ .depth = 9 },
        &control,
        &harness.thread,
        null,
        &heuristics,
        &observer,
    );

    const summary = harness.thread.search_evidence.summary();
    try std.testing.expect(summary.shadow_admitted != 0);
    // A depth-one winner is established by a quiescence leaf, which is not an
    // ordinary searched producer.
    try std.testing.expectEqual(@as(u64, 0), summary.shadow_admitted_by_depth[1]);
    // Admission does reach beyond the shallowest ordinary depth ...
    var deep_admitted: u64 = 0;
    for (summary.shadow_admitted_by_depth[3..]) |count| deep_admitted += count;
    try std.testing.expect(deep_admitted != 0);
    // ... but remains a small minority of the relation.
    try std.testing.expect(summary.shadow_admitted_by_depth[2] * 2 > summary.shadow_admitted);
    // Probe-only siblings stay visible as their own fact instead of silently
    // shortening the horizon that admitted these outcomes.
    try std.testing.expect(summary.reduced_sibling_outcomes != 0);
}

test "shadow evidence pairs value and support for one exact relation" {
    // A key represents one existing ordering relation. Value and support are
    // updated together; identical continuation contexts intentionally alias
    // because production uses one table across distances.
    if (comptime !search.types.search_evidence_observation_compiled)
        return error.SkipZigTest;

    var root: chess.position.PositionState = .{};
    const position = try chess.fen.parse(chess.fen.start_position, &root);
    const chess_move = chess.move.Move.normal(.e2, .e4);
    const quiet_key = search.ordering.quietEvidenceKey(.white, chess_move);
    const context = search.ordering.ContinuationContext{
        .previous_piece = .knight,
        .previous_to = .f6,
        .from_check = false,
        .tactical = false,
    };
    // Main history is indexed by side/from/to, so special-move encoding cannot
    // split a shadow cell that aliases one production cell.
    try std.testing.expectEqual(
        search.ordering.quietEvidenceKey(.white, chess.move.Move.normal(.e1, .g1)),
        search.ordering.quietEvidenceKey(.white, chess.move.Move.castling(.e1, .g1)),
    );
    _ = search.ordering.continuationEvidenceKey(&position, context, chess_move);

    var observation: search.types.SearchEvidenceObservation = .{};
    observation.record(quiet_key, 9);
    observation.record(quiet_key, -4);
    const sample = observation.sample(quiet_key).?;
    try std.testing.expectEqual(@as(u8, 2), sample.support);
    try std.testing.expect(sample.value < 9);
    observation.reset();
    try std.testing.expectEqual(@as(?search.types.OutcomeSupportCell, null), observation.sample(quiet_key));
}

test "cancelled search records an incomplete outcome without publishing it" {
    // Cancellation is not searched evidence. The observer may record the
    // interrupted route, while Result retains the legal fallback/completed
    // authority owned by the normal search contract.
    if (comptime !search.types.search_evidence_observation_compiled)
        return error.SkipZigTest;

    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(chess.fen.start_position, &root);
    const root_key = position.current.key;
    var harness: Harness = .{};
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    var control: search.types.NeverStop = .{};
    const result = search.baseline.runWithFeatures(
        .{ .search_evidence_observation = true },
        &position,
        harness.binding(),
        .{ .depth = 6, .nodes = 3 },
        &control,
        &harness.thread,
        null,
        &heuristics,
        &observer,
    );

    try std.testing.expectEqual(search.types.Termination.node_limit, result.termination);
    try std.testing.expect(result.best_move != null);
    try std.testing.expect(chess.movegen.isLegal(&position, result.best_move.?));
    try std.testing.expectEqual(root_key, position.current.key);
    try std.testing.expect(chess.state.isConsistent(&position));
    const outcome = harness.thread.search_evidence.snapshot().outcome.?;
    try std.testing.expect(!outcome.complete);
    try std.testing.expectEqual(@as(?search.types.OutcomeAttribution, null), outcome.attribution);
}

test "a root verdict is never taken from the transposition table" {
    // Issue #4: while a position has occurred twice, repeating it is simply
    // the position's own value, so a search stores the repeating move as the
    // root's best. The same board then completes a threefold. A record is
    // keyed by the position and carries neither the repetition history nor the
    // halfmove clock of the visit that stored it, so replaying that verdict at
    // the root -- the one node that publishes a move without searching -- drew
    // a won game. The record below is written directly, which is what the
    // earlier search leaves behind, so the test states the precondition
    // instead of depending on how another search happens to fill the table.
    const before_shuffle = "7k/8/7p/3r2p1/r4p2/5N1P/6PK/1R6 w - - 0 43";
    const shuffle = [_][]const u8{ "b1b8", "h8g7", "b8b7", "g7f8", "b7b8", "f8g7", "b8b7", "g7f8", "b7b8" };
    const repeating_move = "f8g7";
    // Above the searched depth, as in the game: this root is in check, so its
    // iterations search one ply deeper than they ask for.
    const stored_depth = 20;
    const search_depth = 12;

    inline for (.{ false, true }) |refuse_root| {
        var storage: [4096]search.tt.Cluster = undefined;
        var table = search.tt.Table.init(&storage);
        var heuristics: search.ordering.State = .{};
        var observer: search.diagnostics.Disabled = .{};
        // SAFETY: history.build initializes every state and move slot it exposes.
        var states: [10]chess.position.PositionState = undefined;
        var moves: [9]chess.move.Move = undefined;
        var game = try chess.history.build(before_shuffle, &shuffle, &states, &moves);

        const repeat = try chess.notation.parseLegal(&game.position, repeating_move);
        _ = table.store(
            game.position.current.key,
            repeat,
            manta.score.Score.fromOrdinary(500).?,
            null,
            stored_depth,
            .exact,
            .full_search,
            0,
        );

        var harness: Harness = .{};
        var control: search.types.NeverStop = .{};
        const result = search.baseline.runWithFeatures(
            // MAN-S37's principal refusal also covers the root, so it is
            // pinned off here: this test is about the root switch itself.
            .{ .root_table_refusal = refuse_root, .pv_table_refusal = false },
            &game.position,
            harness.binding(),
            .{ .depth = search_depth },
            &control,
            &harness.thread,
            &table,
            &heuristics,
            &observer,
        );
        try std.testing.expect(chess.movegen.isLegal(&game.position, result.best_move.?));
        const played = try chess.notation.format(result.best_move.?);
        if (refuse_root) {
            // The root searches for itself, so the side to move keeps the win
            // instead of completing the threefold.
            try std.testing.expect(!std.mem.eql(u8, repeating_move, played.slice()));
            try std.testing.expect(result.evidence.value.raw() > 100);
        } else {
            // The 1.1.0 root replays the stale verdict, draws the won game and
            // reports the stored winning score while doing it.
            try std.testing.expectEqualStrings(repeating_move, played.slice());
            try std.testing.expectEqual(@as(i32, 500), result.evidence.value.raw());
        }
    }
}

const StubRootProber = struct {
    calls: u64 = 0,
    last_use_rule_fifty: ?bool = null,

    pub fn isLoaded(_: *const StubRootProber) bool {
        return true;
    }

    pub fn probeWdl(_: *const StubRootProber, _: *const chess.position.Position) search.tablebase.ProbeResult {
        return .{ .unavailable = .not_loaded };
    }

    pub fn probeRootMoves(
        self: *StubRootProber,
        _: *const chess.position.Position,
        legal_moves: []const chess.move.Move,
        use_rule_fifty: bool,
        out: *[chess.types.move_capacity]search.tablebase.RankedRootMove,
    ) ?usize {
        self.calls += 1;
        self.last_use_rule_fifty = use_rule_fifty;
        if (legal_moves.len < 2) return null;
        // Model a position where move 0 is a cursed win (ranks highest only
        // when rule-50 is ignored) and move 1 is a clean win/draw under rule-50.
        for (legal_moves, 0..) |chess_move, idx| {
            const rank: i32 = if (!use_rule_fifty)
                (if (idx == 0) 1000 else 0)
            else
                (if (idx == 1) 1000 else 0);
            out[idx] = .{ .move = chess_move, .rank = rank };
        }
        return legal_moves.len;
    }
};

test "Syzygy50MoveRule propagates to root probing and MultiPV bypasses root TB filtering" {
    const fen_text = "8/8/8/8/8/4k3/3R4/K7 w - - 0 1";
    var legal_root: chess.position.PositionState = .{};
    const probe_pos = try chess.fen.parse(fen_text, &legal_root);
    var legal = chess.position.MoveList.init();
    chess.movegen.generate(.all, &probe_pos, &legal);
    try std.testing.expect(legal.count >= 2);

    for ([_]bool{ true, false }) |use_rule_fifty| {
        var root: chess.position.PositionState = .{};
        var position = try chess.fen.parse(fen_text, &root);
        var harness: Harness = .{};
        var observer: search.diagnostics.Counters = .{};
        var control: search.types.NeverStop = .{};
        var prober: StubRootProber = .{};

        const result = search.baseline.runRestrictedWithTablebase(
            .{},
            &position,
            harness.binding(),
            .{ .depth = 2, .tablebase_use_rule_fifty = use_rule_fifty },
            &control,
            &harness.thread,
            null,
            null,
            &observer,
            null,
            &prober,
        );
        try std.testing.expectEqual(@as(u64, 1), prober.calls);
        try std.testing.expectEqual(@as(?bool, use_rule_fifty), prober.last_use_rule_fifty);
        const expected_move = if (use_rule_fifty) legal.slice()[1] else legal.slice()[0];
        try std.testing.expectEqual(expected_move.raw(), result.best_move.?.raw());
    }

    // MultiPV > 1 must skip root TB filtering so all top lines remain rankable.
    var multi_root: chess.position.PositionState = .{};
    var multi_pos = try chess.fen.parse(fen_text, &multi_root);
    var multi_harness: Harness = .{};
    var multi_observer: search.diagnostics.Counters = .{};
    var multi_control: search.types.NeverStop = .{};
    var multi_prober: StubRootProber = .{};
    _ = search.baseline.runRestrictedWithTablebase(
        .{},
        &multi_pos,
        multi_harness.binding(),
        .{ .depth = 2, .multi_pv = 3, .tablebase_use_rule_fifty = true },
        &multi_control,
        &multi_harness.thread,
        null,
        null,
        &multi_observer,
        null,
        &multi_prober,
    );
    try std.testing.expectEqual(@as(u64, 0), multi_prober.calls);
}

const MultiPvRecorder = struct {
    lines: [64]search.types.CompletedIteration = undefined,
    count: usize = 0,

    pub fn shouldStop(_: *MultiPvRecorder) bool {
        return false;
    }

    pub fn completedIteration(self: *MultiPvRecorder, completed: search.types.CompletedIteration) void {
        if (self.count < self.lines.len) {
            self.lines[self.count] = completed;
            self.count += 1;
        }
    }
};

test "MultiPV produces distinct legal root moves sorted non-increasing by score" {
    const fen_text = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1";
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(fen_text, &root);
    const original_key = position.current.key;
    var harness: Harness = .{};
    var storage: [1 << 12]search.tt.Cluster = undefined;
    var table = search.tt.Table.init(&storage);
    var heuristics: search.ordering.State = .{};
    var observer: search.diagnostics.Disabled = .{};
    var recorder: MultiPvRecorder = .{};

    const target_depth: u16 = 4;
    const requested_pv: u16 = 3;
    const result = search.baseline.runWith(
        &position,
        harness.binding(),
        .{ .depth = target_depth, .multi_pv = requested_pv },
        &recorder,
        &harness.thread,
        &table,
        &heuristics,
        &observer,
    );

    try std.testing.expectEqual(original_key, position.current.key);
    try std.testing.expect(chess.state.isConsistent(&position));
    try std.testing.expectEqual(@as(usize, target_depth * requested_pv), recorder.count);

    for (1..target_depth + 1) |d| {
        const base = (d - 1) * requested_pv;
        const depth_lines = recorder.lines[base .. base + requested_pv];
        for (depth_lines, 0..) |line, idx| {
            try std.testing.expectEqual(@as(u16, @intCast(d)), line.depth);
            try std.testing.expectEqual(@as(u16, @intCast(idx + 1)), line.multi_pv);
            try std.testing.expect(line.pv.length != 0);
            try expectLegalPv(fen_text, line.pv.slice());
            if (idx > 0) {
                try std.testing.expect(depth_lines[idx - 1].evidence.value.raw() >= line.evidence.value.raw());
                for (depth_lines[0..idx]) |prior| {
                    try std.testing.expect(prior.pv.moves[0].raw() != line.pv.moves[0].raw());
                }
            }
        }
    }

    const final_best = recorder.lines[(target_depth - 1) * requested_pv];
    try std.testing.expectEqual(final_best.pv.moves[0].raw(), result.best_move.?.raw());
    try std.testing.expectEqual(final_best.evidence.value.raw(), result.evidence.value.raw());
}

test "MultiPV clamps to restricted searchmoves and does not stop early on a single mate-in-1" {
    // White has a mate in 1 (Qg7#) alongside non-mating moves. MultiPV=3 must
    // still reach depth 3 so lines 2 and 3 are searched beyond depth 1.
    const mate_fen = "7k/8/6K1/8/8/8/8/6Q1 w - - 0 1";
    var root: chess.position.PositionState = .{};
    var position = try chess.fen.parse(mate_fen, &root);
    var harness: Harness = .{};
    var observer: search.diagnostics.Disabled = .{};
    var recorder: MultiPvRecorder = .{};

    const chosen = [_]chess.move.Move{
        try chess.notation.parseLegal(&position, "g1a1"),
        try chess.notation.parseLegal(&position, "g1b1"),
        try chess.notation.parseLegal(&position, "g1a7"),
    };
    const result = search.baseline.runRestricted(
        &position,
        harness.binding(),
        .{ .depth = 3, .multi_pv = 5 },
        &recorder,
        &harness.thread,
        null,
        null,
        &observer,
        &chosen,
    );

    // Requested 5 lines, restricted to 3 moves -> exactly 3 lines per depth * 3 depths.
    try std.testing.expectEqual(@as(usize, 9), recorder.count);
    try std.testing.expectEqual(@as(u16, 3), result.completed.?.depth);
    try std.testing.expect(result.evidence.value.isMate());
    for (recorder.lines[6..9]) |line| {
        var in_chosen = false;
        for (chosen) |c_move| if (c_move.raw() == line.pv.moves[0].raw()) {
            in_chosen = true;
        };
        try std.testing.expect(in_chosen);
    }
}

const AllocGuard = struct {
    io: std.Io,
    inner: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    forbid: std.atomic.Value(bool) = .init(false),
    total_allocs: std.atomic.Value(u64) = .init(0),
    forbidden_allocs: std.atomic.Value(u64) = .init(0),

    fn allocator(self: *AllocGuard) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        _ = self.total_allocs.fetchAdd(1, .monotonic);
        if (self.forbid.load(.acquire)) {
            _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
            return null;
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len) {
            _ = self.total_allocs.fetchAdd(1, .monotonic);
            if (self.forbid.load(.acquire)) {
                _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
                return false;
            }
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len) {
            _ = self.total_allocs.fetchAdd(1, .monotonic);
            if (self.forbid.load(.acquire)) {
                _ = self.forbidden_allocs.fetchAdd(1, .monotonic);
                return null;
            }
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *AllocGuard = @ptrCast(@alignCast(ctx));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.rawFree(memory, alignment, ret_addr);
    }
};

fn runZeroAllocSearch(
    guard: *AllocGuard,
    controller: *manta.engine.runtime.Controller,
    io: std.Io,
    depth: u16,
) !struct { allocs: u64, nodes: u64 } {
    var cancel = std.atomic.Value(u64).init(0);
    var ponderhit = std.atomic.Value(u64).init(0);
    var ponderhit_ns = std.atomic.Value(u64).init(0);
    var wake: std.Io.Semaphore = .{};
    var legal = chess.position.MoveList.init();
    chess.movegen.generate(.all, &controller.game.position, &legal);

    const before = guard.total_allocs.load(.acquire);
    _ = try manta.engine.runtime.start(
        controller,
        io,
        &cancel,
        &ponderhit,
        &ponderhit_ns,
        &wake,
        .{ .normal = .{
            .limits = .{ .depth = depth },
            .root_moves = chess.position.MoveList.init(),
            .legal_root_move_count = @intCast(legal.count),
            .restricted = false,
            .time_input = null,
            .received_ns = 0,
            .wdl_material = manta.score.wdlMaterial(&controller.game.position),
        } },
    );
    // Arm the guard across the entire live worker search execution (1T & 4T).
    guard.forbid.store(true, .release);
    const active = &controller.active.?;
    while (!active.done.isSet()) {
        while (active.progress.take(io)) |_| {}
        wake.waitUncancelable(io);
    }
    while (active.progress.take(io)) |_| {}
    guard.forbid.store(false, .release);

    const finished = manta.engine.runtime.finish(controller, io);
    const after = guard.total_allocs.load(.acquire);
    const result = finished.completion.normal;
    try std.testing.expect(result.best_move != null);
    try std.testing.expect(chess.movegen.isLegal(&controller.game.position, result.best_move.?));
    return .{ .allocs = after - before, .nodes = result.nodes };
}

test "search hot path performs zero heap allocations per node at 1T and 4T" {
    // Hot-path contract: zero heap allocation during live worker execution at
    // both 1T and 4T (including MultiPV > 1), and constant setup allocation
    // independent of depth and searched node count.
    const io = std.testing.io;
    var guard = AllocGuard{ .io = io, .inner = std.testing.allocator };
    var controller = try manta.engine.runtime.Controller.init(guard.allocator());
    defer controller.deinit();
    try controller.startWorker(io);

    for ([_]u16{ 1, 4 }) |threads| {
        try controller.resizeThreads(threads);
        for ([_]u16{ 1, 3 }) |multi_pv| {
            controller.multi_pv = multi_pv;
            controller.hash.table.clear();
            controller.clearSearchState();
            const shallow = try runZeroAllocSearch(&guard, &controller, io, 2);
            controller.hash.table.clear();
            controller.clearSearchState();
            const deep = try runZeroAllocSearch(&guard, &controller, io, 5);

            try std.testing.expectEqual(@as(u64, 0), guard.forbidden_allocs.load(.acquire));
            try std.testing.expectEqual(shallow.allocs, deep.allocs);
            try std.testing.expect(deep.nodes > shallow.nodes);
        }
    }
}
