const std = @import("std");

pub const Mode = enum {
    native,
    portable,
};

pub const Profile = enum {
    auto,
    x86_64,
    arm64,
    avx2,
    pext,
    avx512,

    pub fn parse(text: []const u8) error{UnknownProfile}!Profile {
        if (std.mem.eql(u8, text, "auto")) return .auto;
        if (std.mem.eql(u8, text, "x86-64")) return .x86_64;
        if (std.mem.eql(u8, text, "arm64")) return .arm64;
        if (std.mem.eql(u8, text, "avx2")) return .avx2;
        if (std.mem.eql(u8, text, "pext")) return .pext;
        if (std.mem.eql(u8, text, "avx512")) return .avx512;
        return error.UnknownProfile;
    }

    pub fn tag(self: Profile) []const u8 {
        return switch (self) {
            .auto => "auto",
            .x86_64 => "x86-64",
            .arm64 => "arm64",
            .avx2 => "avx2",
            .pext => "pext",
            .avx512 => "avx512",
        };
    }
};

pub const Request = struct {
    native: bool = false,
    portable: bool = false,
    profile: []const u8 = "auto",
    pgo: bool = false,
};

pub const Configuration = struct {
    mode: Mode,
    profile: Profile,
    pgo: bool,
};

pub const ResolveError = error{
    ConflictingModes,
    UnknownProfile,
    UnsupportedArchitecture,
    ProfileTargetMismatch,
    ProfileNotAvailable,
    PgoNotAvailable,
};

/// Resolve user-facing build policy independently of compiler target creation.
/// `auto` deliberately selects only a profile with a retained implementation;
/// Phase 10 may add measured microarchitecture preferences here.
pub fn resolve(request: Request, arch: std.Target.Cpu.Arch) ResolveError!Configuration {
    if (request.native and request.portable) return error.ConflictingModes;
    if (request.pgo) return error.PgoNotAvailable;

    const mode: Mode = if (request.portable) .portable else .native;
    const requested_profile = Profile.parse(request.profile) catch return error.UnknownProfile;
    const profile = switch (requested_profile) {
        .auto => baselineProfile(arch) catch return error.UnsupportedArchitecture,
        .x86_64 => if (arch == .x86_64) .x86_64 else return error.ProfileTargetMismatch,
        .arm64 => if (arch == .aarch64) .arm64 else return error.ProfileTargetMismatch,
        .avx2, .pext, .avx512 => return error.ProfileNotAvailable,
    };

    return .{ .mode = mode, .profile = profile, .pgo = false };
}

/// The compiler target for a build mode on the host architecture. Portable must
/// name its CPU explicitly: an empty query lets Zig detect the build host's CPU,
/// which would tie a published artifact to the machine that happened to build
/// it. On x86-64 the portable floor is x86-64-v2, whose hardware POPCNT every
/// bitboard count relies on; it excludes only pre-2008 Intel and pre-2011 AMD
/// processors. ARM64 uses the architecture baseline.
pub fn targetQuery(mode: Mode, arch: std.Target.Cpu.Arch) std.Target.Query {
    return switch (mode) {
        .native => .{ .cpu_model = .native },
        .portable => if (arch == .x86_64)
            .{ .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v2 } }
        else
            .{ .cpu_model = .baseline },
    };
}

fn baselineProfile(arch: std.Target.Cpu.Arch) error{UnsupportedArchitecture}!Profile {
    return switch (arch) {
        .x86_64 => .x86_64,
        .aarch64 => .arm64,
        else => error.UnsupportedArchitecture,
    };
}

pub const NameError = error{
    InvalidVersion,
    UnsupportedOperatingSystem,
};

pub fn artifactName(
    allocator: std.mem.Allocator,
    version: []const u8,
    os: std.Target.Os.Tag,
    configuration: Configuration,
    optimize: std.lang.Optimize,
) (NameError || std.mem.Allocator.Error)![]u8 {
    if (!validVersion(version)) return error.InvalidVersion;

    const os_tag = switch (os) {
        .windows => "windows",
        .linux => "linux",
        .macos => "macos",
        else => return error.UnsupportedOperatingSystem,
    };
    const native_suffix = if (configuration.mode == .native) "-native" else "";
    const optimize_suffix = switch (optimize) {
        .fast => "",
        .debug => "-debug",
        .safe => "-release-safe",
        .small => "-release-small",
    };
    const pgo_suffix = if (configuration.pgo) "-pgo" else "";
    const extension = if (os == .windows) ".exe" else "";

    return allocator.print(
        "manta-v{s}-{s}-{s}{s}{s}{s}{s}",
        .{
            version,
            os_tag,
            configuration.profile.tag(),
            native_suffix,
            optimize_suffix,
            pgo_suffix,
            extension,
        },
    );
}

/// Format the startup-banner details (`<tier>, <kinds>`).
/// This string appears on the startup banner and never in UCI `id name`.
pub fn buildInfo(
    allocator: std.mem.Allocator,
    configuration: Configuration,
    optimize: std.lang.Optimize,
    tune: bool,
) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, configuration.profile.tag());
    try out.appendSlice(allocator, ", ");
    try out.appendSlice(allocator, switch (configuration.mode) {
        .native => "native",
        .portable => "portable",
    });
    switch (optimize) {
        .fast => {},
        .debug => try out.appendSlice(allocator, ", debug"),
        .safe => try out.appendSlice(allocator, ", release-safe"),
        .small => try out.appendSlice(allocator, ", release-small"),
    }
    if (configuration.pgo) try out.appendSlice(allocator, ", pgo");
    if (tune) try out.appendSlice(allocator, ", tune");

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

test "native is the default and portable is explicit" {
    const native = try resolve(.{}, .x86_64);
    try std.testing.expectEqual(Mode.native, native.mode);
    try std.testing.expectEqual(Profile.x86_64, native.profile);

    const portable = try resolve(.{ .portable = true }, .aarch64);
    try std.testing.expectEqual(Mode.portable, portable.mode);
    try std.testing.expectEqual(Profile.arm64, portable.profile);
}

test "portable artifacts never inherit the build host's CPU" {
    // A release binary built on a hosted runner must run on any CPU of its
    // architecture, so the portable query may not resolve to host detection.
    inline for (.{ .x86_64, .aarch64 }) |arch| {
        try std.testing.expect(!targetQuery(.portable, arch).isNativeCpu());
        try std.testing.expect(targetQuery(.native, arch).isNativeCpu());
    }
    try std.testing.expect(targetQuery(.portable, .aarch64).cpu_model == .baseline);

    // The documented x86-64 floor: hardware POPCNT and SSE4.2, nothing newer.
    const x86_model = targetQuery(.portable, .x86_64).cpu_model.explicit;
    const x86 = std.Target.x86;
    try std.testing.expect(x86.featureSetHasAll(x86_model.features, .{ .popcnt, .sse4_2 }));
    try std.testing.expect(!x86.featureSetHasAny(x86_model.features, .{ .avx, .avx2, .bmi2 }));
}

test "build policy rejects every 32-bit architecture family" {
    // PORT-006 permits hot layouts to rely on 64-bit pointers and `usize`.
    // Both common 32-bit families must therefore fail before compilation.
    try std.testing.expectError(error.UnsupportedArchitecture, resolve(.{}, .x86));
    try std.testing.expectError(error.UnsupportedArchitecture, resolve(.{}, .arm));
}

test "native and portable are mutually exclusive" {
    try std.testing.expectError(
        error.ConflictingModes,
        resolve(.{ .native = true, .portable = true }, .x86_64),
    );
}

test "profiles are target-aware and unavailable tiers fail closed" {
    try std.testing.expectError(
        error.ProfileTargetMismatch,
        resolve(.{ .profile = "arm64" }, .x86_64),
    );
    try std.testing.expectError(
        error.ProfileNotAvailable,
        resolve(.{ .profile = "pext" }, .x86_64),
    );
    try std.testing.expectError(
        error.UnknownProfile,
        resolve(.{ .profile = "fastest" }, .x86_64),
    );
}

test "PGO cannot be requested before its measured pipeline exists" {
    try std.testing.expectError(
        error.PgoNotAvailable,
        resolve(.{ .pgo = true }, .x86_64),
    );
}

test "artifact names state portability and non-default optimization" {
    const portable = try artifactName(
        std.testing.allocator,
        "1.0.0",
        .windows,
        .{ .mode = .portable, .profile = .x86_64, .pgo = false },
        .fast,
    );
    defer std.testing.allocator.free(portable);
    try std.testing.expectEqualStrings("manta-v1.0.0-windows-x86-64.exe", portable);

    const native = try artifactName(
        std.testing.allocator,
        "0.0.0-dev",
        .linux,
        .{ .mode = .native, .profile = .arm64, .pgo = false },
        .safe,
    );
    defer std.testing.allocator.free(native);
    try std.testing.expectEqualStrings(
        "manta-v0.0.0-dev-linux-arm64-native-release-safe",
        native,
    );

    const future_pgo = try artifactName(
        std.testing.allocator,
        "1.0.0",
        .windows,
        .{ .mode = .native, .profile = .pext, .pgo = true },
        .fast,
    );
    defer std.testing.allocator.free(future_pgo);
    try std.testing.expectEqualStrings(
        "manta-v1.0.0-windows-pext-native-pgo.exe",
        future_pgo,
    );
}

test "artifact versions reject path syntax" {
    try std.testing.expectError(
        error.InvalidVersion,
        artifactName(
            std.testing.allocator,
            "1.0/escape",
            .linux,
            .{ .mode = .portable, .profile = .x86_64, .pgo = false },
            .fast,
        ),
    );
}

test "build info lists tier and non-default build kinds for the startup banner" {
    const portable = try buildInfo(
        std.testing.allocator,
        .{ .mode = .portable, .profile = .x86_64, .pgo = false },
        .fast,
        false,
    );
    defer std.testing.allocator.free(portable);
    try std.testing.expectEqualStrings("x86-64, portable", portable);

    const debug_tune = try buildInfo(
        std.testing.allocator,
        .{ .mode = .native, .profile = .arm64, .pgo = false },
        .debug,
        true,
    );
    defer std.testing.allocator.free(debug_tune);
    try std.testing.expectEqualStrings("arm64, native, debug, tune", debug_tune);

    const safe_pgo = try buildInfo(
        std.testing.allocator,
        .{ .mode = .portable, .profile = .pext, .pgo = true },
        .safe,
        false,
    );
    defer std.testing.allocator.free(safe_pgo);
    try std.testing.expectEqualStrings("pext, portable, release-safe, pgo", safe_pgo);
}
