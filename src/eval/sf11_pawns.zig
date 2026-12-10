//! Three-lane 128-byte cache-line-aligned `PawnEntry`, worker-owned `PawnTable`,
//! and Stockfish 11 (`9587eeeb`) pawn structure + king shelter/storm (`B.1.1`).
const std = @import("std");
const attacks = @import("../chess/attacks.zig");
const position = @import("../chess/position.zig");
const types = @import("../chess/types.zig");
const sf11_params = @import("sf11_params.zig");

const Bitboard = types.Bitboard;
const Tapered = sf11_params.Tapered;
const Values = sf11_params.Values;

pub const key_salt: u64 = 0x5D1C_4F0A_7E3B_9286;
pub const square_none: u8 = 64;
pub const default_heap_entries: usize = 8192;
pub const inline_fallback_entries: usize = 16;

pub const file_a: Bitboard = 0x0101_0101_0101_0101;
pub const file_h: Bitboard = file_a << 7;
pub const rank_1: Bitboard = 0x0000_0000_0000_00FF;
pub const rank_8: Bitboard = rank_1 << 56;
pub const queen_side_mask: Bitboard = 0x0F0F_0F0F_0F0F_0F0F;
pub const king_side_mask: Bitboard = 0xF0F0_F0F0_F0F0_F0F0;
pub const flag_pawns_both_flanks: u8 = 1 << 0;

pub inline fn fileBb(f: usize) Bitboard {
    return file_a << @intCast(f);
}

pub inline fn rankBb(r: usize) Bitboard {
    return rank_1 << @intCast(r * 8);
}

pub inline fn adjacentFilesBb(f: usize) Bitboard {
    const fb = fileBb(f);
    return ((fb & ~file_h) << 1) | ((fb & ~file_a) >> 1);
}

pub inline fn shiftUp(comptime side: types.Color, b: Bitboard) Bitboard {
    return if (side == .white) b << 8 else b >> 8;
}

pub inline fn shiftDown(comptime side: types.Color, b: Bitboard) Bitboard {
    return if (side == .white) b >> 8 else b << 8;
}

pub inline fn shiftWest(b: Bitboard) Bitboard {
    return (b & ~file_a) >> 1;
}

pub inline fn shiftEast(b: Bitboard) Bitboard {
    return (b & ~file_h) << 1;
}

pub inline fn pawnAttacksBb(comptime side: types.Color, b: Bitboard) Bitboard {
    return if (side == .white)
        ((b & ~file_a) << 7) | ((b & ~file_h) << 9)
    else
        ((b & ~file_a) >> 9) | ((b & ~file_h) >> 7);
}

pub inline fn pawnDoubleAttacksBb(comptime side: types.Color, b: Bitboard) Bitboard {
    return if (side == .white)
        ((b & ~file_a) << 7) & ((b & ~file_h) << 9)
    else
        ((b & ~file_a) >> 9) & ((b & ~file_h) >> 7);
}

pub inline fn forwardRanksBb(comptime side: types.Color, rank_idx: usize) Bitboard {
    return if (side == .white)
        (~rank_1) << @intCast(rank_idx * 8)
    else
        (~rank_8) >> @intCast((7 - rank_idx) * 8);
}

pub inline fn forwardFileBb(comptime side: types.Color, sq: usize) Bitboard {
    return forwardRanksBb(side, sq >> 3) & fileBb(sq & 7);
}

pub inline fn pawnAttackSpan(comptime side: types.Color, sq: usize) Bitboard {
    return forwardRanksBb(side, sq >> 3) & adjacentFilesBb(sq & 7);
}

pub inline fn passedPawnSpan(comptime side: types.Color, sq: usize) Bitboard {
    return pawnAttackSpan(side, sq) | forwardFileBb(side, sq);
}

pub inline fn frontmostSq(comptime side: types.Color, b: Bitboard) usize {
    std.debug.assert(b != 0);
    return if (side == .white) @intCast(63 - @clz(b)) else @intCast(@ctz(b));
}

pub inline fn relativeRank(comptime side: types.Color, rank_idx: usize) usize {
    return if (side == .white) rank_idx else rank_idx ^ 7;
}

fn buildSquareDistance() [64][64]u8 {
    @setEvalBranchQuota(10_000);
    var table: [64][64]u8 = undefined;
    for (0..64) |s1| {
        const f1: i32 = @intCast(s1 & 7);
        const r1: i32 = @intCast(s1 >> 3);
        for (0..64) |s2| {
            const f2: i32 = @intCast(s2 & 7);
            const r2: i32 = @intCast(s2 >> 3);
            const df: u8 = @intCast(@abs(f1 - f2));
            const dr: u8 = @intCast(@abs(r1 - r2));
            table[s1][s2] = @max(df, dr);
        }
    }
    return table;
}

pub const square_distance: [64][64]u8 = buildSquareDistance();

pub inline fn chebyshevDist(s1: usize, s2: usize) i32 {
    return square_distance[s1][s2];
}

pub inline fn moreThanOne(b: Bitboard) bool {
    return b != 0 and (b & (b - 1)) != 0;
}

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

    // --- Cache Line 1 (64 B): Lane B (2-slot shelter) + Lane C ---
    king_safety: [2]Tapered16 = .{ .{}, .{} },
    king_pawn_rel: Tapered16 = .{},
    king_squares: [2]u8 = .{ square_none, square_none },
    castling_rights: [2]u8 = .{ 0, 0 },
    both_kings_sq: [2]u8 = .{ square_none, square_none },
    blocked_count: u8 = 0,
    flags: u8 = 0,
    king_safety_alt: [2]Tapered16 = .{ .{}, .{} },
    king_squares_alt: [2]u8 = .{ square_none, square_none },
    castling_rights_alt: [2]u8 = .{ 0, 0 },
    passed_count: u8 = 0,
    _pad: [31]u8 = @splat(0),

    pub inline fn pawnScore(self: *const PawnEntry, side: types.Color) Tapered {
        const s = self.scores[side.index()];
        return .{ .mg = s.mg, .eg = s.eg };
    }

    pub inline fn kingSafetyScore(self: *const PawnEntry, side: types.Color) Tapered {
        const s = self.king_safety[side.index()];
        return .{ .mg = s.mg, .eg = s.eg };
    }

    pub inline fn passedCount(self: *const PawnEntry) i32 {
        return self.passed_count;
    }

    pub inline fn pawnsBothFlanks(self: *const PawnEntry) bool {
        return (self.flags & flag_pawns_both_flanks) != 0;
    }

    pub fn kingSafety(
        self: *PawnEntry,
        comptime us: types.Color,
        pos: *const position.Position,
        p: *const Values,
    ) Tapered {
        const us_idx = us.index();
        const ksq: u8 = pos.physical.king_square[us_idx].index();
        const cr: u8 = castlingFor(us, pos.current.castling_rights);
        if (self.king_squares[us_idx] == ksq and self.castling_rights[us_idx] == cr) {
            return self.kingSafetyScore(us);
        }
        if (self.king_squares_alt[us_idx] == ksq and self.castling_rights_alt[us_idx] == cr) {
            const alt = self.king_safety_alt[us_idx];
            return .{ .mg = alt.mg, .eg = alt.eg };
        }
        if (self.king_squares[us_idx] != square_none) {
            self.king_squares_alt[us_idx] = self.king_squares[us_idx];
            self.castling_rights_alt[us_idx] = self.castling_rights[us_idx];
            self.king_safety_alt[us_idx] = self.king_safety[us_idx];
        }
        const computed = doKingSafety(us, self, pos, p);
        self.king_safety[us_idx] = .{
            .mg = @intCast(computed.mg),
            .eg = @intCast(computed.eg),
        };
        return computed;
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
    std.debug.assert(@offsetOf(PawnEntry, "king_safety_alt") == 84);
    std.debug.assert(@offsetOf(PawnEntry, "king_squares_alt") == 92);
    std.debug.assert(@offsetOf(PawnEntry, "castling_rights_alt") == 94);
    std.debug.assert(@offsetOf(PawnEntry, "passed_count") == 96);
}

pub inline fn castlingFor(comptime us: types.Color, rights: types.CastlingRights) u8 {
    return if (us == .white)
        @as(u8, rights.raw() & 0b0011)
    else
        @as(u8, rights.raw() & 0b1100);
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

fn evaluateSide(
    comptime us: types.Color,
    pos: *const position.Position,
    entry: *PawnEntry,
    p: *const Values,
) Tapered {
    const them = comptime us.opposite();
    const us_idx = us.index();

    const our_pawns = pos.physical.pieces(us, .pawn);
    const their_pawns = pos.physical.pieces(them, .pawn);
    const dbl_attack_them = pawnDoubleAttacksBb(them, their_pawns);

    entry.passed_pawns[us_idx] = 0;
    entry.king_squares[us_idx] = square_none;
    entry.pawn_attacks[us_idx] = pawnAttacksBb(us, our_pawns);
    entry.pawn_attacks_span[us_idx] = entry.pawn_attacks[us_idx];
    entry.blocked_count += @intCast(@popCount(shiftUp(us, our_pawns) & (their_pawns | dbl_attack_them)));

    var score: Tapered = .{};
    var bb = our_pawns;
    while (bb != 0) {
        const sq: usize = @intCast(@ctz(bb));
        bb &= bb - 1;

        const r = relativeRank(us, sq >> 3);
        const s_up: usize = if (us == .white) sq + 8 else sq - 8;
        const s_dn: usize = if (us == .white) sq - 8 else sq + 8;

        const opposed = their_pawns & forwardFileBb(us, sq);
        const blocked = their_pawns & (@as(Bitboard, 1) << @intCast(s_up));
        const stoppers = their_pawns & passedPawnSpan(us, sq);
        const lever = their_pawns & attacks.pawn[us_idx][sq];
        const lever_push = their_pawns & attacks.pawn[us_idx][s_up];
        const doubled = (our_pawns & (@as(Bitboard, 1) << @intCast(s_dn))) != 0;
        const neighbours = our_pawns & adjacentFilesBb(sq & 7);
        const phalanx = neighbours & rankBb(sq >> 3);
        const support = neighbours & rankBb(s_dn >> 3);

        const backward = (neighbours & forwardRanksBb(them, s_up >> 3)) == 0 and
            (lever_push | blocked) != 0;

        if (!backward and blocked == 0) {
            entry.pawn_attacks_span[us_idx] |= pawnAttackSpan(us, sq);
        }

        const is_passed = ((stoppers ^ lever) == 0 or
            ((stoppers ^ lever_push) == 0 and @popCount(phalanx) >= @popCount(lever_push)) or
            (stoppers == blocked and r >= 4 and
                (shiftUp(us, support) & ~(their_pawns | dbl_attack_them)) != 0)) and
            (forwardFileBb(us, sq) & our_pawns) == 0;

        if (is_passed) {
            entry.passed_pawns[us_idx] |= @as(Bitboard, 1) << @intCast(sq);
        }

        if ((support | phalanx) != 0) {
            const idx = sf11_params.connectedIndex(
                r,
                phalanx != 0,
                opposed != 0,
                @intCast(@popCount(support)),
            );
            score.mg += p.connected_mg[idx];
            score.eg += p.connected_eg[idx];
        } else if (neighbours == 0) {
            if (opposed != 0 and
                (our_pawns & forwardFileBb(them, sq)) != 0 and
                (their_pawns & adjacentFilesBb(sq & 7)) == 0)
            {
                score.subScore2(p.doubled);
            } else {
                score.subScore2(p.isolated);
                if (opposed == 0) score.subScore2(p.weak_unopposed);
            }
        } else if (backward) {
            score.subScore2(p.backward);
            if (opposed == 0) score.subScore2(p.weak_unopposed);
        }

        if (support == 0) {
            if (doubled) score.subScore2(p.doubled);
            if (moreThanOne(lever)) score.subScore2(p.weak_lever);
        }

        if (blocked != 0 and r > 3) {
            score.addScore2(p.blocked_pawn[r - 4]);
        }
    }

    return score;
}

pub fn evaluateShelter(
    comptime us: types.Color,
    entry: *const PawnEntry,
    pos: *const position.Position,
    ksq: usize,
    p: *const Values,
) Tapered {
    const them = comptime us.opposite();
    const us_idx = us.index();
    const them_idx = them.index();
    const s = sf11_params.structure_defaults;

    const pawns_all = pos.physical.by_type[types.PieceType.pawn.index()];
    const b = pawns_all & ~forwardRanksBb(them, ksq >> 3);
    const our_pawns = b & pos.physical.by_color[us_idx] & ~entry.pawn_attacks[them_idx];
    const their_pawns = b & pos.physical.by_color[them_idx];

    var bonus: Tapered = .{ .mg = s.shelter_base_mg, .eg = s.shelter_base_eg };

    const center: usize = std.math.clamp(ksq & 7, 1, 6);
    var f: usize = center - 1;
    while (f <= center + 1) : (f += 1) {
        const fb = fileBb(f);
        const our_file = our_pawns & fb;
        const our_rank: usize = if (our_file != 0) relativeRank(us, frontmostSq(them, our_file) >> 3) else 0;

        const their_file = their_pawns & fb;
        const their_rank: usize = if (their_file != 0) relativeRank(us, frontmostSq(them, their_file) >> 3) else 0;

        const d = sf11_params.edgeDistance(f);
        bonus.mg += p.shelter_strength[d][our_rank];

        if (our_rank != 0 and our_rank + 1 == their_rank) {
            bonus.subScore2(p.blocked_storm[their_rank]);
        } else {
            bonus.mg -= p.unblocked_storm[d][their_rank];
        }
    }

    return bonus;
}

fn doKingSafety(
    comptime us: types.Color,
    entry: *PawnEntry,
    pos: *const position.Position,
    p: *const Values,
) Tapered {
    const us_idx = us.index();
    const ksq: usize = pos.physical.king_square[us_idx].index();
    const cr = castlingFor(us, pos.current.castling_rights);
    entry.king_squares[us_idx] = @intCast(ksq);
    entry.castling_rights[us_idx] = cr;

    var shelter = evaluateShelter(us, entry, pos, ksq, p);

    const oo_mask: u8 = if (us == .white) 0b0001 else 0b0100;
    const ooo_mask: u8 = if (us == .white) 0b0010 else 0b1000;
    const g1_sq: usize = if (us == .white) types.Square.g1.index() else types.Square.g8.index();
    const c1_sq: usize = if (us == .white) types.Square.c1.index() else types.Square.c8.index();

    if ((cr & oo_mask) != 0) {
        const cand = evaluateShelter(us, entry, pos, g1_sq, p);
        if (cand.mg > shelter.mg) shelter = cand;
    }
    if ((cr & ooo_mask) != 0) {
        const cand = evaluateShelter(us, entry, pos, c1_sq, p);
        if (cand.mg > shelter.mg) shelter = cand;
    }

    var our_pawns = pos.physical.pieces(us, .pawn);
    var min_pawn_dist: i32 = 6;
    if ((our_pawns & attacks.king[ksq]) != 0) {
        min_pawn_dist = 1;
    } else {
        while (our_pawns != 0) {
            const sq: usize = @intCast(@ctz(our_pawns));
            our_pawns &= our_pawns - 1;
            min_pawn_dist = @min(min_pawn_dist, chebyshevDist(ksq, sq));
        }
    }

    shelter.eg -= @as(i32, p.king_pawn_distance_eg) * min_pawn_dist;
    return shelter;
}

pub fn probe(table: *PawnTable, pos: *const position.Position, p: *const Values) *PawnEntry {
    const entry = table.slot(pos.current.pawn_key);
    const salted = pos.current.pawn_key ^ key_salt;
    if (entry.key == salted) return entry;

    entry.key = salted;
    entry.blocked_count = 0;
    entry.both_kings_sq = .{ square_none, square_none };
    entry.king_squares_alt = .{ square_none, square_none };
    const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
    const both_flanks = (all_pawns & queen_side_mask) != 0 and (all_pawns & king_side_mask) != 0;
    entry.flags = if (both_flanks) flag_pawns_both_flanks else 0;
    const w = evaluateSide(.white, pos, entry, p);
    const b = evaluateSide(.black, pos, entry, p);
    entry.scores[0] = .{ .mg = @intCast(w.mg), .eg = @intCast(w.eg) };
    entry.scores[1] = .{ .mg = @intCast(b.mg), .eg = @intCast(b.eg) };
    entry.passed_count = @intCast(@popCount(entry.passed_pawns[0] | entry.passed_pawns[1]));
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
