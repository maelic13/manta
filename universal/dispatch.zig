//! Baseline x86-64 dispatcher for Manta's four-tier universal binary.
//!
//! Compiled strictly for baseline x86-64 (`-mcpu=x86_64`, SSE2 only) so it runs
//! safely on every x86-64 processor before any tier code executes. It inspects
//! CPUID and (when OSXSAVE is set) XGETBV, enforces the AMD Family 15h/17h
//! slow-PEXT guard and optional `MANTA_ISA` override, and hands control to the
//! selected tier's renamed C entry point (`manta_<tier>_main`).
const std = @import("std");
const builtin = @import("builtin");

pub const force_env_var = "MANTA_ISA";

pub const Level = enum(u8) {
    v1 = 1,
    v2 = 2,
    v3 = 3,
};

pub const Tier = enum(u8) {
    base = 0,
    sse42 = 1,
    avx2 = 2,
    pext = 3,

    pub fn name(self: Tier) []const u8 {
        return switch (self) {
            .base => "base",
            .sse42 => "sse42",
            .avx2 => "avx2",
            .pext => "pext",
        };
    }

    pub fn requiredLevel(self: Tier) Level {
        return switch (self) {
            .base => .v1,
            .sse42 => .v2,
            .avx2, .pext => .v3,
        };
    }

    pub fn parse(text: []const u8) ?Tier {
        if (std.mem.eql(u8, text, "base")) return .base;
        if (std.mem.eql(u8, text, "sse42")) return .sse42;
        if (std.mem.eql(u8, text, "avx2")) return .avx2;
        if (std.mem.eql(u8, text, "pext")) return .pext;
        return null;
    }
};

pub const ResolveResult = union(enum) {
    ok: Tier,
    non_x86: void,
    unknown_forced: []const u8,
    unsupported_forced: struct {
        requested: Tier,
        max_supported: Tier,
    },
};

/// AMD Family 15h (Bulldozer through Excavator) and Family 17h (Zen, Zen+,
/// Zen 2) implement BMI2 `pext`/`pdep` in slow microcode; scalar magic
/// multiplication on `avx2` is faster there. Family 19h (Zen 3) onward and
/// Intel CPUs with BMI2 execute hardware `pext` in 3 cycles.
pub fn hasSlowPext(is_amd: bool, family: u32) bool {
    return is_amd and (family == 0x15 or family == 0x17);
}

/// Fastest tier a CPU at `level` should auto-select.
pub fn bestTier(level: Level, slow_pext: bool) Tier {
    return switch (level) {
        .v1 => .base,
        .v2 => .sse42,
        .v3 => if (slow_pext) .avx2 else .pext,
    };
}

/// Pure tier resolution for auto-detection and `MANTA_ISA` overrides.
pub fn resolveTier(level: ?Level, slow_pext: bool, forced: ?[]const u8) ResolveResult {
    const host_level = level orelse return .non_x86;
    const raw = forced orelse return .{ .ok = bestTier(host_level, slow_pext) };
    const tier = Tier.parse(raw) orelse return .{ .unknown_forced = raw };
    if (@backingInt(tier.requiredLevel()) > @backingInt(host_level)) {
        return .{ .unsupported_forced = .{
            .requested = tier,
            .max_supported = bestTier(host_level, false),
        } };
    }
    return .{ .ok = tier };
}

/// Decode Intel/AMD display family from CPUID leaf 1 EAX.
pub fn displayFamily(leaf1_eax: u32) u32 {
    const base_family = (leaf1_eax >> 8) & 0xF;
    if (base_family == 0xF) {
        return base_family + ((leaf1_eax >> 20) & 0xFF);
    }
    return base_family;
}

pub const CpuidSnapshot = struct {
    max_leaf: u32,
    vendor: [12]u8,
    leaf1_eax: u32,
    leaf1_ecx: u32,
    leaf7_ebx: u32,
    ext1_ecx: u32,
    xcr0_eax: u32,
};

pub const HostCpu = struct {
    level: Level,
    is_amd: bool,
    family: u32,
    slow_pext: bool,
};

/// Classify an x86-64 CPU from raw CPUID/XGETBV register values.
pub fn classifyCpuid(snap: CpuidSnapshot) HostCpu {
    const is_amd = std.mem.eql(u8, &snap.vendor, "AuthenticAMD");
    const family = displayFamily(snap.leaf1_eax);

    const sse3 = (snap.leaf1_ecx & (1 << 0)) != 0;
    const ssse3 = (snap.leaf1_ecx & (1 << 9)) != 0;
    const fma = (snap.leaf1_ecx & (1 << 12)) != 0;
    const cx16 = (snap.leaf1_ecx & (1 << 13)) != 0;
    const sse4_1 = (snap.leaf1_ecx & (1 << 19)) != 0;
    const sse4_2 = (snap.leaf1_ecx & (1 << 20)) != 0;
    const movbe = (snap.leaf1_ecx & (1 << 22)) != 0;
    const popcnt = (snap.leaf1_ecx & (1 << 23)) != 0;
    const osxsave = (snap.leaf1_ecx & (1 << 27)) != 0;
    const avx = (snap.leaf1_ecx & (1 << 28)) != 0;
    const f16c = (snap.leaf1_ecx & (1 << 29)) != 0;

    const lahf_sahf = (snap.ext1_ecx & (1 << 0)) != 0;
    const lzcnt = (snap.ext1_ecx & (1 << 5)) != 0;

    const has_leaf7 = snap.max_leaf >= 7;
    const bmi1 = has_leaf7 and ((snap.leaf7_ebx & (1 << 3)) != 0);
    const avx2 = has_leaf7 and ((snap.leaf7_ebx & (1 << 5)) != 0);
    const bmi2 = has_leaf7 and ((snap.leaf7_ebx & (1 << 8)) != 0);

    // OS must save both XMM (bit 1) and YMM (bit 2) register state.
    const os_ymm = osxsave and ((snap.xcr0_eax & 0x6) == 0x6);

    const has_v2 = sse3 and ssse3 and sse4_1 and sse4_2 and popcnt and cx16 and lahf_sahf;
    const has_v3 = has_v2 and os_ymm and avx and avx2 and bmi1 and bmi2 and fma and f16c and lzcnt and movbe;

    const level: Level = if (has_v3) .v3 else if (has_v2) .v2 else .v1;
    return .{
        .level = level,
        .is_amd = is_amd,
        .family = family,
        .slow_pext = hasSlowPext(is_amd, family),
    };
}

const CpuidRegs = struct {
    eax: u32,
    ebx: u32,
    ecx: u32,
    edx: u32,
};

fn cpuid(leaf: u32, subleaf: u32) CpuidRegs {
    if (builtin.cpu.arch != .x86_64) unreachable;
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [in_eax] "{eax}" (leaf),
          [in_ecx] "{ecx}" (subleaf),
    );
    return .{ .eax = eax, .ebx = ebx, .ecx = ecx, .edx = edx };
}

fn xgetbv(index: u32) u32 {
    if (builtin.cpu.arch != .x86_64) unreachable;
    var eax: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("xgetbv"
        : [eax] "={eax}" (eax),
          [edx] "={edx}" (edx),
        : [in_ecx] "{ecx}" (index),
    );
    return eax;
}

pub fn detectHost() ?HostCpu {
    if (builtin.cpu.arch != .x86_64) return null;

    const leaf0 = cpuid(0, 0);
    var vendor: [12]u8 = undefined;
    std.mem.writeInt(u32, vendor[0..4], leaf0.ebx, .little);
    std.mem.writeInt(u32, vendor[4..8], leaf0.edx, .little);
    std.mem.writeInt(u32, vendor[8..12], leaf0.ecx, .little);

    const leaf1 = if (leaf0.eax >= 1) cpuid(1, 0) else CpuidRegs{ .eax = 0, .ebx = 0, .ecx = 0, .edx = 0 };
    const leaf7 = if (leaf0.eax >= 7) cpuid(7, 0) else CpuidRegs{ .eax = 0, .ebx = 0, .ecx = 0, .edx = 0 };

    const ext0 = cpuid(0x8000_0000, 0);
    const ext1 = if (ext0.eax >= 0x8000_0001)
        cpuid(0x8000_0001, 0)
    else
        CpuidRegs{ .eax = 0, .ebx = 0, .ecx = 0, .edx = 0 };

    const osxsave = (leaf1.ecx & (1 << 27)) != 0;
    const xcr0_eax = if (osxsave) xgetbv(0) else 0;

    return classifyCpuid(.{
        .max_leaf = leaf0.eax,
        .vendor = vendor,
        .leaf1_eax = leaf1.eax,
        .leaf1_ecx = leaf1.ecx,
        .leaf7_ebx = leaf7.ebx,
        .ext1_ecx = ext1.ecx,
        .xcr0_eax = xcr0_eax,
    });
}

extern "c" fn manta_base_main(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int;
extern "c" fn manta_sse42_main(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int;
extern "c" fn manta_avx2_main(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int;
extern "c" fn manta_pext_main(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int;

extern "c" fn getenv(name: [*:0]const u8) callconv(.c) ?[*:0]const u8;
extern "c" fn printf(format: [*:0]const u8, ...) callconv(.c) c_int;
extern "c" fn fflush(stream: ?*anyopaque) callconv(.c) c_int;

extern "c" fn _write(fd: c_int, buf: [*]const u8, count: c_uint) callconv(.c) c_int;

fn writeStderr(msg: []const u8) void {
    if (builtin.os.tag == .windows) {
        _ = _write(2, msg.ptr, @intCast(msg.len));
    } else {
        _ = std.c.write(2, msg.ptr, msg.len);
    }
}

fn reportRefusal(msg: []const u8) c_int {
    var stdout_buf: [320]u8 = undefined;
    const line_ptr: [*:0]const u8 = if (std.fmt.bufPrint(
        stdout_buf[0 .. stdout_buf.len - 1],
        "info string {s}\n",
        .{msg},
    )) |slice| blk: {
        stdout_buf[slice.len] = 0;
        break :blk @ptrCast(stdout_buf[0..slice.len :0].ptr);
    } else |_| "info string unsupported MANTA_ISA configuration\n";
    _ = printf("%s", line_ptr);
    _ = fflush(null);
    writeStderr(msg);
    writeStderr("\n");
    return 1;
}

fn universalMain(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int {
    const host = detectHost();
    const forced_ptr = getenv(force_env_var);
    const forced: ?[]const u8 = if (forced_ptr) |p| std.mem.span(p) else null;

    var msg_buf: [256]u8 = undefined;
    const tier = switch (resolveTier(
        if (host) |h| h.level else null,
        if (host) |h| h.slow_pext else false,
        forced,
    )) {
        .ok => |t| t,
        .non_x86 => return reportRefusal("the universal x86-64 binary runs only on an x86-64 CPU"),
        .unknown_forced => |bad| {
            const msg = std.fmt.bufPrint(
                &msg_buf,
                "{s}={s} names no tier; expected base, sse42, avx2, or pext",
                .{ force_env_var, bad },
            ) catch "MANTA_ISA names no tier; expected base, sse42, avx2, or pext";
            return reportRefusal(msg);
        },
        .unsupported_forced => |info| {
            const msg = std.fmt.bufPrint(
                &msg_buf,
                "{s}={s} forces a tier this CPU cannot run; it runs up to {s}",
                .{ force_env_var, info.requested.name(), info.max_supported.name() },
            ) catch "MANTA_ISA forces a tier this CPU cannot run";
            return reportRefusal(msg);
        },
    };

    return switch (tier) {
        .base => manta_base_main(c_argc, c_argv, c_envp),
        .sse42 => manta_sse42_main(c_argc, c_argv, c_envp),
        .avx2 => manta_avx2_main(c_argc, c_argv, c_envp),
        .pext => manta_pext_main(c_argc, c_argv, c_envp),
    };
}

comptime {
    if (!builtin.is_test) {
        @export(&universalMain, .{ .name = "main" });
    }
}

test "slow-PEXT guard covers AMD family 15h and 17h only" {
    try std.testing.expect(hasSlowPext(true, 0x15)); // Bulldozer..Excavator
    try std.testing.expect(hasSlowPext(true, 0x17)); // Zen, Zen+, Zen 2
    try std.testing.expect(!hasSlowPext(true, 0x19)); // Zen 3 / Zen 4
    try std.testing.expect(!hasSlowPext(true, 0x1A)); // Zen 5
    // Intel families never match even if family number collides.
    try std.testing.expect(!hasSlowPext(false, 0x06));
    try std.testing.expect(!hasSlowPext(false, 0x15));
    try std.testing.expect(!hasSlowPext(false, 0x17));
}

test "bestTier follows CPU level and slow-PEXT rule" {
    try std.testing.expectEqual(Tier.base, bestTier(.v1, false));
    try std.testing.expectEqual(Tier.base, bestTier(.v1, true));
    try std.testing.expectEqual(Tier.sse42, bestTier(.v2, false));
    try std.testing.expectEqual(Tier.sse42, bestTier(.v2, true));
    try std.testing.expectEqual(Tier.pext, bestTier(.v3, false));
    try std.testing.expectEqual(Tier.avx2, bestTier(.v3, true));
}

test "resolveTier handles auto, forced slower, forced pext on slow-PEXT, and refusals" {
    try std.testing.expectEqual(ResolveResult{ .ok = .pext }, resolveTier(.v3, false, null));
    try std.testing.expectEqual(ResolveResult{ .ok = .avx2 }, resolveTier(.v3, true, null));
    try std.testing.expectEqual(ResolveResult{ .ok = .sse42 }, resolveTier(.v2, false, null));
    try std.testing.expectEqual(ResolveResult{ .ok = .base }, resolveTier(.v1, false, null));

    // Forcing a slower tier is permitted.
    try std.testing.expectEqual(ResolveResult{ .ok = .base }, resolveTier(.v3, false, "base"));
    try std.testing.expectEqual(ResolveResult{ .ok = .sse42 }, resolveTier(.v3, false, "sse42"));
    // Forcing pext on slow-PEXT AMD is permitted (slow, not illegal).
    try std.testing.expectEqual(ResolveResult{ .ok = .pext }, resolveTier(.v3, true, "pext"));

    // Forcing an unsupported tier is refused.
    const above = resolveTier(.v2, false, "pext");
    try std.testing.expectEqual(
        ResolveResult{ .unsupported_forced = .{ .requested = .pext, .max_supported = .sse42 } },
        above,
    );
    const v1_above = resolveTier(.v1, false, "sse42");
    try std.testing.expectEqual(
        ResolveResult{ .unsupported_forced = .{ .requested = .sse42, .max_supported = .base } },
        v1_above,
    );

    // Unknown, empty, or wrong-case tier names are refused.
    for ([_][]const u8{ "", "PEXT", "avx512", "none", "native" }) |bad| {
        switch (resolveTier(.v3, false, bad)) {
            .unknown_forced => |seen| try std.testing.expectEqualStrings(bad, seen),
            else => return error.TestUnexpectedResult,
        }
    }

    try std.testing.expectEqual(ResolveResult.non_x86, resolveTier(null, false, null));
}

test "displayFamily decodes standard and extended x86 families" {
    try std.testing.expectEqual(@as(u32, 6), displayFamily(6 << 8));
    try std.testing.expectEqual(@as(u32, 0x15), displayFamily((0xF << 8) | (0x06 << 20)));
    try std.testing.expectEqual(@as(u32, 0x17), displayFamily((0xF << 8) | (0x08 << 20)));
    try std.testing.expectEqual(@as(u32, 0x19), displayFamily((0xF << 8) | (0x0A << 20)));
}

test "classifyCpuid distinguishes v1, v2, v3, OSXSAVE/XCR0 gating, and AMD slow-PEXT" {
    const v2_ecx: u32 = (1 << 0) | (1 << 9) | (1 << 13) | (1 << 19) | (1 << 20) | (1 << 23);
    const v3_ecx: u32 = v2_ecx | (1 << 12) | (1 << 22) | (1 << 27) | (1 << 28) | (1 << 29);
    const v3_ebx7: u32 = (1 << 3) | (1 << 5) | (1 << 8);
    const v2_ext1: u32 = 1 << 0;
    const v3_ext1: u32 = (1 << 0) | (1 << 5);

    // Pentium 4 Prescott (SSE3 only -> v1/base).
    const p4 = classifyCpuid(.{
        .max_leaf = 5,
        .vendor = "GenuineIntel".*,
        .leaf1_eax = 0xF << 8,
        .leaf1_ecx = 1 << 0,
        .leaf7_ebx = 0,
        .ext1_ecx = 1 << 0,
        .xcr0_eax = 0,
    });
    try std.testing.expectEqual(Level.v1, p4.level);
    try std.testing.expect(!p4.slow_pext);

    // Sandy Bridge (v2 + AVX, no AVX2/BMI -> v2/sse42).
    const snb = classifyCpuid(.{
        .max_leaf = 13,
        .vendor = "GenuineIntel".*,
        .leaf1_eax = 6 << 8,
        .leaf1_ecx = v2_ecx | (1 << 27) | (1 << 28),
        .leaf7_ebx = 0,
        .ext1_ecx = v2_ext1,
        .xcr0_eax = 0x7,
    });
    try std.testing.expectEqual(Level.v2, snb.level);

    // Haswell/Alder Lake (full v3 + Intel -> pext).
    const hsw = classifyCpuid(.{
        .max_leaf = 13,
        .vendor = "GenuineIntel".*,
        .leaf1_eax = 6 << 8,
        .leaf1_ecx = v3_ecx,
        .leaf7_ebx = v3_ebx7,
        .ext1_ecx = v3_ext1,
        .xcr0_eax = 0x7,
    });
    try std.testing.expectEqual(Level.v3, hsw.level);
    try std.testing.expect(!hsw.slow_pext);

    // OS did not enable YMM state in XCR0 -> must downgrade v3 to v2!
    const no_os_ymm = classifyCpuid(.{
        .max_leaf = 13,
        .vendor = "GenuineIntel".*,
        .leaf1_eax = 6 << 8,
        .leaf1_ecx = v3_ecx,
        .leaf7_ebx = v3_ebx7,
        .ext1_ecx = v3_ext1,
        .xcr0_eax = 0x3, // XMM only, missing YMM bit 2
    });
    try std.testing.expectEqual(Level.v2, no_os_ymm.level);

    // AMD Zen 2 (family 0x17, full v3 -> slow_pext = true -> avx2).
    const zen2 = classifyCpuid(.{
        .max_leaf = 16,
        .vendor = "AuthenticAMD".*,
        .leaf1_eax = (0xF << 8) | (0x08 << 20),
        .leaf1_ecx = v3_ecx,
        .leaf7_ebx = v3_ebx7,
        .ext1_ecx = v3_ext1,
        .xcr0_eax = 0x7,
    });
    try std.testing.expectEqual(Level.v3, zen2.level);
    try std.testing.expect(zen2.is_amd);
    try std.testing.expectEqual(@as(u32, 0x17), zen2.family);
    try std.testing.expect(zen2.slow_pext);
    try std.testing.expectEqual(Tier.avx2, bestTier(zen2.level, zen2.slow_pext));

    // AMD Zen 3 (family 0x19, full v3 -> slow_pext = false -> pext).
    const zen3 = classifyCpuid(.{
        .max_leaf = 16,
        .vendor = "AuthenticAMD".*,
        .leaf1_eax = (0xF << 8) | (0x0A << 20),
        .leaf1_ecx = v3_ecx,
        .leaf7_ebx = v3_ebx7,
        .ext1_ecx = v3_ext1,
        .xcr0_eax = 0x7,
    });
    try std.testing.expectEqual(Level.v3, zen3.level);
    try std.testing.expect(!zen3.slow_pext);
    try std.testing.expectEqual(Tier.pext, bestTier(zen3.level, zen3.slow_pext));
}

test "detectHost returns plausible x86-64 family on x86-64" {
    if (builtin.cpu.arch != .x86_64) return;
    const host = detectHost().?;
    try std.testing.expect(host.family > 0);
    try std.testing.expect(host.family <= 0x10E);
}
