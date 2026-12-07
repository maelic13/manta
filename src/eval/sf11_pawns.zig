//! Three-lane 128-byte cache-line-aligned `PawnEntry`, worker-owned `PawnTable`,
//! and Stockfish 11 (`9587eeeb`) pawn structure + king shelter/storm (`B.1.1`).
const std = @import("std");
const position = @import("../chess/position.zig");
const types = @import("../chess/types.zig");
const sf11_params = @import("sf11_params.zig");

pub const key_salt: u64 = 0x5D1C_4F0A_7E3B_9286;
pub const square_none: u8 = 64;
pub const default_heap_entries: usize = 8192;
pub const inline_fallback_entries: usize = 16;

pub const Tapered16 = extern struct {
    mg: i16 = 0,
    eg: i16 = 0,
};

/// 128-byte, 64-byte-aligned three-lane pawn cache entry:
/// - Line 0 (offsets 0..63): Lane A (valid on `key == pawn_key ^ key_salt`)
/// - Line 1 (offsets 64..127): Lane B (`king_squares[us]`, `castling_rights[us]`)
///   and Lane C (`both_kings_sq[0..2]` reserved for Phase D cross-king pawn terms).
pub const PawnEntry = extern struct {
    // --- Cache Line 0 (64 B): Lane A ---
    key: u64 = 0,
    scores: [2]Tapered16 = .{ .{}, .{} },
    passed_pawns: [2]u64 = .{ 0, 0 },
    pawn_attacks: [2]u64 = .{ 0, 0 },
    pawn_attacks_span: [2]u64 = .{ 0, 0 },

    // --- Cache Line 1 (64 B): Lane B + Lane C ---
    king_safety: [2]Tapered16 = .{ .{}, .{} },
    king_pawn_rel: Tapered16 = .{},
    king_squares: [2]u8 = .{ square_none, square_none },
    castling_rights: [2]u8 = .{ 0, 0 },
    both_kings_sq: [2]u8 = .{ square_none, square_none },
    blocked_count: u8 = 0,
    flags: u8 = 0,
    _pad: [44]u8 = @splat(0),

    pub inline fn pawnScore(self: *const PawnEntry, side: types.Color) sf11_params.Tapered {
        const s = self.scores[side.index()];
        return .{ .mg = s.mg, .eg = s.eg };
    }

    pub inline fn kingSafetyScore(self: *const PawnEntry, side: types.Color) sf11_params.Tapered {
        const s = self.king_safety[side.index()];
        return .{ .mg = s.mg, .eg = s.eg };
    }
};

comptime {
    std.debug.assert(@sizeOf(PawnEntry) == 128);
    std.debug.assert(@offsetOf(PawnEntry, "key") == 0);
    std.debug.assert(@offsetOf(PawnEntry, "scores") == 8);
    std.debug.assert(@offsetOf(PawnEntry, "passed_pawns") == 16);
    std.debug.assert(@offsetOf(PawnEntry, "pawn_attacks") == 32);
    std.debug.assert(@offsetOf(PawnEntry, "pawn_attacks_span") == 48);
    std.debug.assert(@offsetOf(PawnEntry, "king_safety") == 64);
    std.debug.assert(@offsetOf(PawnEntry, "king_pawn_rel") == 72);
    std.debug.assert(@offsetOf(PawnEntry, "king_squares") == 76);
    std.debug.assert(@offsetOf(PawnEntry, "castling_rights") == 78);
    std.debug.assert(@offsetOf(PawnEntry, "both_kings_sq") == 80);
    std.debug.assert(@offsetOf(PawnEntry, "blocked_count") == 82);
    std.debug.assert(@offsetOf(PawnEntry, "flags") == 83);
}

/// Worker-owned pawn table with a stack-safe 16-entry inline fallback (`2 KiB`)
/// for unit tests and heap-allocated 8,192-entry (`1.0 MiB`) storage for search
/// workers and bench.
pub const PawnTable = struct {
    heap: ?[]align(64) PawnEntry = null,
    inline_storage: [inline_fallback_entries]PawnEntry align(64) = @splat(.{}),

    pub fn initHeap(self: *PawnTable, allocator: std.mem.Allocator) !void {
        if (self.heap != null) return;
        const slice = try allocator.alignedAlloc(PawnEntry, .@"64", default_heap_entries);
        @memset(slice, .{});
        self.heap = slice;
    }

    pub fn deinit(self: *PawnTable, allocator: std.mem.Allocator) void {
        if (self.heap) |slice| {
            allocator.free(slice);
            self.heap = null;
        }
    }

    pub fn clear(self: *PawnTable) void {
        if (self.heap) |slice| {
            @memset(slice, .{});
        } else {
            @memset(&self.inline_storage, .{});
        }
    }

    pub inline fn entries(self: *PawnTable) []PawnEntry {
        return if (self.heap) |slice| slice else &self.inline_storage;
    }

    pub inline fn slot(self: *PawnTable, pawn_key: u64) *PawnEntry {
        const buf = self.entries();
        const mask = buf.len - 1;
        return &buf[@as(usize, @truncate(pawn_key)) & mask];
    }
};

pub fn probe(table: *PawnTable, pos: *const position.Position, p: *const sf11_params.Values) *PawnEntry {
    _ = p;
    const entry = table.slot(pos.current.pawn_key);
    const salted = pos.current.pawn_key ^ key_salt;
    if (entry.key == salted) return entry;
    entry.* = .{ .key = salted };
    return entry;
}

test "PawnEntry layout and PawnTable heap/inline lifecycle" {
    try std.testing.expectEqual(@as(usize, 128), @sizeOf(PawnEntry));
    var table: PawnTable = .{};
    try std.testing.expectEqual(@as(usize, inline_fallback_entries), table.entries().len);
    try table.initHeap(std.testing.allocator);
    defer table.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, default_heap_entries), table.entries().len);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(table.entries().ptr) % 64);
    table.clear();
}
