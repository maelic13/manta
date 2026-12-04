const std = @import("std");

pub const current = "1.3.0-dev";

pub const GitRevision = struct {
    commit_timestamp: u64,
    sha: []const u8,
    dirty: bool,
};

pub const ParsedGitHead = struct {
    timestamp: u64,
    sha8: [8]u8,
};

pub fn isDev(version: []const u8) bool {
    const parsed = std.SemanticVersion.parse(version) catch return false;
    return parsed.pre != null;
}

/// Format the UTC calendar date of a Unix timestamp as `YYYYMMDD`.
pub fn formatUtcDate(timestamp: u64) [8]u8 {
    const epoch_seconds = std.time.epoch.EpochSeconds{ .secs = timestamp };
    const year_day = epoch_seconds.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    var out: [8]u8 = undefined;
    _ = std.mem.print(&out, "{d:0>4}{d:0>2}{d:0>2}", .{
        year_day.year,
        month_day.month.numeric(),
        @as(u8, month_day.day_index) + 1,
    }) catch unreachable;
    return out;
}

/// Parse `git show -s --format=%ct %H HEAD` output into a UTC Unix timestamp
/// and an 8-character lowercase hexadecimal commit prefix.
pub fn parseGitHead(output: []const u8) ?ParsedGitHead {
    const trimmed = std.mem.trim(u8, output, " \t\r\n");
    const space = std.mem.findScalar(u8, trimmed, ' ') orelse return null;
    const ts_text = trimmed[0..space];
    const sha_text = std.mem.trimStart(u8, trimmed[space + 1 ..], " \t");
    if (sha_text.len < 8) return null;
    const timestamp = std.fmt.parseInt(u64, ts_text, 10) catch return null;
    var sha8: [8]u8 = undefined;
    for (sha_text[0..8], 0..) |ch, i| {
        if (!std.ascii.isHex(ch)) return null;
        sha8[i] = std.ascii.toLower(ch);
    }
    return .{ .timestamp = timestamp, .sha8 = sha8 };
}

/// Format the UCI identity suffix (`id name Manta <result>`).
/// Release versions emit `X.Y.Z` verbatim. Development versions emit
/// `dev-<yyyymmdd>-<8hex>` (or `dev-<yyyymmdd>-m-<8hex>` when the working tree
/// is dirty); when git metadata is unavailable, they fall back to `version`.
/// CPU tier and build kinds never appear here.
pub fn uciIdentity(
    allocator: std.mem.Allocator,
    version: []const u8,
    git: ?GitRevision,
) std.mem.Allocator.Error![]u8 {
    if (!isDev(version)) return allocator.dupe(u8, version);
    const rev = git orelse return allocator.dupe(u8, version);
    if (rev.sha.len < 8) return allocator.dupe(u8, version);
    var sha8: [8]u8 = undefined;
    for (rev.sha[0..8], 0..) |ch, i| {
        if (!std.ascii.isHex(ch)) return allocator.dupe(u8, version);
        sha8[i] = std.ascii.toLower(ch);
    }
    const date = formatUtcDate(rev.commit_timestamp);
    return if (rev.dirty)
        allocator.print("dev-{s}-m-{s}", .{ date, sha8 })
    else
        allocator.print("dev-{s}-{s}", .{ date, sha8 });
}

test "the reported version is a release triple or -dev trunk version" {
    const parsed = try std.SemanticVersion.parse(current);
    try std.testing.expect(parsed.build == null);
    if (parsed.pre) |pre| {
        try std.testing.expectEqualStrings("dev", pre);
    }

    var buffer: [64]u8 = undefined;
    const rendered = if (parsed.pre) |pre|
        try std.mem.print(&buffer, "{d}.{d}.{d}-{s}", .{ parsed.major, parsed.minor, parsed.patch, pre })
    else
        try std.mem.print(&buffer, "{d}.{d}.{d}", .{ parsed.major, parsed.minor, parsed.patch });
    try std.testing.expectEqualStrings(current, rendered);
}

test "git head parser extracts UTC timestamp and 8-char lowercase sha" {
    const parsed = parseGitHead("1796385554 2B7066A9e90b93466b98d171b4dcb1be984f3024\n").?;
    try std.testing.expectEqual(@as(u64, 1796385554), parsed.timestamp);
    try std.testing.expectEqualStrings("2b7066a9", &parsed.sha8);
    try std.testing.expectEqualStrings("20261204", &formatUtcDate(parsed.timestamp));

    try std.testing.expect(parseGitHead("") == null);
    try std.testing.expect(parseGitHead("notanumber 2b7066a9") == null);
    try std.testing.expect(parseGitHead("1796385554 2b7066") == null);
    try std.testing.expect(parseGitHead("1796385554 zzzzzzzz") == null);
}

test "UCI identity emits release triple verbatim and dev commit format with dirty marker" {
    const release = try uciIdentity(std.testing.allocator, "1.3.0", .{
        .commit_timestamp = 1796385554,
        .sha = "2b7066a9e90b",
        .dirty = true,
    });
    defer std.testing.allocator.free(release);
    try std.testing.expectEqualStrings("1.3.0", release);

    const dev_clean = try uciIdentity(std.testing.allocator, "1.3.0-dev", .{
        .commit_timestamp = 1796385554,
        .sha = "2B7066A9e90b",
        .dirty = false,
    });
    defer std.testing.allocator.free(dev_clean);
    try std.testing.expectEqualStrings("dev-20261204-2b7066a9", dev_clean);

    const dev_dirty = try uciIdentity(std.testing.allocator, "1.3.0-dev", .{
        .commit_timestamp = 1796385554,
        .sha = "2b7066a9e90b",
        .dirty = true,
    });
    defer std.testing.allocator.free(dev_dirty);
    try std.testing.expectEqualStrings("dev-20261204-m-2b7066a9", dev_dirty);

    const dev_no_git = try uciIdentity(std.testing.allocator, "1.3.0-dev", null);
    defer std.testing.allocator.free(dev_no_git);
    try std.testing.expectEqualStrings("1.3.0-dev", dev_no_git);
}
