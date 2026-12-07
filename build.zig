const std = @import("std");
const builtin = @import("builtin");
const artifact = @import("build_support/artifact.zig");
const project_version = @import("build_support/version.zig");
const zig_version = @import("build_support/zig_version.zig");

pub fn build(b: *std.Build) void {
    zig_version.requireExact(builtin.zig_version_string);

    const tier = b.option(
        []const u8,
        "tier",
        "Select CPU tier: auto (host best portable), base, sse42, avx2, pext, avx512, universal, native, arm64",
    ) orelse "auto";
    const pgo = b.option(bool, "pgo", "Build with bitcode-driven LLVM PGO (requires ReleaseFast + clang/llvm-profdata)") orelse false;
    const pgo_depth = b.option(u16, "pgo-depth", "Bench depth for PGO training (default: 13)") orelse 13;
    const pgo_profile = b.option([]const u8, "pgo-profile", "Optional pre-merged .profdata to reuse when -Dpgo=true") orelse "";
    const pgo_profile_out = b.option([]const u8, "pgo-profile-out", "Optional path to save merged .profdata when -Dpgo=true") orelse "";
    const python_exe = b.option(
        []const u8,
        "python",
        "Python interpreter for -Dpgo driver",
    ) orelse if (b.graph.host.result.os.tag == .windows) "python" else "python3";
    const tune = b.option(
        bool,
        "tune",
        "Expose tune-only search and time parameters through UCI for SPSA",
    ) orelse false;
    const eval_rebuild = b.option(
        bool,
        "eval-rebuild",
        "Enable rebuilt Stockfish 11 classical HCE (Phase B switch, default: false)",
    ) orelse false;
    const profile_symbols = b.option(
        bool,
        "profile-symbols",
        "Keep line/inline debug symbols in ReleaseFast builds for profiling (default: false)",
    ) orelse false;
    const static_crt = b.option(
        bool,
        "static",
        "Link a static musl C runtime on Linux (portable release binaries)",
    ) orelse false;
    if (b.option([]const u8, "target", "Cross-compilation is not supported") != null or
        b.option([]const u8, "cpu", "Use -Dtier instead of raw CPU features") != null)
    {
        buildFatal("cross-target and raw CPU overrides are unsupported; build natively and use -Dtier", .{});
    }

    const host_cpu = b.graph.host.result.cpu;
    const host_os = b.graph.host.result.os.tag;
    if (static_crt and host_os == .macos) {
        buildFatal("-Dstatic=true is unsupported on macOS (macOS does not support static libSystem)", .{});
    }
    const configuration = artifact.resolve(.{
        .tier = tier,
        .pgo = pgo,
    }, host_cpu) catch |err| buildConfigurationError(b, err, tier);
    const target = b.resolveTargetQuery(artifact.targetQueryFor(
        configuration.tier,
        host_cpu.arch,
        host_os,
        static_crt,
    ));
    const optimize = b.option(
        std.lang.Optimize,
        "optimize",
        "Prioritize performance, safety, or binary size (default: ReleaseFast)",
    ) orelse .fast;
    if (configuration.pgo and optimize != .fast) {
        buildFatal("-Dpgo requires -Doptimize=ReleaseFast", .{});
    }
    if (configuration.tier == .universal) {
        if (optimize != .fast) {
            buildFatal("-Dtier=universal requires -Doptimize=ReleaseFast", .{});
        }
        if (host_os != .windows and host_os != .linux) {
            buildFatal("-Dtier=universal is supported on x86-64 Windows and Linux only", .{});
        }
        if (pgo_profile.len != 0 or pgo_profile_out.len != 0) {
            buildFatal("-Dpgo-profile and -Dpgo-profile-out are single-tier options; omit them with -Dtier=universal", .{});
        }
        if (profile_symbols) {
            buildFatal("-Dprofile-symbols=true is for single-tier builds; omit it with -Dtier=universal", .{});
        }
    }
    const version = b.option([]const u8, "version", "Set the Manta version") orelse project_version.current;
    _ = std.SemanticVersion.parse(version) catch
        buildFatal("Manta versions must use MAJOR.MINOR.PATCH semantic version syntax; found '{s}'", .{version});
    const git_revision = if (project_version.isDev(version)) detectGitRevision(b) else null;
    const uci_version = project_version.uciIdentity(b.allocator, version, git_revision) catch |err|
        buildFatal("cannot format UCI identity: {s}", .{@errorName(err)});
    const artifact_name = artifact.artifactName(
        b.allocator,
        uci_version,
        target.result.os.tag,
        target.result.cpu.arch,
        configuration,
        optimize,
        tune,
        profile_symbols,
    ) catch |err| buildFatal("cannot name build artifact: {s}", .{@errorName(err)});
    const build_info = artifact.buildInfo(b.allocator, configuration, optimize, tune, profile_symbols) catch |err|
        buildFatal("cannot format build info: {s}", .{@errorName(err)});
    const transcript_build_info = artifact.buildInfo(b.allocator, configuration, optimize, false, false) catch |err|
        buildFatal("cannot format transcript build info: {s}", .{@errorName(err)});

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", uci_version);
    build_options.addOption([]const u8, "build_info", build_info);
    build_options.addOption(bool, "transcript_hooks", false);
    const search_build_options = b.addOptions();
    search_build_options.addOption(bool, "tune", tune);
    search_build_options.addOption(bool, "board_trace", false);
    const search_build_options_module = search_build_options.createModule();
    const eval_build_options = b.addOptions();
    eval_build_options.addOption(bool, "eval_rebuild", eval_rebuild);
    const eval_build_options_module = eval_build_options.createModule();
    const traced_search_build_options = b.addOptions();
    traced_search_build_options.addOption(bool, "tune", tune);
    traced_search_build_options.addOption(bool, "board_trace", true);
    const traced_search_build_options_module = traced_search_build_options.createModule();
    const tier_options = b.addOptions();
    tier_options.addOption(bool, "use_pext", configuration.use_pext);
    const tier_options_module = tier_options.createModule();
    const host_tier_options = b.addOptions();
    host_tier_options.addOption(bool, "use_pext", artifact.hostHasFastPext(host_cpu));
    const host_tier_options_module = host_tier_options.createModule();
    const omit_frame_pointer: ?bool = if (optimize == .fast and
        target.result.cpu.arch == .x86_64) true else null;

    const manta = b.addModule("manta", .{
        .root_source_file = b.path("src/manta.zig"),
        .target = target,
        .optimize = optimize,
        .omit_frame_pointer = omit_frame_pointer,
        .imports = &.{
            .{ .name = "search_build_options", .module = search_build_options_module },
            .{ .name = "eval_build_options", .module = eval_build_options_module },
            .{ .name = "tier_options", .module = tier_options_module },
        },
    });

    attachFathom(b, manta);

    const executable = b.addExecutable(.{
        .name = "manta",
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{
                .{ .name = "manta", .module = manta },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
        }),
    });

    // ReleaseFast binaries use unoptimized whole-program Zig LLVM bitcode
    // (`--verbose-llvm-bc`) compiled with `-mllvm -align-all-functions=6`
    // (64-byte function alignment) via `zig cc` (plain) or `clang` (`-Dpgo=true`).
    // Non-ReleaseFast builds install `executable` directly for fast iteration.
    const bin_name = if (target.result.os.tag == .windows) "manta.exe" else "manta";
    const final_bin: std.Build.LazyPath = if (optimize == .fast and configuration.tier == .universal)
        buildUniversalReleaseFast(
            b,
            target.result,
            configuration,
            static_crt,
            uci_version,
            optimize,
            tune,
            search_build_options,
            eval_build_options,
            bin_name,
            pgo_depth,
            python_exe,
        )
    else if (optimize == .fast)
        buildAlignedReleaseFast(
            b,
            target.result,
            configuration,
            static_crt,
            omit_frame_pointer orelse false,
            profile_symbols,
            build_options,
            search_build_options,
            eval_build_options,
            tier_options,
            bin_name,
            pgo_depth,
            pgo_profile,
            pgo_profile_out,
            python_exe,
        )
    else
        executable.getEmittedBin();

    const install_bin = b.addInstallBinFile(final_bin, bin_name);
    b.getInstallStep().dependOn(&install_bin.step);
    if (target.result.os.tag == .windows and optimize == .fast and
        configuration.tier != .universal and profile_symbols)
    {
        // When `-Dprofile-symbols=true` is requested, install the sibling
        // `manta.pdb` into `zig-out/bin/` (never `zig-out/dist/`) for
        // user-mode symbolization via `tools/profile.py`.
        const install_pdb = b.addInstallBinFile(final_bin.dirname().path(b, "manta.pdb"), "manta.pdb");
        install_pdb.step.dependOn(&install_bin.step);
        b.getInstallStep().dependOn(&install_pdb.step);
    }
    const install_dist = b.addInstallFile(
        final_bin,
        b.fmt("dist/{s}", .{artifact_name}),
    );
    b.getInstallStep().dependOn(&install_dist.step);

    const dist_step = b.step("dist", "Build the canonically named Manta artifact");
    dist_step.dependOn(&install_dist.step);

    const run_command = std.Build.Step.Run.create(b, "run manta");
    run_command.addFileArg(final_bin);
    run_command.step.dependOn(b.getInstallStep());
    run_command.addPassthruArgs();

    const run_step = b.step("run", "Run Manta");
    run_step.dependOn(&run_command.step);

    // Syzygy tables are a large external asset kept out of the repository by
    // FILE-001, so the integration probes are opt-in. Without a path the tests
    // report skipped, which keeps CI and fresh clones green.
    const syzygy_path = b.option(
        []const u8,
        "syzygy-path",
        "Directory of Syzygy tablebase files; enables the opt-in probe tests",
    ) orelse "";
    const test_options = b.addOptions();
    test_options.addOption([]const u8, "syzygy_path", syzygy_path);

    const repository_tests = b.addTest(.{
        .name = "manta-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
                .{ .name = "test_options", .module = test_options.createModule() },
            },
        }),
    });
    const fuzz_tests = b.addTest(.{
        .name = "manta-chess-fuzz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/chess_fuzz.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const run_fuzz_tests = b.addRunArtifact(fuzz_tests);

    const chess_tests = b.addTest(.{
        .name = "chess-domain-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/chess/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "tier_options", .module = tier_options_module },
            },
        }),
    });
    // Tests embedded in the library module are not collected when `manta` is
    // imported as a dependency by tests/root.zig. Give the source facade its
    // own test root so search/type/score invariants execute in every mode.
    const library_test_module = b.createModule(.{
        .root_source_file = b.path("src/manta.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "search_build_options", .module = search_build_options_module },
            .{ .name = "eval_build_options", .module = eval_build_options_module },
            .{ .name = "tier_options", .module = tier_options_module },
        },
    });
    // This root re-parses the library facade instead of importing the `manta`
    // module, so it needs the probe layer attached independently.
    attachFathom(b, library_test_module);
    const library_tests = b.addTest(.{
        .name = "manta-domain-tests",
        .root_module = library_test_module,
    });
    const run_library_tests = b.addRunArtifact(library_tests);

    const uci_tests = b.addTest(.{
        .name = "uci-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/uci/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const run_uci_tests = b.addRunArtifact(uci_tests);

    const transcript_tests = b.addTest(.{
        .name = "uci-transcript-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/uci/transcript.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_transcript_tests = b.addRunArtifact(transcript_tests);

    const transcript_build_options = b.addOptions();
    transcript_build_options.addOption([]const u8, "version", uci_version);
    transcript_build_options.addOption([]const u8, "build_info", transcript_build_info);
    transcript_build_options.addOption(bool, "transcript_hooks", true);
    const transcript_build_options_module = transcript_build_options.createModule();

    const uci_runner = b.addExecutable(.{
        .name = "manta-uci-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/uci_runner.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "build_options", .module = transcript_build_options_module },
            },
        }),
    });
    const transcript_search_build_options = b.addOptions();
    transcript_search_build_options.addOption(bool, "tune", false);
    transcript_search_build_options.addOption(bool, "board_trace", false);
    const transcript_manta = b.addModule("manta-transcript", .{
        .root_source_file = b.path("src/manta.zig"),
        .target = target,
        .optimize = optimize,
        .omit_frame_pointer = omit_frame_pointer,
        .imports = &.{
            .{ .name = "search_build_options", .module = transcript_search_build_options.createModule() },
            .{ .name = "eval_build_options", .module = eval_build_options_module },
            .{ .name = "tier_options", .module = tier_options_module },
        },
    });
    attachFathom(b, transcript_manta);
    const transcript_engine = b.addExecutable(.{
        .name = "manta-transcript-fixture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = transcript_manta },
                .{ .name = "build_options", .module = transcript_build_options_module },
            },
        }),
    });
    const run_uci_runner = b.addRunArtifact(uci_runner);
    run_uci_runner.addArtifactArg2(transcript_engine, .{});
    run_uci_runner.setCwd(b.path("."));

    const uci_test_step = b.step("test-uci", "Run focused UCI unit and process transcript tests");
    uci_test_step.dependOn(&run_uci_tests.step);
    uci_test_step.dependOn(&run_transcript_tests.step);
    uci_test_step.dependOn(&run_uci_runner.step);

    const version_tests = b.addTest(.{
        .name = "build-version-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build_support/zig_version.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_version_tests = b.addRunArtifact(version_tests);
    // The reported project version has its own contract, and its file was in
    // no test root until 1.2.0: a stale assertion there went unnoticed.
    const project_version_tests = b.addTest(.{
        .name = "project-version-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build_support/version.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_project_version_tests = b.addRunArtifact(project_version_tests);

    const artifact_tests = b.addTest(.{
        .name = "build-artifact-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build_support/artifact.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_artifact_tests = b.addRunArtifact(artifact_tests);

    const dispatch_tests = b.addTest(.{
        .name = "universal-dispatch-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("universal/dispatch.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_dispatch_tests = b.addRunArtifact(dispatch_tests);

    const manta_host = b.createModule(.{
        .root_source_file = b.path("src/manta.zig"),
        .target = b.graph.host,
        .optimize = .fast,
        .imports = &.{
            .{ .name = "search_build_options", .module = search_build_options_module },
            .{ .name = "eval_build_options", .module = eval_build_options_module },
            .{ .name = "tier_options", .module = host_tier_options_module },
        },
    });
    const differential_perft = b.addExecutable(.{
        .name = "manta-differential-perft",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/differential_perft.zig"),
            .target = b.graph.host,
            .optimize = .fast,
            .imports = &.{.{ .name = "manta", .module = manta_host }},
        }),
    });
    const run_differential_perft = b.addRunArtifact(differential_perft);
    run_differential_perft.addPassthruArgs();
    const differential_step = b.step(
        "differential-perft",
        "Compare deterministic Manta divide maps with an external UCI oracle",
    );
    differential_step.dependOn(&run_differential_perft.step);

    const differential_tests = b.addTest(.{
        .name = "differential-perft-tool-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/differential_perft.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta_host }},
        }),
    });
    const board_bench = b.addExecutable(.{
        .name = "manta-board-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_bench.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const run_board_bench = b.addRunArtifact(board_bench);
    run_board_bench.addPassthruArgs();
    const board_bench_step = b.step(
        "board-bench",
        "Run the versioned board-operation benchmark",
    );
    board_bench_step.dependOn(&run_board_bench.step);
    const install_board_bench = b.addInstallArtifact(board_bench, .{});
    const board_bench_binary_step = b.step(
        "board-bench-bin",
        "Build and install the board benchmark without running it",
    );
    board_bench_binary_step.dependOn(&install_board_bench.step);

    const board_bench_tests = b.addTest(.{
        .name = "board-benchmark-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const board_micro = b.addExecutable(.{
        .name = "manta-board-micro",
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_micro.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const run_board_micro = b.addRunArtifact(board_micro);
    run_board_micro.addPassthruArgs();
    const board_micro_step = b.step(
        "board-micro",
        "Run the cross-engine-board-v3 microbenchmark",
    );
    board_micro_step.dependOn(&run_board_micro.step);
    const install_board_micro = b.addInstallArtifact(board_micro, .{});
    const board_micro_binary_step = b.step(
        "board-micro-bin",
        "Build and install the cross-engine-board-v3 microbenchmark without running it",
    );
    board_micro_binary_step.dependOn(&install_board_micro.step);

    const board_micro_tests = b.addTest(.{
        .name = "board-micro-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_micro.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const manta_traced = b.createModule(.{
        .root_source_file = b.path("src/manta.zig"),
        .target = target,
        .optimize = optimize,
        .omit_frame_pointer = omit_frame_pointer,
        .imports = &.{
            .{ .name = "search_build_options", .module = traced_search_build_options_module },
            .{ .name = "eval_build_options", .module = eval_build_options_module },
            .{ .name = "tier_options", .module = tier_options_module },
        },
    });
    attachFathom(b, manta_traced);
    const board_trace_record = b.addExecutable(.{
        .name = "manta-board-trace-record",
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_trace_record.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{.{ .name = "manta", .module = manta_traced }},
        }),
    });
    const install_board_trace_record = b.addInstallArtifact(board_trace_record, .{});
    const board_trace_record_step = b.step(
        "board-trace-record-bin",
        "Build and install the search board-operation trace recorder",
    );
    board_trace_record_step.dependOn(&install_board_trace_record.step);

    const board_replay = b.addExecutable(.{
        .name = "manta-board-replay",
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_replay.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const run_board_replay = b.addRunArtifact(board_replay);
    run_board_replay.addPassthruArgs();
    const board_replay_step = b.step(
        "board-replay",
        "Run the real-search board-operation replay benchmark",
    );
    board_replay_step.dependOn(&run_board_replay.step);
    const install_board_replay = b.addInstallArtifact(board_replay, .{});
    const board_replay_binary_step = b.step(
        "board-replay-bin",
        "Build and install the real-search board replay benchmark",
    );
    board_replay_binary_step.dependOn(&install_board_replay.step);

    const board_replay_tests = b.addTest(.{
        .name = "board-replay-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/board_replay.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const eval_bench = b.addExecutable(.{
        .name = "manta-hce-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/eval_bench.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const run_eval_bench = b.addRunArtifact(eval_bench);
    run_eval_bench.addPassthruArgs();
    const eval_bench_step = b.step(
        "eval-bench",
        "Run the versioned scalar HCE benchmark",
    );
    eval_bench_step.dependOn(&run_eval_bench.step);

    const eval_bench_tests = b.addTest(.{
        .name = "HCE-benchmark-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/eval_bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "manta", .module = manta }},
        }),
    });
    const search_observe = b.addExecutable(.{
        .name = "manta-search-observe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/search_observe.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const run_search_observe = b.addRunArtifact(search_observe);
    const search_observe_step = b.step(
        "search-observe",
        "Run the versioned deterministic search-observation suite",
    );
    search_observe_step.dependOn(&run_search_observe.step);

    const search_observe_tests = b.addTest(.{
        .name = "search-observation-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/search_observe.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    // Step-5.3.0 residual harness. Reference evaluations are frozen in the
    // cohort table rather than read at runtime, so the report stays
    // deterministic and reviewable without an external binary.
    const eval_residual = b.addExecutable(.{
        .name = "manta-eval-residual",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/eval_residual.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const run_eval_residual = b.addRunArtifact(eval_residual);
    const eval_residual_step = b.step(
        "eval-residual",
        "Run the versioned deterministic evaluation residual harness",
    );
    eval_residual_step.dependOn(&run_eval_residual.step);

    // Step-6.5.2 whole-tree attribution sweep. It shares the observer with
    // `search-observe` but sweeps depth and table size instead of freezing
    // them, so it is a separate artifact rather than a mode of the fixed suite.
    const search_attribution = b.addExecutable(.{
        .name = "manta-search-attribution",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/search_attribution.zig"),
            .target = target,
            .optimize = optimize,
            .omit_frame_pointer = omit_frame_pointer,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const run_search_attribution = b.addRunArtifact(search_attribution);
    run_search_attribution.addPassthruArgs();
    const search_attribution_step = b.step(
        "search-attribution",
        "Sweep the bench corpus and report whole-tree search attribution",
    );
    search_attribution_step.dependOn(&run_search_attribution.step);

    const search_attribution_tests = b.addTest(.{
        .name = "search-attribution-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/search_attribution.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });

    const eval_residual_tests = b.addTest(.{
        .name = "evaluation-residual-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/eval_residual.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const hce_fit_options = b.addOptions();
    hce_fit_options.addOption([]const u8, "parameter_source", @embedFile("src/eval/hce_params.zig"));
    const hce_fit = b.addExecutable(.{
        .name = "manta-hce-fit",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/hce_fit.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
                .{ .name = "hce_fit_options", .module = hce_fit_options.createModule() },
            },
        }),
    });
    const run_hce_fit = b.addRunArtifact(hce_fit);
    run_hce_fit.addPassthruArgs();
    const hce_fit_step = b.step("hce-fit-schema", "Verify and report the versioned HCE fitting schema");
    hce_fit_step.dependOn(&run_hce_fit.step);

    const hce_fit_tests = b.addTest(.{
        .name = "hce-fitting-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/hce_fit.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
                .{ .name = "hce_fit_options", .module = hce_fit_options.createModule() },
            },
        }),
    });
    const run_hce_fit_tests = b.addRunArtifact(hce_fit_tests);
    const hce_fit_test_step = b.step("hce-fit-test", "Run HCE fitting schema and feature conformance tests");
    hce_fit_test_step.dependOn(&run_hce_fit_tests.step);

    // Short edit-loop gate: executable unit/domain contracts and repository
    // policy, without the long qualification, fuzz, subprocess-transcript or
    // historical-tool suites owned by `test`.
    const test_fast_step = b.step("test-fast", "Run the fast developer test subset");
    test_fast_step.dependOn(&run_library_tests.step);
    test_fast_step.dependOn(&run_uci_tests.step);
    test_fast_step.dependOn(&run_version_tests.step);
    test_fast_step.dependOn(&run_project_version_tests.step);
    test_fast_step.dependOn(&run_artifact_tests.step);
    test_fast_step.dependOn(&run_dispatch_tests.step);

    const sf11_parity_tests = b.addTest(.{
        .name = "sf11-parity-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/sf11_parity.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "manta", .module = manta },
            },
        }),
    });
    const run_sf11_parity_tests = b.addRunArtifact(sf11_parity_tests);
    run_sf11_parity_tests.setCwd(b.path("."));
    const sf11_parity_step = b.step(
        "test-sf11-parity",
        "Run exact integer parity verification against tests/data/sf11_parity_v1.tsv",
    );
    sf11_parity_step.dependOn(&run_sf11_parity_tests.step);

    const check_step = b.step("check", "Compile Manta and all test roots");
    check_step.dependOn(&sf11_parity_tests.step);
    check_step.dependOn(&executable.step);
    check_step.dependOn(&repository_tests.step);
    check_step.dependOn(&fuzz_tests.step);
    check_step.dependOn(&chess_tests.step);
    check_step.dependOn(&library_tests.step);
    check_step.dependOn(&uci_tests.step);
    check_step.dependOn(&transcript_tests.step);
    check_step.dependOn(&uci_runner.step);
    check_step.dependOn(&version_tests.step);
    check_step.dependOn(&project_version_tests.step);
    check_step.dependOn(&artifact_tests.step);
    check_step.dependOn(&dispatch_tests.step);
    check_step.dependOn(&differential_perft.step);
    check_step.dependOn(&differential_tests.step);
    check_step.dependOn(&board_bench.step);
    check_step.dependOn(&board_bench_tests.step);
    check_step.dependOn(&board_micro.step);
    check_step.dependOn(&board_micro_tests.step);
    check_step.dependOn(&board_trace_record.step);
    check_step.dependOn(&board_replay.step);
    check_step.dependOn(&board_replay_tests.step);
    check_step.dependOn(&eval_bench.step);
    check_step.dependOn(&eval_bench_tests.step);
    check_step.dependOn(&search_observe.step);
    check_step.dependOn(&search_observe_tests.step);
    check_step.dependOn(&search_attribution.step);
    check_step.dependOn(&search_attribution_tests.step);
    check_step.dependOn(&eval_residual.step);
    check_step.dependOn(&eval_residual_tests.step);
    check_step.dependOn(&hce_fit.step);
    check_step.dependOn(&hce_fit_tests.step);
    check_step.dependOn(&transcript_engine.step);

    // Zig's test-runner protocol expects every child to respond within roughly
    // one minute. Launching all CPU-heavy qualification roots concurrently can
    // starve a healthy child past that bound. Compile through `check` in
    // parallel, then run the full-gate artifacts one at a time. Focused steps
    // keep their independent run artifacts and remain parallel-capable.
    const serial_test_artifacts = [_]*std.Build.Step.Compile{
        repository_tests,
        fuzz_tests,
        chess_tests,
        library_tests,
        uci_tests,
        transcript_tests,
        version_tests,
        project_version_tests,
        artifact_tests,
        dispatch_tests,
        differential_tests,
        board_bench_tests,
        board_micro_tests,
        board_replay_tests,
        eval_bench_tests,
        search_observe_tests,
        search_attribution_tests,
        eval_residual_tests,
        hce_fit_tests,
        sf11_parity_tests,
    };
    var prior_test_step: *std.Build.Step = check_step;
    for (serial_test_artifacts) |test_artifact| {
        const run_serial_test = b.addRunArtifact(test_artifact);
        if (test_artifact == sf11_parity_tests) run_serial_test.setCwd(b.path("."));
        run_serial_test.step.dependOn(prior_test_step);
        prior_test_step = &run_serial_test.step;
    }
    const run_serial_uci = b.addRunArtifact(uci_runner);
    run_serial_uci.addArtifactArg2(transcript_engine, .{});
    run_serial_uci.setCwd(b.path("."));
    run_serial_uci.step.dependOn(prior_test_step);

    const test_step = b.step("test", "Compile in parallel, then run all tests serially");
    test_step.dependOn(&run_serial_uci.step);

    const fuzz_step = b.step(
        "fuzz",
        "Run native chess fuzz entry points (use --fuzz=<iterations>)",
    );
    fuzz_step.dependOn(&run_fuzz_tests.step);

    const fmt_command = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "fmt",
        "--check",
        "--ast-check",
        "--exclude",
        "local",
        "--exclude",
        "zig-pkg",
        "--exclude",
        "tools/zlint/zig-pkg",
        ".",
    });
    fmt_command.setCwd(b.path("."));
    const fmt_step = b.step("fmt", "Check formatting and parse all Zig sources");
    fmt_step.dependOn(&fmt_command.step);

    const lint_step = b.step("lint", "Run Zig formatting and AST lint checks");
    lint_step.dependOn(fmt_step);
    // ZLint is suspended from lint: no ZLint release builds with Zig 0.17.1.
    // Its isolated package in tools/zlint stays pinned for re-enabling.

    const magic_module = b.createModule(.{
        .root_source_file = b.path("src/chess/generated/magics.zig"),
        .target = b.graph.host,
        .optimize = .fast,
    });
    const attack_generator = b.addExecutable(.{
        .name = "manta-generate-attacks",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/generate_attack_tables.zig"),
            .target = b.graph.host,
            .optimize = .fast,
            .imports = &.{.{ .name = "magics", .module = magic_module }},
        }),
    });
    const run_attack_generator = b.addRunArtifact(attack_generator);
    run_attack_generator.setCwd(b.path("."));
    const generate_attacks_step = b.step(
        "generate-attacks",
        "Regenerate checked embedded sliding-attack tables",
    );
    generate_attacks_step.dependOn(&run_attack_generator.step);

    const kpk_generator = b.addExecutable(.{
        .name = "manta-generate-kpk",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/generate_kpk.zig"),
            .target = b.graph.host,
            .optimize = .fast,
        }),
    });
    const run_kpk_generator = b.addRunArtifact(kpk_generator);
    run_kpk_generator.setCwd(b.path("."));
    const generate_kpk_step = b.step(
        "generate-kpk",
        "Regenerate the checked exact KPK win/draw bitbase",
    );
    generate_kpk_step.dependOn(&run_kpk_generator.step);
}

fn buildUniversalReleaseFast(
    b: *std.Build,
    target: std.Target,
    configuration: artifact.Configuration,
    static_crt: bool,
    uci_version: []const u8,
    optimize: std.lang.Optimize,
    tune: bool,
    search_build_options: *std.Build.Step.Options,
    eval_build_options: *std.Build.Step.Options,
    bin_name: []const u8,
    pgo_depth: u16,
    python_exe: []const u8,
) std.Build.LazyPath {
    const zig_target = artifact.zigTargetTriple(target.cpu.arch, target.os.tag, static_crt);
    const universal_tiers = [_]artifact.Tier{ .base, .sse42, .avx2, .pext };

    const driver = b.addSystemCommand(&.{ python_exe, "tools/universal_driver.py" });
    driver.addArgs(&.{
        "--zig",
        b.graph.zig_exe,
        "--dispatch",
        "universal/dispatch.zig",
        "--tier-memops",
        "universal/tier_memops.c",
        "--tbprobe",
        "third_party/fathom/tbprobe.c",
        "--syzygy-abi",
        "src/engine/syzygy_abi.c",
        "--fathom-inc",
        "third_party/fathom",
        "--os",
        @tagName(target.os.tag),
        "--train-depth",
        b.fmt("{d}", .{pgo_depth}),
    });
    if (zig_target) |triple| driver.addArgs(&.{ "--zig-target", triple });
    if (static_crt) driver.addArg("--static");
    if (configuration.pgo) driver.addArg("--pgo");

    for (universal_tiers) |sub_tier| {
        const sub_cfg = artifact.Configuration{
            .tier = sub_tier,
            .use_pext = sub_tier == .pext,
            .pgo = configuration.pgo,
        };
        const sub_build_info = artifact.buildInfo(b.allocator, sub_cfg, optimize, tune, false) catch |err|
            buildFatal("cannot format tier build info: {s}", .{@errorName(err)});
        const sub_build_options = b.addOptions();
        sub_build_options.addOption([]const u8, "version", uci_version);
        sub_build_options.addOption([]const u8, "build_info", sub_build_info);
        sub_build_options.addOption(bool, "transcript_hooks", false);

        const sub_tier_options = b.addOptions();
        sub_tier_options.addOption(bool, "use_pext", sub_cfg.use_pext);

        const zig_cpu = artifact.zigCpuName(sub_tier);
        const mcpu_arg = b.fmt("-mcpu={s}", .{zig_cpu});
        const emit_bc = b.addSystemCommand(&.{
            b.graph.zig_exe,
            "build-obj",
            "-OReleaseFast",
            "-fllvm",
            "-fno-emit-bin",
            "-lc",
            "-fstrip",
            mcpu_arg,
            "-fomit-frame-pointer",
        });
        if (zig_target) |triple| emit_bc.addArgs(&.{ "-target", triple });
        emit_bc.addArgs(&.{
            "-I",
            "third_party/fathom",
            "--dep",
            "manta",
            "--dep",
            "build_options",
            "-Mroot=src/main.zig",
            "--dep",
            "search_build_options",
            "--dep",
            "eval_build_options",
            "--dep",
            "tier_options",
            "-Mmanta=src/manta.zig",
        });
        emit_bc.addPrefixedFileArg("-Mbuild_options=", sub_build_options.getOutput());
        emit_bc.addPrefixedFileArg("-Msearch_build_options=", search_build_options.getOutput());
        emit_bc.addPrefixedFileArg("-Meval_build_options=", eval_build_options.getOutput());
        emit_bc.addPrefixedFileArg("-Mtier_options=", sub_tier_options.getOutput());
        const bc_file = emit_bc.addPrefixedOutputFileArg(
            "--verbose-llvm-bc=",
            b.fmt("manta_{s}_raw.bc", .{sub_tier.tag()}),
        );
        emit_bc.setCwd(b.path("."));
        emit_bc.has_side_effects = true;

        driver.addArg("--tier-bc");
        driver.addPrefixedFileArg(b.fmt("{s}=", .{sub_tier.tag()}), bc_file);
    }

    driver.addArg("--output");
    const out_bin = driver.addOutputFileArg(bin_name);
    driver.setCwd(b.path("."));
    return out_bin;
}

fn buildAlignedReleaseFast(
    b: *std.Build,
    target: std.Target,
    configuration: artifact.Configuration,
    static_crt: bool,
    omit_frame_pointer: bool,
    profile_symbols: bool,
    build_options: *std.Build.Step.Options,
    search_build_options: *std.Build.Step.Options,
    eval_build_options: *std.Build.Step.Options,
    tier_options: *std.Build.Step.Options,
    bin_name: []const u8,
    pgo_depth: u16,
    pgo_profile: []const u8,
    pgo_profile_out: []const u8,
    python_exe: []const u8,
) std.Build.LazyPath {
    const zig_cpu = artifact.zigCpuName(configuration.tier);
    const mcpu_arg = b.fmt("-mcpu={s}", .{zig_cpu});
    const zig_target = artifact.zigTargetTriple(target.cpu.arch, target.os.tag, static_crt);

    // Emit unoptimized whole-program Zig LLVM IR (`--verbose-llvm-bc`) rather
    // than post-opt `-femit-llvm-bc`: re-running `-O3` over already-optimized
    // bitcode can miscompile stdlib formatting, while unoptimized single-ZCU
    // bitcode lets LLVM run one clean whole-program `-O3` (+ PGO) pass with
    // 64-byte function alignment. Strip debug symbols by default so user/dist
    // binaries stay clean and emit no `.pdb`; keep them only when
    // `-Dprofile-symbols=true` is requested.
    const emit_bc = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "build-obj",
        "-OReleaseFast",
        "-fllvm",
        "-fno-emit-bin",
        "-lc",
        mcpu_arg,
    });
    if (!profile_symbols) emit_bc.addArg("-fstrip");
    if (zig_target) |triple| emit_bc.addArgs(&.{ "-target", triple });
    if (omit_frame_pointer) emit_bc.addArg("-fomit-frame-pointer");
    emit_bc.addArgs(&.{
        "-I",
        "third_party/fathom",
        "--dep",
        "manta",
        "--dep",
        "build_options",
        "-Mroot=src/main.zig",
        "--dep",
        "search_build_options",
        "--dep",
        "eval_build_options",
        "--dep",
        "tier_options",
        "-Mmanta=src/manta.zig",
    });
    emit_bc.addPrefixedFileArg("-Mbuild_options=", build_options.getOutput());
    emit_bc.addPrefixedFileArg("-Msearch_build_options=", search_build_options.getOutput());
    emit_bc.addPrefixedFileArg("-Meval_build_options=", eval_build_options.getOutput());
    emit_bc.addPrefixedFileArg("-Mtier_options=", tier_options.getOutput());
    const manta_bc = emit_bc.addPrefixedOutputFileArg("--verbose-llvm-bc=", "manta_raw.bc");
    emit_bc.setCwd(b.path("."));
    emit_bc.has_side_effects = true;

    if (configuration.pgo) {
        const pgo_cmd = b.addSystemCommand(&.{ python_exe, "tools/pgo_driver.py" });
        pgo_cmd.addArgs(&.{ "--zig", b.graph.zig_exe });
        pgo_cmd.addArg("--bc");
        pgo_cmd.addFileArg(manta_bc);
        pgo_cmd.addArgs(&.{
            "--tbprobe",
            "third_party/fathom/tbprobe.c",
            "--syzygy-abi",
            "src/engine/syzygy_abi.c",
            "--fathom-inc",
            "third_party/fathom",
            "--tier",
            configuration.tier.tag(),
            "--arch",
            @tagName(target.cpu.arch),
            "--os",
            @tagName(target.os.tag),
            "--train-depth",
            b.fmt("{d}", .{pgo_depth}),
        });
        if (zig_target) |triple| pgo_cmd.addArgs(&.{ "--zig-target", triple });
        if (static_crt) pgo_cmd.addArg("--static");
        if (pgo_profile.len != 0) {
            pgo_cmd.addArgs(&.{ "--profile-in", pgo_profile });
        }
        if (pgo_profile_out.len != 0) {
            pgo_cmd.addArgs(&.{ "--profile-out", pgo_profile_out });
        }
        pgo_cmd.addArg("--output");
        const pgo_bin = pgo_cmd.addOutputFileArg(bin_name);
        pgo_cmd.setCwd(b.path("."));
        return pgo_bin;
    }

    const compile_manta = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "cc",
        "-O3",
        mcpu_arg,
    });
    if (zig_target) |triple| compile_manta.addArgs(&.{ "-target", triple });
    if (omit_frame_pointer) compile_manta.addArg("-fomit-frame-pointer");
    compile_manta.addArgs(&.{
        "-mllvm",
        "-align-all-functions=6",
        "-Wno-override-module",
        "-c",
    });
    compile_manta.addFileArg(manta_bc);
    compile_manta.addArg("-o");
    const manta_obj = compile_manta.addOutputFileArg("manta.o");

    const compile_tbprobe = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "cc",
        "-O3",
        "-std=c11",
        mcpu_arg,
    });
    if (zig_target) |triple| compile_tbprobe.addArgs(&.{ "-target", triple });
    compile_tbprobe.addArgs(&.{
        "-mllvm",
        "-align-all-functions=6",
        "-I",
        "third_party/fathom",
        "-c",
        "third_party/fathom/tbprobe.c",
        "-o",
    });
    const tbprobe_obj = compile_tbprobe.addOutputFileArg("tbprobe.o");
    compile_tbprobe.setCwd(b.path("."));

    const compile_syzygy = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "cc",
        "-O3",
        "-std=c11",
        mcpu_arg,
    });
    if (zig_target) |triple| compile_syzygy.addArgs(&.{ "-target", triple });
    compile_syzygy.addArgs(&.{
        "-mllvm",
        "-align-all-functions=6",
        "-I",
        "third_party/fathom",
        "-c",
        "src/engine/syzygy_abi.c",
        "-o",
    });
    const syzygy_obj = compile_syzygy.addOutputFileArg("syzygy_abi.o");
    compile_syzygy.setCwd(b.path("."));

    const link_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "cc", mcpu_arg });
    if (zig_target) |triple| link_cmd.addArgs(&.{ "-target", triple });
    if (target.os.tag == .linux and static_crt) link_cmd.addArg("-static");
    link_cmd.addFileArg(manta_obj);
    link_cmd.addFileArg(tbprobe_obj);
    link_cmd.addFileArg(syzygy_obj);
    if (target.os.tag == .linux) {
        link_cmd.addArgs(&.{ "-lpthread", "-lm" });
    }
    link_cmd.addArg("-o");
    return link_cmd.addOutputFileArg(bin_name);
}

fn buildConfigurationError(_: *std.Build, err: artifact.ResolveError, tier: []const u8) noreturn {
    switch (err) {
        error.UnknownTier => buildFatal(
            "unknown tier '{s}'; use auto, base, sse42, avx2, pext, avx512, universal, native or arm64",
            .{tier},
        ),
        error.UnsupportedArchitecture => buildFatal("Manta currently supports only x86-64 and ARM64", .{}),
        error.TierTargetMismatch => buildFatal("tier '{s}' does not match this host architecture", .{tier}),
    }
}

fn detectGitRevision(b: *std.Build) ?project_version.GitRevision {
    b.graph.poisonCache();
    const cwd: std.process.Child.Cwd = .{ .dir = b.root.root_dir.handle };
    const head_out = switch (b.runFallible(&.{ "git", "show", "-s", "--format=%ct %H", "HEAD" }, .{
        .stderr_behavior = .ignore,
        .cwd = cwd,
    })) {
        .success => |out| out,
        else => return null,
    };
    const parsed = project_version.parseGitHead(head_out) orelse return null;
    const status_out = switch (b.runFallible(&.{ "git", "status", "--porcelain" }, .{
        .stderr_behavior = .ignore,
        .cwd = cwd,
    })) {
        .success => |out| out,
        else => return null,
    };
    const sha_copy = b.allocator.dupe(u8, &parsed.sha8) catch @panic("OOM");
    const dirty = std.mem.trim(u8, status_out, " \t\r\n").len != 0;
    return .{
        .commit_timestamp = parsed.timestamp,
        .sha = sha_copy,
        .dirty = dirty,
    };
}

fn buildFatal(comptime format: []const u8, args: anytype) noreturn {
    std.log.err(format, args);
    std.process.exit(1);
}

/// Attaches the vendored Fathom Syzygy probe layer to one module.
///
/// Fathom (MIT) supplies only the probe and file-format layer; its exact
/// upstream revision and per-file SHA-256 values are pinned in
/// `config/fathom-vendor.json` and never move silently. The typed WDL/DTZ
/// contract, score conversion, rule-50 policy, root filtering and interior
/// search policy remain original Manta Zig.
///
/// This is the single authorized third-party source exception, and therefore
/// the only reason Manta links libc. A libc-free Linux artifact is no longer
/// a packaging candidate.
///
/// Upstream compiles exactly one translation unit: `tbprobe.c` textually
/// includes `tbchess.c`, so listing the latter here would compile it a second
/// time standalone and fail on its missing prelude.
fn attachFathom(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true;
    module.addIncludePath(b.path("third_party/fathom"));
    module.addCSourceFiles(.{
        .root = b.path("third_party/fathom"),
        .files = &.{"tbprobe.c"},
        .flags = &.{"-std=c11"},
    });
    module.addCSourceFile(.{
        .file = b.path("src/engine/syzygy_abi.c"),
        .flags = &.{"-std=c11"},
    });
}
