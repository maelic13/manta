const std = @import("std");

pub fn build(b: *std.Build) void {
    const zlint = b.dependency("zlint", .{
        .target = b.graph.host,
        .optimize = .safe,
    });
    const run_zlint = b.addRunArtifact(zlint.artifact("zlint"));
    run_zlint.setCwd(b.path("../.."));
    run_zlint.addArg("--stdin");
    run_zlint.setStdIn(.{ .bytes =
        \\build.zig
        \\build_support/artifact.zig
        \\build_support/zig_version.zig
        \\src/main.zig
        \\src/manta.zig
        \\src/score.zig
        \\src/engine/root.zig
        \\src/engine/runtime.zig
        \\src/engine/time.zig
        \\src/search/baseline.zig
        \\src/search/diagnostics.zig
        \\src/search/ordering.zig
        \\src/search/root.zig
        \\src/search/tt.zig
        \\src/search/types.zig
        \\src/uci/session.zig
        \\src/uci/protocol.zig
        \\src/uci/tests.zig
        \\src/chess/attacks.zig
        \\src/chess/fen.zig
        \\src/chess/generated/magics.zig
        \\src/chess/move.zig
        \\src/chess/movegen.zig
        \\src/chess/notation.zig
        \\src/chess/position.zig
        \\src/chess/queries.zig
        \\src/chess/root.zig
        \\src/chess/state.zig
        \\src/chess/transition.zig
        \\src/chess/types.zig
        \\src/chess/zobrist.zig
        \\src/eval/contract.zig
        \\src/eval/cohorts.zig
        \\src/eval/endgame.zig
        \\src/eval/hce.zig
        \\src/eval/root.zig
        \\src/eval/sf11.zig
        \\src/eval/sf11_fit.zig
        \\src/eval/sf11_material.zig
        \\src/eval/sf11_params.zig
        \\src/eval/sf11_pawns.zig
        \\src/eval/sf11_terms.zig
        \\src/eval/trace.zig
        \\tests/root.zig
        \\tests/eval_reference.zig
        \\tests/eval_invariants.zig
        \\tests/sf11_parity.zig
        \\tests/search_baseline.zig
        \\tests/search_substrate.zig
        \\tests/support/seeds.zig
        \\tools/generate_attack_tables.zig
        \\tools/eval_bench.zig
        \\tools/generate_magics.zig
        \\tools/zlint/build.zig
        \\
    });

    const run_step = b.step("run", "Run ZLint against the repository");
    run_step.dependOn(&run_zlint.step);
}
