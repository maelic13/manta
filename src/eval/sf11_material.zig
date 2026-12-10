//! Material info, phase, pawnless scale factors, polynomial imbalance,
//! lossless 40-bit `MaterialTable`, and piece-square accumulation for `sf_11`.
const std = @import("std");
const position = @import("../chess/position.zig");
const types = @import("../chess/types.zig");
const endgame = @import("endgame.zig");
const sf11_params = @import("sf11_params.zig");

const Tapered = sf11_params.Tapered;
const Values = sf11_params.Values;

pub const default_heap_entries: usize = 4096;
pub const inline_fallback_entries: usize = 16;
const valid_key_bit: u64 = @as(u64, 1) << 63;
const hash_multiplier: u64 = 0x9E37_79B9_7F4A_7C15;

pub const sf_flag_one_bishop_each: u8 = 1 << 0;
pub const sf_flag_pure_ocb: u8 = 1 << 1;
pub const sf_flag_pure_rook_each: u8 = 1 << 2;
pub const sf_flag_single_queen: u8 = 1 << 3;

pub const MaterialInfo = struct {
    npm: [2]u16 = @splat(0),
    imbalance: i32 = 0,
    factor: [2]u8 = .{ 64, 64 },
    phase: u8 = 0,
    queens_mask: u2 = 0,
    phase_bucket: u3 = 0,
    total_pawns: u8 = 0,
    endgame_dispatch: endgame.DispatchKind = .none,
    sf_flags: u8 = 0,
    single_queen_sf: u8 = 64,
    pawn_sf: [2]u8 = .{ 64, 64 },
    pawn_count: [2]u8 = .{ 0, 0 },
};

/// 32-byte lossless material cache entry (2 entries per 64-byte cache line).
pub const MaterialEntry = extern struct {
    key: u64 = 0,
    imbalance: i32 = 0,
    npm: [2]u16 = .{ 0, 0 },
    factor: [2]u8 = .{ 64, 64 },
    phase: u8 = 0,
    queens_mask: u8 = 0,
    phase_bucket: u8 = 0,
    total_pawns: u8 = 0,
    endgame_dispatch: endgame.DispatchKind = .none,
    sf_flags: u8 = 0,
    single_queen_sf: u8 = 64,
    pawn_sf: [2]u8 = .{ 64, 64 },
    pawn_count: [2]u8 = .{ 0, 0 },
    _pad: [3]u8 = .{ 0, 0, 0 },

    pub inline fn toInfo(self: *const MaterialEntry) MaterialInfo {
        return .{
            .npm = self.npm,
            .imbalance = self.imbalance,
            .factor = self.factor,
            .phase = self.phase,
            .queens_mask = @truncate(self.queens_mask),
            .phase_bucket = @truncate(self.phase_bucket),
            .total_pawns = self.total_pawns,
            .endgame_dispatch = self.endgame_dispatch,
            .sf_flags = self.sf_flags,
            .single_queen_sf = self.single_queen_sf,
            .pawn_sf = self.pawn_sf,
            .pawn_count = self.pawn_count,
        };
    }

    pub inline fn fromInfo(key: u64, info: MaterialInfo) MaterialEntry {
        return .{
            .key = key,
            .imbalance = info.imbalance,
            .npm = info.npm,
            .factor = info.factor,
            .phase = info.phase,
            .queens_mask = info.queens_mask,
            .phase_bucket = info.phase_bucket,
            .total_pawns = info.total_pawns,
            .endgame_dispatch = info.endgame_dispatch,
            .sf_flags = info.sf_flags,
            .single_queen_sf = info.single_queen_sf,
            .pawn_sf = info.pawn_sf,
            .pawn_count = info.pawn_count,
        };
    }
};

comptime {
    std.debug.assert(@sizeOf(MaterialEntry) == 32);
}

/// Packs all 10 non-king piece counts into a lossless 40-bit signature with
/// bit 63 set as a non-zero validity tag. Returns `null` if any piece count is
/// `>= 16` (unreachable in legal chess, handled via inline fallback).
pub inline fn materialSignature(pos: *const position.Position) ?u64 {
    const c = &pos.physical.piece_count;
    const wp: u64 = c[types.Piece.white_pawn.index()];
    const wn: u64 = c[types.Piece.white_knight.index()];
    const wb: u64 = c[types.Piece.white_bishop.index()];
    const wr: u64 = c[types.Piece.white_rook.index()];
    const wq: u64 = c[types.Piece.white_queen.index()];
    const bp: u64 = c[types.Piece.black_pawn.index()];
    const bn: u64 = c[types.Piece.black_knight.index()];
    const bb: u64 = c[types.Piece.black_bishop.index()];
    const br: u64 = c[types.Piece.black_rook.index()];
    const bq: u64 = c[types.Piece.black_queen.index()];
    if (((wp | wn | wb | wr | wq | bp | bn | bb | br | bq) & 0xF0) != 0) return null;
    const sig = wp | (wn << 4) | (wb << 8) | (wr << 12) | (wq << 16) |
        (bp << 20) | (bn << 24) | (bb << 28) | (br << 32) | (bq << 36);
    return sig | valid_key_bit;
}

/// Worker-owned material cache with a 16-entry (`512 B`) inline fallback for
/// stack unit tests and heap-allocated 4,096-entry (`128 KiB`) storage for
/// search workers and bench.
pub const MaterialTable = struct {
    heap: ?[]align(64) MaterialEntry = null,
    inline_storage: [inline_fallback_entries]MaterialEntry align(64) = @splat(.{}),

    pub fn initHeap(self: *MaterialTable, allocator: std.mem.Allocator) !void {
        if (self.heap != null) return;
        const slice = try allocator.alignedAlloc(MaterialEntry, .@"64", default_heap_entries);
        @memset(slice, .{});
        self.heap = slice;
    }

    pub fn deinit(self: *MaterialTable, allocator: std.mem.Allocator) void {
        if (self.heap) |slice| {
            allocator.free(slice);
            self.heap = null;
        }
    }

    pub fn clear(self: *MaterialTable) void {
        if (self.heap) |slice| {
            @memset(slice, .{});
        } else {
            @memset(&self.inline_storage, .{});
        }
    }

    pub inline fn entries(self: *MaterialTable) []MaterialEntry {
        return if (self.heap) |slice| slice else &self.inline_storage;
    }

    pub inline fn slot(self: *MaterialTable, key: u64) *MaterialEntry {
        const buf = self.entries();
        const mask = buf.len - 1;
        const idx: usize = @intCast(((key *% hash_multiplier) >> 48) & mask);
        return &buf[idx];
    }

    pub fn probe(self: *MaterialTable, pos: *const position.Position, p: *const Values) MaterialInfo {
        // Custom parameter vectors bypass the default-weight cache so Phase D
        // or mutation tests never read stale imbalance values.
        if (p != &sf11_params.defaults) {
            @branchHint(.unlikely);
            return computeMaterialInfo(pos, p);
        }
        const key = materialSignature(pos) orelse {
            @branchHint(.unlikely);
            return computeMaterialInfo(pos, p);
        };
        const entry = self.slot(key);
        if (entry.key == key) {
            return entry.toInfo();
        }
        const info = computeMaterialInfo(pos, p);
        entry.* = MaterialEntry.fromInfo(key, info);
        return info;
    }
};

inline fn pieceCount(pos: *const position.Position, side: types.Color, pt: types.PieceType) i32 {
    return pos.physical.piece_count[types.Piece.make(side, pt).index()];
}

fn imbalanceSide(comptime us: usize, pc: [2][6]i32, p: *const Values) i32 {
    const them: usize = us ^ 1;
    var bonus: i32 = 0;
    inline for (0..6) |pt1| {
        const c1 = pc[us][pt1];
        if (c1 != 0) {
            var v: i32 = @as(i32, p.quadratic_ours[pt1][pt1]) * c1;
            inline for (0..pt1) |pt2| {
                v += @as(i32, p.quadratic_ours[pt1][pt2]) * pc[us][pt2] +
                    @as(i32, p.quadratic_theirs[pt1][pt2]) * pc[them][pt2];
            }
            bonus += c1 * v;
        }
    }
    return bonus;
}

/// Computes `MaterialInfo` inline from `pos.physical.piece_count` with zero
/// `PositionState` growth and zero allocations.
pub fn computeMaterialInfo(pos: *const position.Position, p: *const Values) MaterialInfo {
    const s = sf11_params.structure_defaults;

    const wp = pieceCount(pos, .white, .pawn);
    const wn = pieceCount(pos, .white, .knight);
    const wb = pieceCount(pos, .white, .bishop);
    const wr = pieceCount(pos, .white, .rook);
    const wq = pieceCount(pos, .white, .queen);

    const bp = pieceCount(pos, .black, .pawn);
    const bn = pieceCount(pos, .black, .knight);
    const bb = pieceCount(pos, .black, .bishop);
    const br = pieceCount(pos, .black, .rook);
    const bq = pieceCount(pos, .black, .queen);

    const npm_w: i32 = wn * sf11_params.npm_ref[1] +
        wb * sf11_params.npm_ref[2] +
        wr * sf11_params.npm_ref[3] +
        wq * sf11_params.npm_ref[4];
    const npm_b: i32 = bn * sf11_params.npm_ref[1] +
        bb * sf11_params.npm_ref[2] +
        br * sf11_params.npm_ref[3] +
        bq * sf11_params.npm_ref[4];

    const npm_clamped: i32 = std.math.clamp(npm_w + npm_b, s.endgame_limit, s.midgame_limit);
    const ph: u8 = @intCast(@divTrunc((npm_clamped - s.endgame_limit) * 128, s.midgame_limit - s.endgame_limit));

    const bishop_val: i32 = sf11_params.npm_ref[2];
    const rook_val: i32 = sf11_params.npm_ref[3];

    var factor = [2]u8{ 64, 64 };
    if (wp == 0 and npm_w - npm_b <= bishop_val) {
        factor[0] = if (npm_w < rook_val)
            s.sf_pawnless_draw
        else if (npm_b <= bishop_val)
            s.sf_pawnless_small
        else
            s.sf_pawnless_medium;
    }
    if (bp == 0 and npm_b - npm_w <= bishop_val) {
        factor[1] = if (npm_b < rook_val)
            s.sf_pawnless_draw
        else if (npm_w <= bishop_val)
            s.sf_pawnless_small
        else
            s.sf_pawnless_medium;
    }

    const pc = [2][6]i32{
        .{ @intFromBool(wb > 1), wp, wn, wb, wr, wq },
        .{ @intFromBool(bb > 1), bp, bn, bb, br, bq },
    };
    const imb = @divTrunc(imbalanceSide(0, pc, p) - imbalanceSide(1, pc, p), 16);

    const queens_mask: u2 = @as(u2, @intFromBool(wq > 0)) | (@as(u2, @intFromBool(bq > 0)) << 1);
    const phase_bucket: u3 = @intCast(@min(@as(u16, ph) >> 4, 7));

    var sf_flags: u8 = 0;
    if (wb == 1 and bb == 1) {
        sf_flags |= sf_flag_one_bishop_each;
        if (npm_w == bishop_val and npm_b == bishop_val) {
            sf_flags |= sf_flag_pure_ocb;
        }
    }
    if (npm_w == rook_val and npm_b == rook_val) {
        sf_flags |= sf_flag_pure_rook_each;
    }
    var single_queen_sf: u8 = 64;
    if (wq + bq == 1) {
        sf_flags |= sf_flag_single_queen;
        const opp_minors: i32 = if (wq == 1) bb + bn else wb + wn;
        single_queen_sf = @intCast(@min(@as(i32, 255), s.sf_queen_single_base + s.sf_queen_single_minor * opp_minors));
    }
    const pawn_sf_w: u8 = @intCast(@min(@as(i32, 64), s.sf_low_pawn_base + s.sf_low_pawn_per_pawn * wp));
    const pawn_sf_b: u8 = @intCast(@min(@as(i32, 64), s.sf_low_pawn_base + s.sf_low_pawn_per_pawn * bp));

    const eg_dispatch = endgame.classifyMaterial(
        @intCast(wp),
        @intCast(wn),
        @intCast(wb),
        @intCast(wr),
        @intCast(wq),
        @intCast(bp),
        @intCast(bn),
        @intCast(bb),
        @intCast(br),
        @intCast(bq),
    );

    return .{
        .npm = .{
            @intCast(@min(npm_w, std.math.maxInt(u16))),
            @intCast(@min(npm_b, std.math.maxInt(u16))),
        },
        .imbalance = imb,
        .factor = factor,
        .phase = ph,
        .queens_mask = queens_mask,
        .phase_bucket = phase_bucket,
        .total_pawns = @intCast(wp + bp),
        .endgame_dispatch = eg_dispatch,
        .sf_flags = sf_flags,
        .single_queen_sf = single_queen_sf,
        .pawn_sf = .{ pawn_sf_w, pawn_sf_b },
        .pawn_count = .{ @intCast(wp), @intCast(bp) },
    };
}

fn buildDefaultPsqTable() [16][64]sf11_params.Score2 {
    @setEvalBranchQuota(20_000);
    const p = sf11_params.defaults;
    var table: [16][64]sf11_params.Score2 = @splat(@splat(.{}));
    inline for ([_]types.PieceType{ .pawn, .knight, .bishop, .rook, .queen, .king }) |pt| {
        const pt_idx = pt.index() - 1;
        const val_mg: i32 = p.piece_mg[pt_idx];
        const val_eg: i32 = p.piece_eg[pt_idx];
        const w_idx = types.Piece.make(.white, pt).index();
        const b_idx = types.Piece.make(.black, pt).index();
        for (0..64) |sq| {
            table[w_idx][sq] = .{
                .mg = @intCast(val_mg + p.pst_mg[pt_idx][sq]),
                .eg = @intCast(val_eg + p.pst_eg[pt_idx][sq]),
            };
            const rel_sq = sq ^ 56;
            table[b_idx][sq] = .{
                .mg = @intCast(-(val_mg + p.pst_mg[pt_idx][rel_sq])),
                .eg = @intCast(-(val_eg + p.pst_eg[pt_idx][rel_sq])),
            };
        }
    }
    return table;
}

/// Comptime White-POV signed material+PST lookup (`[piece.index()][sq.index()]`)
/// for default weights (`Black` negated, `.none` zero), 4 KiB L1-compact.
pub const default_psq_table: [16][64]sf11_params.Score2 = buildDefaultPsqTable();

/// Computes exact `sf_11` `psq_score` (material + 64-square PST) from White's POV
/// in separate 32-bit `mg`/`eg` accumulators.
pub fn computePsq(pos: *const position.Position, p: *const Values) Tapered {
    var total: Tapered = .{};
    if (p == &sf11_params.defaults) {
        var occ = pos.physical.occupied();
        while (occ != 0) {
            const sq: usize = @intCast(@ctz(occ));
            occ &= occ - 1;
            const piece = pos.physical.board[sq];
            total.addScore2(default_psq_table[piece.index()][sq]);
        }
        return total;
    }
    inline for ([_]types.PieceType{ .pawn, .knight, .bishop, .rook, .queen, .king }) |pt| {
        const pt_idx = pt.index() - 1;
        const val_mg: i32 = p.piece_mg[pt_idx];
        const val_eg: i32 = p.piece_eg[pt_idx];

        var wb = pos.physical.pieces(.white, pt);
        while (wb != 0) {
            const sq: usize = @intCast(@ctz(wb));
            wb &= wb - 1;
            total.mg += val_mg + p.pst_mg[pt_idx][sq];
            total.eg += val_eg + p.pst_eg[pt_idx][sq];
        }

        var bb = pos.physical.pieces(.black, pt);
        while (bb != 0) {
            const sq: usize = @intCast(@ctz(bb));
            bb &= bb - 1;
            const rel_sq = sq ^ 56;
            total.mg -= val_mg + p.pst_mg[pt_idx][rel_sq];
            total.eg -= val_eg + p.pst_eg[pt_idx][rel_sq];
        }
    }
    return total;
}

test "MaterialTable layout, lifecycle, KvK validity, and >=16-piece synthetic fallback" {
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(MaterialEntry));
    var table: MaterialTable = .{};
    try std.testing.expectEqual(@as(usize, inline_fallback_entries), table.entries().len);
    try table.initHeap(std.testing.allocator);
    defer table.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, default_heap_entries), table.entries().len);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(table.entries().ptr) % 64);

    // KvK must not collide with zero-initialized empty table entries.
    var kvk_root: position.PositionState = .{};
    var kvk = position.Position.initEmpty(&kvk_root);
    kvk.physical.piece_count[types.Piece.white_king.index()] = 1;
    kvk.physical.piece_count[types.Piece.black_king.index()] = 1;
    try std.testing.expect(materialSignature(&kvk) != null);
    const kvk_expected = computeMaterialInfo(&kvk, &sf11_params.defaults);
    try std.testing.expectEqual(kvk_expected, table.probe(&kvk, &sf11_params.defaults));
    try std.testing.expectEqual(kvk_expected, table.probe(&kvk, &sf11_params.defaults));

    // Synthetic >=16-piece overflow must cleanly fall back to inline compute.
    var syn_root: position.PositionState = .{};
    var syn = position.Position.initEmpty(&syn_root);
    syn.physical.piece_count[types.Piece.white_king.index()] = 1;
    syn.physical.piece_count[types.Piece.black_king.index()] = 1;
    syn.physical.piece_count[types.Piece.white_pawn.index()] = 16;
    try std.testing.expect(materialSignature(&syn) == null);
    try std.testing.expectEqual(
        computeMaterialInfo(&syn, &sf11_params.defaults),
        table.probe(&syn, &sf11_params.defaults),
    );
    table.clear();
}
