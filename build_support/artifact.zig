const std = @import("std");

pub const Tier = enum {
    auto,
    base,
    sse42,
    avx2,
    pext,
    avx512,
    universal,
    native,
    arm64,

    pub fn parse(text: []const u8) error{UnknownTier}!Tier {
        if (std.mem.eql(u8, text, "auto")) return .auto;
        if (std.mem.eql(u8, text, "base")) return .base;
        if (std.mem.eql(u8, text, "sse42")) return .sse42;
        if (std.mem.eql(u8, text, "avx2")) return .avx2;
        if (std.mem.eql(u8, text, "pext")) return .pext;
        if (std.mem.eql(u8, text, "avx512")) return .avx512;
        if (std.mem.eql(u8, text, "universal")) return .universal;
        if (std.mem.eql(u8, text, "native")) return .native;
        if (std.mem.eql(u8, text, "arm64")) return .arm64;
        return error.UnknownTier;
    }

    pub fn tag(self: Tier) []const u8 {
        return switch (self) {
            .auto => "auto",
            .base => "base",
            .sse42 => "sse42",
            .avx2 => "avx2",
            .pext => "pext",
            .avx512 => "avx512",
            .universal => "universal",
            .native => "native",
            .arm64 => "arm64",
        };
    }

    /// True for concrete x86-64 portable tiers (excluding `auto`, `universal`, and `native`).
    pub fn isX86Portable(self: Tier) bool {
        return switch (self) {
            .base, .sse42, .avx2, .pext, .avx512 => true,
            .auto, .universal, .native, .arm64 => false,
        };
    }
};

pub const Request = struct {
    tier: []const u8 = "auto",
    pgo: bool = false,
};

pub const Configuration = struct {
    tier: Tier,
    use_pext: bool,
    pgo: bool,
};

pub const ResolveError = error{
    UnknownTier,
    UnsupportedArchitecture,
    TierTargetMismatch,
};

/// AMD Family 15h (Bulldozer/Excavator: `bdver*`) and Family 17h (Zen 1 / Zen 2:
/// `znver1`, `znver2`) implement BMI2 `pext`/`pdep` in slow microcode (~18 cycles),
/// where scalar magic multiplication on `avx2` (`x86_64_v3` minus PEXT) is faster.
/// Zen 3 (`znver3`) and newer implement fast hardware PEXT.
pub fn isSlowPextModel(model_name: []const u8) bool {
    return std.mem.eql(u8, model_name, "znver1") or
        std.mem.eql(u8, model_name, "znver2") or
        std.mem.startsWith(u8, model_name, "bdver");
}

/// True when the host CPU supports fast hardware BMI2 PEXT.
pub fn hostHasFastPext(host_cpu: std.Target.Cpu) bool {
    if (host_cpu.arch != .x86_64) return false;
    return std.Target.x86.featureSetHas(host_cpu.features, .bmi2) and
        !isSlowPextModel(host_cpu.model.name);
}

/// Select the host's best portable tier without ever choosing `native`.
/// On x86-64, auto-selection targets the four HCE portable tiers (`pext`,
/// `avx2`, `sse42`, `base`); `avx512` and `native` remain explicit opt-ins.
pub fn detectBestPortableTier(host_cpu: std.Target.Cpu) error{UnsupportedArchitecture}!Tier {
    return switch (host_cpu.arch) {
        .aarch64 => .arm64,
        .x86_64 => blk: {
            const x86 = std.Target.x86;
            const has_v3 = x86.featureSetHasAll(host_cpu.features, .{
                .avx2,
                .bmi,
                .bmi2,
                .fma,
                .f16c,
                .lzcnt,
                .movbe,
                .popcnt,
                .sse4_2,
            });
            if (has_v3) {
                break :blk if (isSlowPextModel(host_cpu.model.name)) .avx2 else .pext;
            }
            const has_v2 = x86.featureSetHasAll(host_cpu.features, .{
                .sse4_2,
                .popcnt,
                .cx16,
                .sahf,
            });
            if (has_v2) break :blk .sse42;
            break :blk .base;
        },
        else => error.UnsupportedArchitecture,
    };
}

/// Resolve user-facing build tier policy independently of compiler target
/// creation. Default (`auto`) selects the host's best portable tier rather than
/// `-mcpu=native`.
pub fn resolve(request: Request, host_cpu: std.Target.Cpu) ResolveError!Configuration {
    if (host_cpu.arch != .x86_64 and host_cpu.arch != .aarch64) {
        return error.UnsupportedArchitecture;
    }

    const requested = Tier.parse(request.tier) catch return error.UnknownTier;
    const tier: Tier = switch (requested) {
        .auto => try detectBestPortableTier(host_cpu),
        .base, .sse42, .avx2, .pext, .avx512, .universal => if (host_cpu.arch == .x86_64)
            requested
        else
            return error.TierTargetMismatch,
        .arm64 => if (host_cpu.arch == .aarch64)
            .arm64
        else
            return error.TierTargetMismatch,
        .native => .native,
    };

    const use_pext = switch (tier) {
        .pext, .avx512 => true,
        .base, .sse42, .avx2, .universal, .arm64 => false,
        .native => hostHasFastPext(host_cpu),
        .auto => unreachable,
    };

    return .{
        .tier = tier,
        .use_pext = use_pext,
        .pgo = request.pgo,
    };
}

/// CPU name accepted by `zig build-obj -mcpu=...` and `zig cc -mcpu=...`.
pub fn zigCpuName(tier: Tier) []const u8 {
    return switch (tier) {
        .base, .universal => "x86_64",
        .sse42 => "x86_64_v2",
        .avx2, .pext => "x86_64_v3",
        .avx512 => "x86_64_v4",
        .arm64 => "baseline",
        .native => "native",
        .auto => unreachable,
    };
}

/// Compiler target query for a resolved build tier.
/// Portable tiers name explicit CPU models so artifacts never inherit the build
/// host's microarchitecture. Only explicit `-Dtier=native` uses `.native`.
pub fn targetQuery(tier: Tier, arch: std.Target.Cpu.Arch) std.Target.Query {
    return switch (tier) {
        .base, .universal => .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64 } },
        .sse42 => .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v2 } },
        .avx2, .pext => .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 } },
        .avx512 => .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v4 } },
        .arm64 => .{ .cpu_model = .baseline },
        .native => .{ .cpu_model = .native },
        .auto => if (arch == .x86_64)
            .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v2 } }
        else
            .{ .cpu_model = .baseline },
    };
}

/// Compiler target query for a resolved build tier, host OS, and static CRT mode.
/// - On Linux with `static_crt`, targets musl so `zig cc -static` emits a fully
///   static ELF with no `PT_INTERP` / glibc dependency.
/// - On macOS, pins deployment target `11.0` (first Apple Silicon release) so
///   `minos` stays deterministic regardless of runner macOS version.
pub fn targetQueryFor(
    tier: Tier,
    arch: std.Target.Cpu.Arch,
    os: std.Target.Os.Tag,
    static_crt: bool,
) std.Target.Query {
    var query = targetQuery(tier, arch);
    if (os == .linux and static_crt) {
        query.abi = .musl;
    }
    if (os == .macos) {
        query.os_version_min = .{ .semver = .{ .major = 11, .minor = 0, .patch = 0 } };
    }
    return query;
}

/// Explicit `-target` triple for `zig build-obj` / `zig cc` when static Linux
/// musl or pinned macOS deployment target is required; null means host default.
pub fn zigTargetTriple(
    arch: std.Target.Cpu.Arch,
    os: std.Target.Os.Tag,
    static_crt: bool,
) ?[]const u8 {
    if (os == .linux and static_crt) {
        return switch (arch) {
            .x86_64 => "x86_64-linux-musl",
            .aarch64 => "aarch64-linux-musl",
            else => null,
        };
    }
    if (os == .macos) {
        return switch (arch) {
            .aarch64 => "aarch64-macos.11.0",
            .x86_64 => "x86_64-macos.11.0",
            else => null,
        };
    }
    return null;
}

pub const NameError = error{
    InvalidVersion,
    UnsupportedOperatingSystem,
    UnsupportedArchitecture,
};

pub fn artifactName(
    allocator: std.mem.Allocator,
    identity: []const u8,
    os: std.Target.Os.Tag,
    arch: std.Target.Cpu.Arch,
    configuration: Configuration,
    optimize: std.lang.Optimize,
    tune: bool,
    profile_symbols: bool,
) (NameError || std.mem.Allocator.Error)![]u8 {
    if (!validVersion(identity)) return error.InvalidVersion;

    const os_tag = switch (os) {
        .windows => "windows",
        .linux => "linux",
        .macos => "macos",
        else => return error.UnsupportedOperatingSystem,
    };
    const arch_tag = switch (arch) {
        .x86_64 => "x64",
        .aarch64 => "arm64",
        else => return error.UnsupportedArchitecture,
    };
    const tier_suffix = switch (arch) {
        .x86_64 => switch (configuration.tier) {
            .base => "-base",
            .sse42 => "-sse42",
            .avx2 => "-avx2",
            .pext => "-pext",
            .avx512 => "-avx512",
            .native => "-native",
            .universal => "",
            .auto, .arm64 => return error.UnsupportedArchitecture,
        },
        .aarch64 => switch (configuration.tier) {
            .arm64 => "",
            .native => "-native",
            else => return error.UnsupportedArchitecture,
        },
        else => return error.UnsupportedArchitecture,
    };

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "manta-");
    try out.appendSlice(allocator, identity);
    try out.append(allocator, '-');
    try out.appendSlice(allocator, os_tag);
    try out.append(allocator, '-');
    try out.appendSlice(allocator, arch_tag);
    try out.appendSlice(allocator, tier_suffix);
    if (tune) try out.appendSlice(allocator, "-tune");
    if (profile_symbols) try out.appendSlice(allocator, "-profile");
    switch (optimize) {
        .fast => if (!configuration.pgo) try out.appendSlice(allocator, "-nopgo"),
        .debug => try out.appendSlice(allocator, "-debug"),
        .safe => try out.appendSlice(allocator, "-release-safe"),
        .small => try out.appendSlice(allocator, "-release-small"),
    }
    if (os == .windows) try out.appendSlice(allocator, ".exe");
    return out.toOwnedSlice(allocator);
}

/// Format the startup-banner details (`<tier>, <kinds>`).
/// This string appears on the startup banner and never in UCI `id name`.
pub fn buildInfo(
    allocator: std.mem.Allocator,
    configuration: Configuration,
    optimize: std.lang.Optimize,
    tune: bool,
    profile_symbols: bool,
) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, configuration.tier.tag());
    try out.appendSlice(allocator, ", ");
    try out.appendSlice(allocator, switch (optimize) {
        .fast => "release",
        .debug => "debug",
        .safe => "release-safe",
        .small => "release-small",
    });
    if (configuration.pgo) try out.appendSlice(allocator, ", pgo");
    if (tune) try out.appendSlice(allocator, ", tune");
    if (profile_symbols) try out.appendSlice(allocator, ", profile");

    return out.toOwnedSlice(allocator);
}

fn validVersion(version: []const u8) bool {
    if (version.len == 0) return false;
    for (version) |character| {
        if (std.ascii.isAlphanumeric(character)) continue;
        if (character == '.' or character == '-' or character == '+') continue;
        return false;
    }
    return true;
}

fn syntheticX86Cpu(model: *const std.Target.Cpu.Model) std.Target.Cpu {
    return model.toCpu(.x86_64);
}

fn syntheticArm64Cpu() std.Target.Cpu {
    return std.Target.aarch64.cpu.generic.toCpu(.aarch64);
}

test "auto selects host best portable tier and never native" {
    const x86 = std.Target.x86.cpu;

    const base_cfg = try resolve(.{}, syntheticX86Cpu(&x86.x86_64));
    try std.testing.expectEqual(Tier.base, base_cfg.tier);
    try std.testing.expect(!base_cfg.use_pext);

    const sse42_cfg = try resolve(.{}, syntheticX86Cpu(&x86.x86_64_v2));
    try std.testing.expectEqual(Tier.sse42, sse42_cfg.tier);
    try std.testing.expect(!sse42_cfg.use_pext);

    const zen1_cfg = try resolve(.{}, syntheticX86Cpu(&x86.znver1));
    try std.testing.expectEqual(Tier.avx2, zen1_cfg.tier);
    try std.testing.expect(!zen1_cfg.use_pext);

    const zen2_cfg = try resolve(.{}, syntheticX86Cpu(&x86.znver2));
    try std.testing.expectEqual(Tier.avx2, zen2_cfg.tier);
    try std.testing.expect(!zen2_cfg.use_pext);

    const excavator_cfg = try resolve(.{}, syntheticX86Cpu(&x86.bdver4));
    try std.testing.expectEqual(Tier.avx2, excavator_cfg.tier);
    try std.testing.expect(!excavator_cfg.use_pext);

    const zen3_cfg = try resolve(.{}, syntheticX86Cpu(&x86.znver3));
    try std.testing.expectEqual(Tier.pext, zen3_cfg.tier);
    try std.testing.expect(zen3_cfg.use_pext);

    const zen4_cfg = try resolve(.{}, syntheticX86Cpu(&x86.znver4));
    try std.testing.expectEqual(Tier.pext, zen4_cfg.tier);
    try std.testing.expect(zen4_cfg.use_pext);

    const haswell_cfg = try resolve(.{}, syntheticX86Cpu(&x86.haswell));
    try std.testing.expectEqual(Tier.pext, haswell_cfg.tier);
    try std.testing.expect(haswell_cfg.use_pext);

    const arm_cfg = try resolve(.{}, syntheticArm64Cpu());
    try std.testing.expectEqual(Tier.arm64, arm_cfg.tier);
    try std.testing.expect(!arm_cfg.use_pext);
}

test "explicit tiers enforce ISA boundaries and slow-PEXT native guard" {
    const x86 = std.Target.x86;
    const zen2 = syntheticX86Cpu(&x86.cpu.znver2);
    const zen3 = syntheticX86Cpu(&x86.cpu.znver3);

    const avx2_cfg = try resolve(.{ .tier = "avx2" }, zen3);
    try std.testing.expectEqual(Tier.avx2, avx2_cfg.tier);
    try std.testing.expect(!avx2_cfg.use_pext);

    const pext_cfg = try resolve(.{ .tier = "pext" }, zen2);
    try std.testing.expectEqual(Tier.pext, pext_cfg.tier);
    try std.testing.expect(pext_cfg.use_pext);

    const avx512_cfg = try resolve(.{ .tier = "avx512" }, zen3);
    try std.testing.expectEqual(Tier.avx512, avx512_cfg.tier);
    try std.testing.expect(avx512_cfg.use_pext);

    // Explicit native still avoids slow microcoded PEXT on Zen 1/2 and Excavator.
    const native_zen2 = try resolve(.{ .tier = "native" }, zen2);
    try std.testing.expectEqual(Tier.native, native_zen2.tier);
    try std.testing.expect(!native_zen2.use_pext);

    const native_zen3 = try resolve(.{ .tier = "native" }, zen3);
    try std.testing.expectEqual(Tier.native, native_zen3.tier);
    try std.testing.expect(native_zen3.use_pext);
}

test "portable tier queries never inherit host CPU and match exact ISA floors" {
    const x86 = std.Target.x86;

    inline for (.{ Tier.base, Tier.sse42, Tier.avx2, Tier.pext, Tier.avx512 }) |tier| {
        try std.testing.expect(!targetQuery(tier, .x86_64).isNativeCpu());
    }
    try std.testing.expect(!targetQuery(.arm64, .aarch64).isNativeCpu());
    try std.testing.expect(targetQuery(.native, .x86_64).isNativeCpu());
    try std.testing.expect(targetQuery(.native, .aarch64).isNativeCpu());

    const base_features = targetQuery(.base, .x86_64).cpu_model.explicit.toCpu(.x86_64).features;
    try std.testing.expect(x86.featureSetHas(base_features, .sse2));
    try std.testing.expect(!x86.featureSetHasAny(base_features, .{ .popcnt, .sse4_2, .avx, .avx2, .bmi2 }));

    const sse42_features = targetQuery(.sse42, .x86_64).cpu_model.explicit.toCpu(.x86_64).features;
    try std.testing.expect(x86.featureSetHasAll(sse42_features, .{ .popcnt, .sse4_2 }));
    try std.testing.expect(!x86.featureSetHasAny(sse42_features, .{ .avx, .avx2, .bmi2 }));

    const avx2_features = targetQuery(.avx2, .x86_64).cpu_model.explicit.toCpu(.x86_64).features;
    try std.testing.expect(x86.featureSetHasAll(avx2_features, .{ .avx2, .bmi, .bmi2 }));
    try std.testing.expect(!x86.featureSetHasAny(avx2_features, .{ .avx512f, .avx512bw }));

    const avx512_features = targetQuery(.avx512, .x86_64).cpu_model.explicit.toCpu(.x86_64).features;
    try std.testing.expect(x86.featureSetHasAll(avx512_features, .{ .avx512f, .avx512bw, .avx512vl, .bmi2 }));

    try std.testing.expect(targetQuery(.arm64, .aarch64).cpu_model == .baseline);

    const linux_static = targetQueryFor(.sse42, .x86_64, .linux, true);
    try std.testing.expectEqual(@as(?std.Target.Abi, .musl), linux_static.abi);
    try std.testing.expectEqualStrings("x86_64-linux-musl", zigTargetTriple(.x86_64, .linux, true).?);
    try std.testing.expectEqualStrings("aarch64-linux-musl", zigTargetTriple(.aarch64, .linux, true).?);
    try std.testing.expect(zigTargetTriple(.x86_64, .linux, false) == null);
    try std.testing.expect(zigTargetTriple(.x86_64, .windows, true) == null);

    const mac_q = targetQueryFor(.arm64, .aarch64, .macos, false);
    try std.testing.expectEqual(@as(u32, 11), mac_q.os_version_min.?.semver.major);
    try std.testing.expectEqual(@as(u32, 0), mac_q.os_version_min.?.semver.minor);
    try std.testing.expectEqualStrings("aarch64-macos.11.0", zigTargetTriple(.aarch64, .macos, false).?);
}

test "build policy rejects 32-bit architectures, unknown tiers, and cross-arch tiers" {
    const x86_32 = std.Target.Cpu{
        .arch = .x86,
        .model = &std.Target.x86.cpu.pentium4,
        .features = std.Target.x86.cpu.pentium4.features,
    };
    try std.testing.expectError(error.UnsupportedArchitecture, resolve(.{}, x86_32));

    const host_x64 = syntheticX86Cpu(&std.Target.x86.cpu.znver3);
    const host_arm = syntheticArm64Cpu();

    try std.testing.expectError(error.TierTargetMismatch, resolve(.{ .tier = "arm64" }, host_x64));
    try std.testing.expectError(error.TierTargetMismatch, resolve(.{ .tier = "pext" }, host_arm));
    try std.testing.expectError(error.TierTargetMismatch, resolve(.{ .tier = "avx2" }, host_arm));
    try std.testing.expectError(error.TierTargetMismatch, resolve(.{ .tier = "universal" }, host_arm));
    try std.testing.expectError(error.UnknownTier, resolve(.{ .tier = "fastest" }, host_x64));

    const univ_cfg = try resolve(.{ .tier = "universal", .pgo = true }, host_x64);
    try std.testing.expectEqual(Tier.universal, univ_cfg.tier);
    try std.testing.expect(!univ_cfg.use_pext);
    try std.testing.expect(univ_cfg.pgo);
    try std.testing.expectEqualStrings("x86_64", zigCpuName(.universal));

    const pgo_cfg = try resolve(.{ .tier = "pext", .pgo = true }, host_x64);
    try std.testing.expectEqual(Tier.pext, pgo_cfg.tier);
    try std.testing.expect(pgo_cfg.use_pext);
    try std.testing.expect(pgo_cfg.pgo);
    try std.testing.expectEqualStrings("x86_64_v3", zigCpuName(pgo_cfg.tier));
    try std.testing.expectEqualStrings("baseline", zigCpuName(.arm64));
}

test "artifact names match Basilisk convention for release, dev, tier, and kinds" {
    const sse42_nopgo = try artifactName(
        std.testing.allocator,
        "1.3.0",
        .windows,
        .x86_64,
        .{ .tier = .sse42, .use_pext = false, .pgo = false },
        .fast,
        false,
        false,
    );
    defer std.testing.allocator.free(sse42_nopgo);
    try std.testing.expectEqualStrings("manta-1.3.0-windows-x64-sse42-nopgo.exe", sse42_nopgo);

    const dev_pext_pgo = try artifactName(
        std.testing.allocator,
        "dev-20261206-8544f13f",
        .windows,
        .x86_64,
        .{ .tier = .pext, .use_pext = true, .pgo = true },
        .fast,
        false,
        false,
    );
    defer std.testing.allocator.free(dev_pext_pgo);
    try std.testing.expectEqualStrings("manta-dev-20261206-8544f13f-windows-x64-pext.exe", dev_pext_pgo);

    const dev_dirty_profile = try artifactName(
        std.testing.allocator,
        "dev-20261206-m-8544f13f",
        .windows,
        .x86_64,
        .{ .tier = .native, .use_pext = true, .pgo = false },
        .fast,
        true,
        true,
    );
    defer std.testing.allocator.free(dev_dirty_profile);
    try std.testing.expectEqualStrings(
        "manta-dev-20261206-m-8544f13f-windows-x64-native-tune-profile-nopgo.exe",
        dev_dirty_profile,
    );

    const univ_pgo = try artifactName(
        std.testing.allocator,
        "1.3.0",
        .linux,
        .x86_64,
        .{ .tier = .universal, .use_pext = false, .pgo = true },
        .fast,
        false,
        false,
    );
    defer std.testing.allocator.free(univ_pgo);
    try std.testing.expectEqualStrings("manta-1.3.0-linux-x64", univ_pgo);

    const univ_nopgo = try artifactName(
        std.testing.allocator,
        "dev-20261206-8544f13f",
        .linux,
        .x86_64,
        .{ .tier = .universal, .use_pext = false, .pgo = false },
        .fast,
        false,
        false,
    );
    defer std.testing.allocator.free(univ_nopgo);
    try std.testing.expectEqualStrings("manta-dev-20261206-8544f13f-linux-x64-nopgo", univ_nopgo);

    const arm_safe = try artifactName(
        std.testing.allocator,
        "dev-20261206-8544f13f",
        .linux,
        .aarch64,
        .{ .tier = .arm64, .use_pext = false, .pgo = false },
        .safe,
        false,
        false,
    );
    defer std.testing.allocator.free(arm_safe);
    try std.testing.expectEqualStrings("manta-dev-20261206-8544f13f-linux-arm64-release-safe", arm_safe);
}

test "artifact versions reject path syntax" {
    try std.testing.expectError(
        error.InvalidVersion,
        artifactName(
            std.testing.allocator,
            "1.0/escape",
            .linux,
            .x86_64,
            .{ .tier = .sse42, .use_pext = false, .pgo = false },
            .fast,
            false,
            false,
        ),
    );
}

test "build info lists tier and build kinds for the startup banner" {
    const pext = try buildInfo(
        std.testing.allocator,
        .{ .tier = .pext, .use_pext = true, .pgo = false },
        .fast,
        false,
        false,
    );
    defer std.testing.allocator.free(pext);
    try std.testing.expectEqualStrings("pext, release", pext);

    const debug_tune = try buildInfo(
        std.testing.allocator,
        .{ .tier = .arm64, .use_pext = false, .pgo = false },
        .debug,
        true,
        false,
    );
    defer std.testing.allocator.free(debug_tune);
    try std.testing.expectEqualStrings("arm64, debug, tune", debug_tune);

    const safe_pgo = try buildInfo(
        std.testing.allocator,
        .{ .tier = .avx2, .use_pext = false, .pgo = true },
        .safe,
        false,
        true,
    );
    defer std.testing.allocator.free(safe_pgo);
    try std.testing.expectEqualStrings("avx2, release-safe, pgo, profile", safe_pgo);
}
