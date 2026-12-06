//! Comptime-gated board-operation trace hooks for the real-search replay benchmark.
//!
//! When `search_build_options.board_trace` is `false` (every default, tune,
//! PGO, universal, and release build), every helper compiles to nothing and
//! emits zero instructions or globals. When `true` (only the standalone
//! `board-trace-record` tool), search calls forward fixed 8-byte records to a
//! caller-installed sink without performing any file I/O inside `src/`.
const std = @import("std");
const search_build_options = @import("search_build_options");
const chess = @import("../chess/root.zig");

pub const enabled: bool = if (@hasDecl(search_build_options, "board_trace"))
    search_build_options.board_trace
else
    false;

pub const Op = enum(u8) {
    none = 0,
    root = 1,
    make = 2,
    unmake = 3,
    null_make = 4,
    null_unmake = 5,
    gen_all = 6,
    gen_tacticals = 7,
    gen_quiets = 8,
    gen_captures = 9,
    gen_quiet_checks = 10,
    see = 11,
    gives_direct_check = 12,
    is_legal = 13,
    is_search_draw = 14,

    pub const count = 15;

    pub fn label(self: Op) []const u8 {
        return switch (self) {
            .none => "NONE",
            .root => "ROOT",
            .make => "MAKE",
            .unmake => "UNMAKE",
            .null_make => "NULL_MAKE",
            .null_unmake => "NULL_UNMAKE",
            .gen_all => "GEN_ALL",
            .gen_tacticals => "GEN_TACTICALS",
            .gen_quiets => "GEN_QUIETS",
            .gen_captures => "GEN_CAPTURES",
            .gen_quiet_checks => "GEN_QUIET_CHECKS",
            .see => "SEE",
            .gives_direct_check => "GIVES_DIRECT_CHECK",
            .is_legal => "IS_LEGAL",
            .is_search_draw => "IS_SEARCH_DRAW",
        };
    }

    pub fn parseLabel(text: []const u8) ?Op {
        inline for (std.enums.values(Op)) |op| {
            if (op != .none and std.mem.eql(u8, text, op.label())) return op;
        }
        return null;
    }
};

/// Compact 8-byte trace record matching the replay binary format.
pub const Rec = extern struct {
    op: u8,
    aux: u8 = 0,
    move: u16 = 0,
    arg: i32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(Rec) == 8);
}

pub const RecordSink = *const fn (Rec) void;
pub const RootSink = *const fn ([]const u8) u32;

const Storage = if (enabled) struct {
    var record_sink: ?RecordSink = null;
    var root_sink: ?RootSink = null;
} else struct {};

pub fn install(rec_sink: ?RecordSink, root_sink: ?RootSink) void {
    if (comptime enabled) {
        Storage.record_sink = rec_sink;
        Storage.root_sink = root_sink;
    }
}

pub inline fn emit(rec: Rec) void {
    if (comptime enabled) {
        if (Storage.record_sink) |sink| sink(rec);
    }
}

pub inline fn recordRoot(fen_text: []const u8) void {
    if (comptime enabled) {
        if (Storage.root_sink) |root_sink| {
            const index = root_sink(fen_text);
            emit(.{ .op = @backingInt(Op.root), .arg = @bitCast(index) });
        }
    }
}

pub inline fn recordMake(chess_move: chess.move.Move, post_key: chess.types.Key) void {
    if (comptime enabled) {
        const low32: u32 = @truncate(post_key);
        emit(.{ .op = @backingInt(Op.make), .move = chess_move.raw(), .arg = @bitCast(low32) });
    }
}

pub inline fn recordUnmake(chess_move: chess.move.Move) void {
    if (comptime enabled) {
        emit(.{ .op = @backingInt(Op.unmake), .move = chess_move.raw() });
    }
}

pub inline fn recordNullMake(post_key: chess.types.Key) void {
    if (comptime enabled) {
        const low32: u32 = @truncate(post_key);
        emit(.{ .op = @backingInt(Op.null_make), .arg = @bitCast(low32) });
    }
}

pub inline fn recordNullUnmake() void {
    if (comptime enabled) {
        emit(.{ .op = @backingInt(Op.null_unmake) });
    }
}

pub inline fn recordGen(comptime mode: chess.movegen.Mode, count_generated: usize) void {
    if (comptime enabled) {
        const op: Op = switch (mode) {
            .all => .gen_all,
            .tacticals => .gen_tacticals,
            .non_tactical_quiets, .quiets => .gen_quiets,
            .captures => .gen_captures,
            .quiet_checks => .gen_quiet_checks,
        };
        emit(.{ .op = @backingInt(op), .arg = @intCast(count_generated) });
    }
}

pub inline fn recordSee(chess_move: chess.move.Move, threshold: i32, result: bool) void {
    if (comptime enabled) {
        emit(.{
            .op = @backingInt(Op.see),
            .aux = @intFromBool(result),
            .move = chess_move.raw(),
            .arg = threshold,
        });
    }
}

pub inline fn recordGivesDirectCheck(chess_move: chess.move.Move, result: bool) void {
    if (comptime enabled) {
        emit(.{
            .op = @backingInt(Op.gives_direct_check),
            .aux = @intFromBool(result),
            .move = chess_move.raw(),
        });
    }
}

pub inline fn recordIsLegal(chess_move: chess.move.Move, result: bool) void {
    if (comptime enabled) {
        emit(.{
            .op = @backingInt(Op.is_legal),
            .aux = @intFromBool(result),
            .move = chess_move.raw(),
        });
    }
}

pub inline fn recordIsSearchDraw(search_ply: u16, result: bool) void {
    if (comptime enabled) {
        emit(.{
            .op = @backingInt(Op.is_search_draw),
            .aux = @intFromBool(result),
            .arg = @intCast(search_ply),
        });
    }
}

test "board trace record layout and label parsing" {
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(Rec));
    try std.testing.expectEqual(Op.make, Op.parseLabel("MAKE").?);
    try std.testing.expectEqual(Op.see, Op.parseLabel("SEE").?);
    try std.testing.expectEqual(@as(?Op, null), Op.parseLabel("UNKNOWN"));
}
