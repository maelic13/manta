//! Feature-Vector Schema v2 (`manta-eval-vector-v2` / `manta-eval-surface-v2`)
//! parameter catalog, zero-overhead sparse `FeatureRecorder`, `RowMeta`, and
//! exact played-score reconstruction (`played_hash == served_hash`) for `sf_11`.
const std = @import("std");
const attacks = @import("../chess/attacks.zig");
const position = @import("../chess/position.zig");
const types = @import("../chess/types.zig");
const endgame = @import("endgame.zig");
const sf11 = @import("sf11.zig");
const sf11_material = @import("sf11_material.zig");
const sf11_params = @import("sf11_params.zig");
const sf11_pawns = @import("sf11_pawns.zig");
const sf11_terms = @import("sf11_terms.zig");

const Bitboard = types.Bitboard;
const Tapered = sf11_params.Tapered;
const Values = sf11_params.Values;

pub const vector_schema_version = "manta-eval-vector-v2";
pub const surface_schema_version = "manta-eval-surface-v2";

pub const SlotId = u16;
pub const max_sparse_entries: usize = 2_048;

pub const Lane = enum {
    mg,
    eg,
    scalar_post_taper,
    knob_imbalance,
    knob_king_danger,
    knob_space,
    structure_const,
    regime_bucket,
};

pub const SlotClass = enum {
    free,
    fixed,
    excluded,
};

pub const FitStage = enum {
    linear_texel,
    nonlinear_spsa,
    spsa_only,
    none,
};

pub const Anchor = enum {
    none,
    mean_group,
    zero_prior,
};

pub const GroupSpec = struct {
    name: []const u8,
    base_slot: SlotId,
    len: u16,
    lane: Lane,
    default_class: SlotClass,
    fit_stage: FitStage,
    anchor: Anchor,
    min_support: u16,
};

pub const SparseEntry = struct {
    slot: SlotId,
    count: i16,
};

pub const Snapshot = struct {
    entries: [max_sparse_entries]SparseEntry = undefined,
    len: usize = 0,
    overflowed: bool = false,

    pub fn clear(self: *Snapshot) void {
        self.len = 0;
        self.overflowed = false;
    }

    pub fn add(self: *Snapshot, slot: SlotId, delta: i32) void {
        if (delta == 0) return;
        for (self.entries[0..self.len]) |*entry| {
            if (entry.slot == slot) {
                entry.count = @intCast(@as(i32, entry.count) + delta);
                return;
            }
        }
        if (self.len == self.entries.len) {
            self.overflowed = true;
            return;
        }
        self.entries[self.len] = .{
            .slot = slot,
            .count = @intCast(delta),
        };
        self.len += 1;
    }

    pub fn slice(self: *const Snapshot) []const SparseEntry {
        return self.entries[0..self.len];
    }
};

pub const EndgameMode = enum(u2) {
    none = 0,
    value = 1,
    scale = 2,
};

pub const RowMeta = struct {
    phase: u8 = 0,
    npm: [2]u16 = .{ 0, 0 },
    phase_bucket: u3 = 0,
    queens_mask: u2 = 0,
    king_wing: [2]u1 = .{ 0, 0 },
    lazy_exit: u8 = 0,
    complexity: i32 = 0,
    mg_pre_win: i32 = 0,
    eg_pre_win: i32 = 0,
    strong_side: u1 = 0,
    material_sf: u8 = 64,
    general_sf: i32 = 64,
    applied_sf: i32 = 64,
    endgame_mode: EndgameMode = .none,
    rule50: u16 = 0,
    stm: u1 = 0,
    /// Nonlinear residuals per stage:
    /// [0] = polynomial material imbalance
    /// [1] = king danger quadratic/linear penalty (`-kd^2/4096`, `-kd/16`)
    /// [2] = space (`mg` only)
    rest_mg: [3]i32 = .{ 0, 0, 0 },
    rest_eg: [3]i32 = .{ 0, 0, 0 },
    unwinnable_clamped: bool = false,
    undamped_cp: i32 = 0,
    served_cp: i32 = 0,
};

pub const FeatureRecorder = struct {
    served_snapshot: Snapshot = .{},
    full_snapshot: Snapshot = .{},
    has_full_snapshot: bool = false,
    record_full: bool = false,
    meta: RowMeta = .{},
    meta_full_mg_pre_win: i32 = 0,
    meta_full_eg_pre_win: i32 = 0,
    meta_full_rest_mg: [3]i32 = .{ 0, 0, 0 },
    meta_full_rest_eg: [3]i32 = .{ 0, 0, 0 },

    pub fn init(record_full: bool) FeatureRecorder {
        return .{ .record_full = record_full };
    }

    pub fn reset(self: *FeatureRecorder) void {
        self.served_snapshot.clear();
        self.full_snapshot.clear();
        self.has_full_snapshot = false;
        self.meta = .{};
        self.meta_full_mg_pre_win = 0;
        self.meta_full_eg_pre_win = 0;
        self.meta_full_rest_mg = .{ 0, 0, 0 };
        self.meta_full_rest_eg = .{ 0, 0, 0 };
    }
};

// ---------------------------------------------------------------------------
// Comptime Dense Slot Catalog (Single Authoritative Source: sf11_params.Values)
// ---------------------------------------------------------------------------

const GroupDef = struct {
    name: []const u8,
    len: u16,
    lane: Lane,
    default_class: SlotClass,
    fit_stage: FitStage,
    anchor: Anchor,
    min_support: u16,
};

const linear_group_defs = [_]GroupDef{
    // Material gauges (10: P..Q mg/eg; PST means fold into material at bake)
    .{ .name = "piece_mg", .len = 5, .lane = .mg, .default_class = .fixed, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "piece_eg", .len = 5, .lane = .eg, .default_class = .fixed, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // 64-sq PSTs (6 * 64 = 384 mg + 384 eg)
    .{ .name = "pst_mg", .len = 384, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "pst_eg", .len = 384, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    // Pawn scalars (7 mg + 7 eg: backward, doubled, isolated, weak_lever, weak_unopposed, blocked_pawn[0..2])
    .{ .name = "pawn_scalars_mg", .len = 7, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "pawn_scalars_eg", .len = 7, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // 72-cell linearized Connected (72 mg + 72 eg)
    .{ .name = "connected_mg", .len = 72, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "connected_eg", .len = 72, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // Shelter & storm
    .{ .name = "shelter_strength", .len = 28, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "unblocked_storm", .len = 28, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "blocked_storm_mg", .len = 7, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "blocked_storm_eg", .len = 7, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "king_pawn_distance_eg", .len = 1, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // Mobility (9 + 14 + 15 + 28 = 66 mg + 66 eg)
    .{ .name = "mobility_knight_mg", .len = 9, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_knight_eg", .len = 9, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_bishop_mg", .len = 14, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_bishop_eg", .len = 14, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_rook_mg", .len = 15, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_rook_eg", .len = 15, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_queen_mg", .len = 28, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    .{ .name = "mobility_queen_eg", .len = 28, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .mean_group, .min_support = 20 },
    // Piece bonuses/penalties (18 mg + 18 eg)
    .{ .name = "piece_terms_mg", .len = 18, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "piece_terms_eg", .len = 18, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // King flank linear terms (2 mg + 2 eg: flank_attacks, pawnless_flank)
    .{ .name = "king_flank_mg", .len = 2, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "king_flank_eg", .len = 2, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // Threats (20 mg + 20 eg: 6 minor + 6 rook + 8 scalar threats)
    .{ .name = "threats_mg", .len = 20, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "threats_eg", .len = 20, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // Passed pawns: rank (7), file (1), king prox (20+20+20 eg), free path (32 mg + 32 eg)
    .{ .name = "passed_rank_mg", .len = 7, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_rank_eg", .len = 7, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_file_mg", .len = 1, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_file_eg", .len = 1, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_king_them_eg", .len = 20, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_king_us_eg", .len = 20, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_king_us2_eg", .len = 20, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_free_mg", .len = 32, .lane = .mg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    .{ .name = "passed_free_eg", .len = 32, .lane = .eg, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
    // Post-taper scalar tempo
    .{ .name = "tempo", .len = 1, .lane = .scalar_post_taper, .default_class = .free, .fit_stage = .linear_texel, .anchor = .none, .min_support = 20 },
};

const knob_group_defs = [_]GroupDef{
    // 59 nonlinear knobs
    .{ .name = "quadratic_ours", .len = 21, .lane = .knob_imbalance, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
    .{ .name = "quadratic_theirs", .len = 15, .lane = .knob_imbalance, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
    .{ .name = "king_attack_weights", .len = 4, .lane = .knob_king_danger, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
    .{ .name = "safe_check", .len = 8, .lane = .knob_king_danger, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
    .{ .name = "king_danger_weights", .len = 10, .lane = .knob_king_danger, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
    .{ .name = "space_weight", .len = 1, .lane = .knob_space, .default_class = .free, .fit_stage = .nonlinear_spsa, .anchor = .none, .min_support = 0 },
};

const structure_group_defs = [_]GroupDef{
    // All structure constants inventoried explicitly (zero hidden magic numbers)
    .{ .name = "phase_limits", .len = 2, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "lazy_space_thresholds", .len = 3, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "npm_ref", .len = 4, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "king_danger_divisors", .len = 3, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "complexity_consts", .len = 9, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "general_scale_consts", .len = 9, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "material_pawnless_consts", .len = 3, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "shelter_base_consts", .len = 2, .lane = .structure_const, .default_class = .fixed, .fit_stage = .spsa_only, .anchor = .none, .min_support = 0 },
    .{ .name = "gauge_and_clamp", .len = 2, .lane = .structure_const, .default_class = .fixed, .fit_stage = .none, .anchor = .none, .min_support = 0 },
};

pub const all_group_count: usize = linear_group_defs.len + knob_group_defs.len + structure_group_defs.len;

pub const groups: [all_group_count]GroupSpec = blk: {
    var out: [all_group_count]GroupSpec = undefined;
    var cursor: u16 = 0;
    var idx: usize = 0;
    for (linear_group_defs ++ knob_group_defs ++ structure_group_defs) |def| {
        out[idx] = .{
            .name = def.name,
            .base_slot = cursor,
            .len = def.len,
            .lane = def.lane,
            .default_class = def.default_class,
            .fit_stage = def.fit_stage,
            .anchor = def.anchor,
            .min_support = def.min_support,
        };
        cursor += def.len;
        idx += 1;
    }
    break :blk out;
};

pub fn groupBase(comptime name: []const u8) SlotId {
    inline for (groups) |g| {
        if (comptime std.mem.eql(u8, g.name, name)) return g.base_slot;
    }
    @compileError("Unknown sf11_fit group: " ++ name);
}

pub const linear_slot_count: usize = blk: {
    var total: usize = 0;
    for (linear_group_defs) |def| total += def.len;
    break :blk total;
};

pub const knob_slot_count: usize = blk: {
    var total: usize = 0;
    for (knob_group_defs) |def| total += def.len;
    break :blk total;
};

pub const structure_slot_count: usize = blk: {
    var total: usize = 0;
    for (structure_group_defs) |def| total += def.len;
    break :blk total;
};

pub const total_slot_count: usize = linear_slot_count + knob_slot_count + structure_slot_count;

comptime {
    std.debug.assert(knob_slot_count == 59);
    std.debug.assert(total_slot_count < 65_536);
}

/// Comptime-built per-slot lane lookup for O(1) played-score dot products.
pub const slot_lanes: [total_slot_count]Lane = blk: {
    @setEvalBranchQuota(10_000);
    var out: [total_slot_count]Lane = undefined;
    for (groups) |g| {
        for (0..g.len) |off| {
            out[g.base_slot + off] = g.lane;
        }
    }
    break :blk out;
};

/// Returns whether a linear slot is fixed (pre-anchored SVD null direction or
/// unreachable board geometry) rather than a free fitting coordinate.
pub fn isSlotFixed(slot: SlotId) bool {
    // Material gauge slots (10)
    if (slot < groupBase("pst_mg")) return true;
    // Pawn PST ranks 1 & 8 (a1..h1 = 0..7, a8..h8 = 56..63) in both MG and EG (32 slots)
    const pst_mg_base = groupBase("pst_mg");
    if (slot >= pst_mg_base and slot < pst_mg_base + 64) {
        const sq = slot - pst_mg_base;
        if (sq < 8 or sq >= 56) return true;
    }
    const pst_eg_base = groupBase("pst_eg");
    if (slot >= pst_eg_base and slot < pst_eg_base + 64) {
        const sq = slot - pst_eg_base;
        if (sq < 8 or sq >= 56) return true;
    }
    // Unreachable Connected cells (25 mg + 25 eg = 50 slots)
    const conn_mg_base = groupBase("connected_mg");
    if (slot >= conn_mg_base and slot < conn_mg_base + 72) {
        if (!sf11_params.connectedCellReachable(slot - conn_mg_base)) return true;
    }
    const conn_eg_base = groupBase("connected_eg");
    if (slot >= conn_eg_base and slot < conn_eg_base + 72) {
        if (!sf11_params.connectedCellReachable(slot - conn_eg_base)) return true;
    }
    // BlockedStorm ranks 0 & 1 (4 slots)
    const bs_mg_base = groupBase("blocked_storm_mg");
    if (slot >= bs_mg_base and slot < bs_mg_base + 2) return true;
    const bs_eg_base = groupBase("blocked_storm_eg");
    if (slot >= bs_eg_base and slot < bs_eg_base + 2) return true;
    // Threats index 0 (NO_PIECE_TYPE) in ThreatByMinor and ThreatByRook (4 slots)
    const thr_mg_base = groupBase("threats_mg");
    if (slot == thr_mg_base or slot == thr_mg_base + 6) return true;
    const thr_eg_base = groupBase("threats_eg");
    if (slot == thr_eg_base or slot == thr_eg_base + 6) return true;
    // PassedRank rank 0 (2 slots)
    if (slot == groupBase("passed_rank_mg") or slot == groupBase("passed_rank_eg")) return true;
    // PassedKingUs2 rank 7 (`ri == 3`, indices 15..19, 5 slots)
    const pku2_base = groupBase("passed_king_us2_eg");
    if (slot >= pku2_base + 15 and slot < pku2_base + 20) return true;
    // Structure constants
    if (slot >= linear_slot_count + knob_slot_count) return true;
    return false;
}

/// Extracts the complete dense integer parameter vector (linear + 59 knobs +
/// structure constants) from `sf11_params.Values`.
pub fn packVector(p: *const Values) [total_slot_count]i32 {
    const s = sf11_params.structure_defaults;
    var v: [total_slot_count]i32 = @splat(0);

    // Linear material & PSTs
    for (0..5) |i| {
        v[groupBase("piece_mg") + i] = p.piece_mg[i];
        v[groupBase("piece_eg") + i] = p.piece_eg[i];
    }
    for (0..6) |pt| {
        for (0..64) |sq| {
            v[groupBase("pst_mg") + pt * 64 + sq] = p.pst_mg[pt][sq];
            v[groupBase("pst_eg") + pt * 64 + sq] = p.pst_eg[pt][sq];
        }
    }

    // Pawn scalars
    const ps_mg = groupBase("pawn_scalars_mg");
    const ps_eg = groupBase("pawn_scalars_eg");
    const pawn_scalars = [7]sf11_params.Score2{
        p.backward,       p.doubled,         p.isolated,        p.weak_lever,
        p.weak_unopposed, p.blocked_pawn[0], p.blocked_pawn[1],
    };
    for (pawn_scalars, 0..) |sc, i| {
        v[ps_mg + i] = sc.mg;
        v[ps_eg + i] = sc.eg;
    }

    // Connected 72
    for (0..72) |i| {
        v[groupBase("connected_mg") + i] = p.connected_mg[i];
        v[groupBase("connected_eg") + i] = p.connected_eg[i];
    }

    // Shelter / storm
    for (0..4) |d| {
        for (0..7) |r| {
            v[groupBase("shelter_strength") + d * 7 + r] = p.shelter_strength[d][r];
            v[groupBase("unblocked_storm") + d * 7 + r] = p.unblocked_storm[d][r];
        }
    }
    for (0..7) |r| {
        v[groupBase("blocked_storm_mg") + r] = p.blocked_storm[r].mg;
        v[groupBase("blocked_storm_eg") + r] = p.blocked_storm[r].eg;
    }
    v[groupBase("king_pawn_distance_eg")] = p.king_pawn_distance_eg;

    // Mobility
    for (0..9) |i| {
        v[groupBase("mobility_knight_mg") + i] = p.mobility_knight[i].mg;
        v[groupBase("mobility_knight_eg") + i] = p.mobility_knight[i].eg;
    }
    for (0..14) |i| {
        v[groupBase("mobility_bishop_mg") + i] = p.mobility_bishop[i].mg;
        v[groupBase("mobility_bishop_eg") + i] = p.mobility_bishop[i].eg;
    }
    for (0..15) |i| {
        v[groupBase("mobility_rook_mg") + i] = p.mobility_rook[i].mg;
        v[groupBase("mobility_rook_eg") + i] = p.mobility_rook[i].eg;
    }
    for (0..28) |i| {
        v[groupBase("mobility_queen_mg") + i] = p.mobility_queen[i].mg;
        v[groupBase("mobility_queen_eg") + i] = p.mobility_queen[i].eg;
    }

    // Piece terms (18)
    const piece_terms = [18]sf11_params.Score2{
        p.king_protector[0],  p.king_protector[1], p.outpost[0],           p.outpost[1],
        p.rook_on_file[0],    p.rook_on_file[1],   p.bad_outpost,          p.bishop_on_king_ring,
        p.bishop_pawns,       p.bishop_xray_pawns, p.long_diagonal_bishop, p.minor_behind_pawn,
        p.queen_infiltration, p.reachable_outpost, p.rook_on_king_ring,    p.rook_on_queen_file,
        p.trapped_rook,       p.weak_queen,
    };
    for (piece_terms, 0..) |sc, i| {
        v[groupBase("piece_terms_mg") + i] = sc.mg;
        v[groupBase("piece_terms_eg") + i] = sc.eg;
    }

    // King flank (2)
    v[groupBase("king_flank_mg") + 0] = p.flank_attacks.mg;
    v[groupBase("king_flank_eg") + 0] = p.flank_attacks.eg;
    v[groupBase("king_flank_mg") + 1] = p.pawnless_flank.mg;
    v[groupBase("king_flank_eg") + 1] = p.pawnless_flank.eg;

    // Threats (20)
    const thr_mg = groupBase("threats_mg");
    const thr_eg = groupBase("threats_eg");
    for (0..6) |i| {
        v[thr_mg + i] = p.threat_by_minor[i].mg;
        v[thr_eg + i] = p.threat_by_minor[i].eg;
        v[thr_mg + 6 + i] = p.threat_by_rook[i].mg;
        v[thr_eg + 6 + i] = p.threat_by_rook[i].eg;
    }
    const threat_scalars = [8]sf11_params.Score2{
        p.hanging,        p.knight_on_queen,     p.restricted_piece,    p.slider_on_queen,
        p.threat_by_king, p.threat_by_pawn_push, p.threat_by_safe_pawn, p.weak_queen_protection,
    };
    for (threat_scalars, 0..) |sc, i| {
        v[thr_mg + 12 + i] = sc.mg;
        v[thr_eg + 12 + i] = sc.eg;
    }

    // Passed pawns
    for (0..7) |r| {
        v[groupBase("passed_rank_mg") + r] = p.passed_rank[r].mg;
        v[groupBase("passed_rank_eg") + r] = p.passed_rank[r].eg;
    }
    v[groupBase("passed_file_mg")] = p.passed_file.mg;
    v[groupBase("passed_file_eg")] = p.passed_file.eg;
    for (0..4) |ri| {
        for (0..5) |di| {
            v[groupBase("passed_king_them_eg") + ri * 5 + di] = p.passed_king_them_eg[ri][di];
            v[groupBase("passed_king_us_eg") + ri * 5 + di] = p.passed_king_us_eg[ri][di];
            v[groupBase("passed_king_us2_eg") + ri * 5 + di] = p.passed_king_us2_eg[ri][di];
        }
        for (0..8) |pi| {
            v[groupBase("passed_free_mg") + ri * 8 + pi] = p.passed_free[ri][pi].mg;
            v[groupBase("passed_free_eg") + ri * 8 + pi] = p.passed_free[ri][pi].eg;
        }
    }

    v[groupBase("tempo")] = p.tempo;

    // 59 nonlinear knobs
    var qo: usize = 0;
    for (0..6) |r| {
        for (0..r + 1) |c| {
            v[groupBase("quadratic_ours") + qo] = p.quadratic_ours[r][c];
            qo += 1;
        }
    }
    var qt: usize = 0;
    for (0..6) |r| {
        for (0..r) |c| {
            v[groupBase("quadratic_theirs") + qt] = p.quadratic_theirs[r][c];
            qt += 1;
        }
    }
    for (0..4) |i| v[groupBase("king_attack_weights") + i] = p.king_attack_weights[i];
    for (0..4) |i| {
        v[groupBase("safe_check") + i * 2 + 0] = p.safe_check[i][0];
        v[groupBase("safe_check") + i * 2 + 1] = p.safe_check[i][1];
    }
    const kd_w = [10]i32{
        p.kd_weak_ring,           p.kd_unsafe_checks, p.kd_blockers,        p.kd_king_attacks,
        p.kd_flank_attack_sq_num, p.kd_no_queen,      p.kd_knight_defender, p.kd_shelter_mg_num,
        p.kd_flank_defense,       p.kd_offset,
    };
    for (kd_w, 0..) |val, i| v[groupBase("king_danger_weights") + i] = val;
    v[groupBase("space_weight")] = p.space_weight_num;

    // Structure constants
    v[groupBase("phase_limits") + 0] = s.midgame_limit;
    v[groupBase("phase_limits") + 1] = s.endgame_limit;
    v[groupBase("lazy_space_thresholds") + 0] = s.lazy_threshold_1;
    v[groupBase("lazy_space_thresholds") + 1] = s.lazy_threshold_2;
    v[groupBase("lazy_space_thresholds") + 2] = s.space_threshold;
    for (0..4) |i| v[groupBase("npm_ref") + i] = sf11_params.npm_ref[i + 1];
    v[groupBase("king_danger_divisors") + 0] = s.king_danger_threshold;
    v[groupBase("king_danger_divisors") + 1] = s.king_danger_mg_div;
    v[groupBase("king_danger_divisors") + 2] = s.king_danger_eg_div;
    const comp_c = [9]i32{
        s.complexity_passed,            s.complexity_pawn,         s.complexity_outflanking,
        s.complexity_both_flanks,       s.complexity_infiltration, s.complexity_pawn_only,
        s.complexity_almost_unwinnable, s.complexity_bias,         s.complexity_mg_offset,
    };
    for (comp_c, 0..) |val, i| v[groupBase("complexity_consts") + i] = val;
    const sf_c = [9]i32{
        s.sf_ocb_pure_base,      s.sf_ocb_pure_passer, s.sf_ocb_mixed_base,
        s.sf_ocb_mixed_piece,    s.sf_rook_one_flank,  s.sf_queen_single_base,
        s.sf_queen_single_minor, s.sf_low_pawn_base,   s.sf_low_pawn_per_pawn,
    };
    for (sf_c, 0..) |val, i| v[groupBase("general_scale_consts") + i] = val;
    v[groupBase("material_pawnless_consts") + 0] = s.sf_pawnless_draw;
    v[groupBase("material_pawnless_consts") + 1] = s.sf_pawnless_small;
    v[groupBase("material_pawnless_consts") + 2] = s.sf_pawnless_medium;
    v[groupBase("shelter_base_consts") + 0] = s.shelter_base_mg;
    v[groupBase("shelter_base_consts") + 1] = s.shelter_base_eg;
    v[groupBase("gauge_and_clamp") + 0] = s.conversion_s;
    v[groupBase("gauge_and_clamp") + 1] = s.general_eval_clamp;

    return v;
}

/// Deterministic SHA-256 fingerprint of the default `sf_11` parameter surface
/// (`# root_sha256:` header guard in `manta-eval-vector-v2` files).
pub fn rootSha256Hex() [64]u8 {
    const vec = packVector(&sf11_params.defaults);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(vector_schema_version);
    hasher.update("|");
    hasher.update(surface_schema_version);
    for (vec) |val| {
        const bytes: [4]u8 = @bitCast(std.mem.nativeToLittle(i32, val));
        hasher.update(&bytes);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

// ---------------------------------------------------------------------------
// Recorded Evaluation & Exact Played-Score Reconstruction
// ---------------------------------------------------------------------------

inline fn recordPair(snap: *Snapshot, mg_slot: SlotId, eg_slot: SlotId, count: i32) void {
    snap.add(mg_slot, count);
    snap.add(eg_slot, count);
}

fn recordPsq(snap: *Snapshot, pos: *const position.Position) void {
    inline for ([_]types.PieceType{ .pawn, .knight, .bishop, .rook, .queen, .king }) |pt| {
        const pt_idx = pt.index() - 1;
        var wb = pos.physical.pieces(.white, pt);
        while (wb != 0) {
            const sq: usize = @intCast(@ctz(wb));
            wb &= wb - 1;
            if (pt != .king) {
                snap.add(@intCast(groupBase("piece_mg") + pt_idx), 1);
                snap.add(@intCast(groupBase("piece_eg") + pt_idx), 1);
            }
            snap.add(@intCast(groupBase("pst_mg") + pt_idx * 64 + sq), 1);
            snap.add(@intCast(groupBase("pst_eg") + pt_idx * 64 + sq), 1);
        }
        var bb = pos.physical.pieces(.black, pt);
        while (bb != 0) {
            const sq: usize = @intCast(@ctz(bb));
            bb &= bb - 1;
            const rel_sq = sq ^ 56;
            if (pt != .king) {
                snap.add(@intCast(groupBase("piece_mg") + pt_idx), -1);
                snap.add(@intCast(groupBase("piece_eg") + pt_idx), -1);
            }
            snap.add(@intCast(groupBase("pst_mg") + pt_idx * 64 + rel_sq), -1);
            snap.add(@intCast(groupBase("pst_eg") + pt_idx * 64 + rel_sq), -1);
        }
    }
}

fn recordPawnsSide(snap: *Snapshot, comptime us: types.Color, pos: *const position.Position) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const sign: i32 = if (us == .white) 1 else -1;
    const ps_mg = groupBase("pawn_scalars_mg");
    const ps_eg = groupBase("pawn_scalars_eg");

    const our_pawns = pos.physical.pieces(us, .pawn);
    const their_pawns = pos.physical.pieces(them, .pawn);

    var bb = our_pawns;
    while (bb != 0) {
        const sq: usize = @intCast(@ctz(bb));
        bb &= bb - 1;

        const r = sf11_pawns.relativeRank(us, sq >> 3);
        const s_up: usize = if (us == .white) sq + 8 else sq - 8;
        const s_dn: usize = if (us == .white) sq - 8 else sq + 8;

        const opposed = their_pawns & sf11_pawns.forwardFileBb(us, sq);
        const blocked = their_pawns & (@as(Bitboard, 1) << @intCast(s_up));
        const lever = their_pawns & attacks.pawn[us_idx][sq];
        const lever_push = their_pawns & attacks.pawn[us_idx][s_up];
        const doubled = (our_pawns & (@as(Bitboard, 1) << @intCast(s_dn))) != 0;
        const neighbours = our_pawns & sf11_pawns.adjacentFilesBb(sq & 7);
        const phalanx = neighbours & sf11_pawns.rankBb(sq >> 3);
        const support = neighbours & sf11_pawns.rankBb(s_dn >> 3);
        const backward = (neighbours & sf11_pawns.forwardRanksBb(them, s_up >> 3)) == 0 and
            (lever_push | blocked) != 0;

        if ((support | phalanx) != 0) {
            const idx = sf11_params.connectedIndex(
                r,
                phalanx != 0,
                opposed != 0,
                @intCast(@popCount(support)),
            );
            recordPair(
                snap,
                @intCast(groupBase("connected_mg") + idx),
                @intCast(groupBase("connected_eg") + idx),
                sign,
            );
        } else if (neighbours == 0) {
            if (opposed != 0 and
                (our_pawns & sf11_pawns.forwardFileBb(them, sq)) != 0 and
                (their_pawns & sf11_pawns.adjacentFilesBb(sq & 7)) == 0)
            {
                recordPair(snap, ps_mg + 1, ps_eg + 1, -sign); // doubled
            } else {
                recordPair(snap, ps_mg + 2, ps_eg + 2, -sign); // isolated
                if (opposed == 0) recordPair(snap, ps_mg + 4, ps_eg + 4, -sign); // weak_unopposed
            }
        } else if (backward) {
            recordPair(snap, ps_mg + 0, ps_eg + 0, -sign); // backward
            if (opposed == 0) recordPair(snap, ps_mg + 4, ps_eg + 4, -sign); // weak_unopposed
        }

        if (support == 0) {
            if (doubled) recordPair(snap, ps_mg + 1, ps_eg + 1, -sign);
            if (sf11_pawns.moreThanOne(lever)) recordPair(snap, ps_mg + 3, ps_eg + 3, -sign);
        }

        if (blocked != 0 and r > 3) {
            const off: SlotId = @intCast(5 + (r - 4));
            recordPair(snap, ps_mg + off, ps_eg + off, sign);
        }
    }
}

fn recordShelterForSq(
    snap: *Snapshot,
    comptime us: types.Color,
    pe: *const sf11_pawns.PawnEntry,
    pos: *const position.Position,
    ksq: usize,
) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const them_idx = comptime them.index();
    const sign: i32 = if (us == .white) 1 else -1;

    const pawns_all = pos.physical.by_type[types.PieceType.pawn.index()];
    const b = pawns_all & ~sf11_pawns.forwardRanksBb(them, ksq >> 3);
    const our_pawns = b & pos.physical.by_color[us_idx] & ~pe.pawn_attacks[them_idx];
    const their_pawns = b & pos.physical.by_color[them_idx];

    const center: usize = std.math.clamp(ksq & 7, 1, 6);
    var f: usize = center - 1;
    while (f <= center + 1) : (f += 1) {
        const fb = sf11_pawns.fileBb(f);
        const our_file = our_pawns & fb;
        const our_rank: usize = if (our_file != 0) sf11_pawns.relativeRank(us, sf11_pawns.frontmostSq(them, our_file) >> 3) else 0;
        const their_file = their_pawns & fb;
        const their_rank: usize = if (their_file != 0) sf11_pawns.relativeRank(us, sf11_pawns.frontmostSq(them, their_file) >> 3) else 0;
        const d = sf11_params.edgeDistance(f);

        snap.add(@intCast(groupBase("shelter_strength") + d * 7 + our_rank), sign);
        if (our_rank != 0 and our_rank + 1 == their_rank) {
            recordPair(
                snap,
                @intCast(groupBase("blocked_storm_mg") + their_rank),
                @intCast(groupBase("blocked_storm_eg") + their_rank),
                -sign,
            );
        } else {
            snap.add(@intCast(groupBase("unblocked_storm") + d * 7 + their_rank), -sign);
        }
    }
}

fn recordKingSide(
    snap: *Snapshot,
    ctx: *const sf11_terms.EvalContext,
    comptime us: types.Color,
    p: *const Values,
    rest_mg_kd: *i32,
    rest_eg_kd: *i32,
) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const them_idx = comptime them.index();
    const sign: i32 = if (us == .white) 1 else -1;
    const pos = ctx.pos;

    // Record winning shelter square (exact same choice as doKingSafety)
    const ksq: usize = pos.physical.king_square[us_idx].index();
    const cr = sf11_pawns.castlingFor(us, pos.current.castling_rights);
    var best_sq = ksq;
    var best_shelter = sf11_pawns.evaluateShelter(us, ctx.pe, pos, ksq, p);
    const oo_mask: u8 = if (us == .white) 0b0001 else 0b0100;
    const ooo_mask: u8 = if (us == .white) 0b0010 else 0b1000;
    const g1_sq: usize = if (us == .white) types.Square.g1.index() else types.Square.g8.index();
    const c1_sq: usize = if (us == .white) types.Square.c1.index() else types.Square.c8.index();
    if ((cr & oo_mask) != 0) {
        const cand = sf11_pawns.evaluateShelter(us, ctx.pe, pos, g1_sq, p);
        if (cand.mg > best_shelter.mg) {
            best_shelter = cand;
            best_sq = g1_sq;
        }
    }
    if ((cr & ooo_mask) != 0) {
        const cand = sf11_pawns.evaluateShelter(us, ctx.pe, pos, c1_sq, p);
        if (cand.mg > best_shelter.mg) {
            best_shelter = cand;
            best_sq = c1_sq;
        }
    }
    recordShelterForSq(snap, us, ctx.pe, pos, best_sq);

    var our_pawns = pos.physical.pieces(us, .pawn);
    var min_pawn_dist: i32 = 6;
    if ((our_pawns & attacks.king[ksq]) != 0) {
        min_pawn_dist = 1;
    } else {
        while (our_pawns != 0) {
            const sq: usize = @intCast(@ctz(our_pawns));
            our_pawns &= our_pawns - 1;
            min_pawn_dist = @min(min_pawn_dist, sf11_pawns.chebyshevDist(ksq, sq));
        }
    }
    snap.add(groupBase("king_pawn_distance_eg"), -sign * min_pawn_dist);

    // Linear king flank terms + nonlinear king danger residual
    const camp: Bitboard = if (us == .white)
        ~(sf11_pawns.rankBb(5) | sf11_pawns.rankBb(6) | sf11_pawns.rankBb(7))
    else
        ~(sf11_pawns.rankBb(0) | sf11_pawns.rankBb(1) | sf11_pawns.rankBb(2));
    const kf_camp = sf11_terms.king_flank[ksq & 7] & camp;
    const fb1 = ctx.attacked_by[them_idx][0] & kf_camp;
    const fb2 = fb1 & ctx.attacked_by2[them_idx];
    const king_flank_attack: i32 = @intCast(@popCount(fb1) + @popCount(fb2));

    const kf_mg = groupBase("king_flank_mg");
    const kf_eg = groupBase("king_flank_eg");
    recordPair(snap, kf_mg + 0, kf_eg + 0, -sign * king_flank_attack);
    if ((pos.physical.by_type[types.PieceType.pawn.index()] & sf11_terms.king_flank[ksq & 7]) == 0) {
        recordPair(snap, kf_mg + 1, kf_eg + 1, -sign);
    }

    // Extract exact nonlinear king danger delta = kingSide - shelter - linear_flank
    const full_king = ctx.kingSide(us);
    const shl = ctx.pe.kingSafety(us, pos, p);
    var linear_flank: Tapered = .{};
    linear_flank.subScaled(p.flank_attacks, king_flank_attack);
    if ((pos.physical.by_type[types.PieceType.pawn.index()] & sf11_terms.king_flank[ksq & 7]) == 0) {
        linear_flank.subScore2(p.pawnless_flank);
    }
    // Note shelter_base (5, 5) cancels between White and Black; king_danger delta is exact
    rest_mg_kd.* += sign * (full_king.mg - shl.mg - linear_flank.mg);
    rest_eg_kd.* += sign * (full_king.eg - shl.eg - linear_flank.eg);
}

fn recordPiecesSide(snap: *Snapshot, ctx: *const sf11_terms.EvalContext, comptime us: types.Color, comptime pt: types.PieceType) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const them_idx = comptime them.index();
    const sign: i32 = if (us == .white) 1 else -1;
    const pt_mg = groupBase("piece_terms_mg");
    const pt_eg = groupBase("piece_terms_eg");
    const outpost_ranks: Bitboard = if (us == .white)
        sf11_pawns.rankBb(3) | sf11_pawns.rankBb(4) | sf11_pawns.rankBb(5)
    else
        sf11_pawns.rankBb(4) | sf11_pawns.rankBb(3) | sf11_pawns.rankBb(2);

    const pos = ctx.pos;
    const occ = pos.physical.occupied();
    const all_queens = pos.physical.by_type[types.PieceType.queen.index()];
    const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
    const ksq_us: usize = pos.physical.king_square[us_idx].index();

    var bb_pieces = pos.physical.pieces(us, pt);
    while (bb_pieces != 0) {
        const sq: usize = @intCast(@ctz(bb_pieces));
        bb_pieces &= bb_pieces - 1;
        const sq_enum = types.Square.fromIndex(@intCast(sq));
        const sq_bit: Bitboard = @as(Bitboard, 1) << @intCast(sq);

        var b: Bitboard = switch (pt) {
            .knight => attacks.knight[sq],
            .bishop => attacks.bishop(sq_enum, occ ^ all_queens),
            .rook => attacks.rook(sq_enum, occ ^ all_queens ^ pos.physical.pieces(us, .rook)),
            .queen => attacks.queen(sq_enum, occ),
            else => unreachable,
        };
        if ((ctx.blockers_for_king[us_idx] & sq_bit) != 0) {
            b &= attacks.line[ksq_us][sq];
        }

        if ((b & ctx.king_ring[them_idx]) == 0) {
            if (pt == .rook and (sf11_pawns.fileBb(sq & 7) & ctx.king_ring[them_idx]) != 0) {
                recordPair(snap, pt_mg + 14, pt_eg + 14, sign); // rook_on_king_ring
            } else if (pt == .bishop and (attacks.bishop(sq_enum, all_pawns) & ctx.king_ring[them_idx]) != 0) {
                recordPair(snap, pt_mg + 7, pt_eg + 7, sign); // bishop_on_king_ring
            }
        }

        const mob: usize = @intCast(@popCount(b & ctx.mobility_area[us_idx]));
        switch (pt) {
            .knight => recordPair(snap, @intCast(groupBase("mobility_knight_mg") + mob), @intCast(groupBase("mobility_knight_eg") + mob), sign),
            .bishop => recordPair(snap, @intCast(groupBase("mobility_bishop_mg") + mob), @intCast(groupBase("mobility_bishop_eg") + mob), sign),
            .rook => recordPair(snap, @intCast(groupBase("mobility_rook_mg") + mob), @intCast(groupBase("mobility_rook_eg") + mob), sign),
            .queen => recordPair(snap, @intCast(groupBase("mobility_queen_mg") + mob), @intCast(groupBase("mobility_queen_eg") + mob), sign),
            else => unreachable,
        }

        if (pt == .knight or pt == .bishop) {
            const outpost_bb = outpost_ranks &
                ctx.attacked_by[us_idx][types.PieceType.pawn.index()] &
                ~ctx.pe.pawn_attacks_span[them_idx];
            const targets = pos.physical.by_color[them_idx] & ~all_pawns;

            if (pt == .knight and
                (outpost_bb & sq_bit & ~sf11_terms.center_files) != 0 and
                (b & targets) == 0 and
                !sf11_pawns.moreThanOne(targets & (if ((sq_bit & sf11_terms.queen_side) != 0) sf11_terms.queen_side else sf11_terms.king_side)))
            {
                recordPair(snap, pt_mg + 6, pt_eg + 6, sign); // bad_outpost
            } else if ((outpost_bb & sq_bit) != 0) {
                const off: SlotId = if (pt == .bishop) 3 else 2;
                recordPair(snap, pt_mg + off, pt_eg + off, sign); // outpost
            } else if (pt == .knight and (outpost_bb & b & ~pos.physical.by_color[us_idx]) != 0) {
                recordPair(snap, pt_mg + 13, pt_eg + 13, sign); // reachable_outpost
            }

            if ((sf11_pawns.shiftDown(us, all_pawns) & sq_bit) != 0) {
                recordPair(snap, pt_mg + 11, pt_eg + 11, sign); // minor_behind_pawn
            }

            const kp_off: SlotId = if (pt == .bishop) 1 else 0;
            recordPair(snap, pt_mg + kp_off, pt_eg + kp_off, -sign * sf11_pawns.chebyshevDist(ksq_us, sq));

            if (pt == .bishop) {
                const our_pawns = pos.physical.pieces(us, .pawn);
                const blocked = our_pawns & sf11_pawns.shiftDown(us, occ);
                const sq_color_mask = if ((sf11_terms.dark_squares & sq_bit) != 0) sf11_terms.dark_squares else sf11_terms.light_squares;
                const pawns_same_color: i32 = @intCast(@popCount(our_pawns & sq_color_mask));
                const unguarded: i32 = @intFromBool((ctx.attacked_by[us_idx][types.PieceType.pawn.index()] & sq_bit) == 0);
                const blocked_center: i32 = @intCast(@popCount(blocked & sf11_terms.center_files));
                recordPair(snap, pt_mg + 8, pt_eg + 8, -sign * pawns_same_color * (unguarded + blocked_center));

                const xray_pawns: i32 = @intCast(@popCount(attacks.bishop_rays[sq] & pos.physical.pieces(them, .pawn)));
                recordPair(snap, pt_mg + 9, pt_eg + 9, -sign * xray_pawns);

                if (sf11_pawns.moreThanOne(attacks.bishop(sq_enum, all_pawns) & sf11_terms.center)) {
                    recordPair(snap, pt_mg + 10, pt_eg + 10, sign);
                }
            }
        } else if (pt == .rook) {
            const f_bb = sf11_pawns.fileBb(sq & 7);
            if ((f_bb & all_queens) != 0) recordPair(snap, pt_mg + 15, pt_eg + 15, sign);
            if ((pos.physical.pieces(us, .pawn) & f_bb) == 0) {
                const fully_open: SlotId = @intFromBool((pos.physical.pieces(them, .pawn) & f_bb) == 0);
                recordPair(snap, pt_mg + 4 + fully_open, pt_eg + 4 + fully_open, sign);
            } else if (mob <= 3) {
                const kf = ksq_us & 7;
                const rf = sq & 7;
                if ((kf < 4) == (rf < kf)) {
                    const mult: i32 = 1 + @as(i32, @intFromBool(sf11_pawns.castlingFor(us, pos.current.castling_rights) == 0));
                    recordPair(snap, pt_mg + 16, pt_eg + 16, -sign * mult);
                }
            }
        } else if (pt == .queen) {
            const enemy_sliders = pos.physical.pieces(them, .rook) | pos.physical.pieces(them, .bishop);
            if (sf11_terms.sliderBlockers(pos, enemy_sliders, sq) != 0) {
                recordPair(snap, pt_mg + 17, pt_eg + 17, -sign);
            }
            if (sf11_pawns.relativeRank(us, sq >> 3) > 3 and (~ctx.pe.pawn_attacks_span[them_idx] & sq_bit) != 0) {
                recordPair(snap, pt_mg + 12, pt_eg + 12, sign);
            }
        }
    }
}

fn recordPassedSide(snap: *Snapshot, ctx: *const sf11_terms.EvalContext, comptime us: types.Color) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const them_idx = comptime them.index();
    const sign: i32 = if (us == .white) 1 else -1;
    const pos = ctx.pos;

    const ksq_us: usize = pos.physical.king_square[us_idx].index();
    const ksq_them: usize = pos.physical.king_square[them_idx].index();
    const rq_all = pos.physical.by_type[types.PieceType.rook.index()] |
        pos.physical.by_type[types.PieceType.queen.index()];

    var b = ctx.pe.passed_pawns[us_idx];
    const blocked_passers = b & sf11_pawns.shiftDown(us, pos.physical.pieces(them, .pawn));
    if (blocked_passers != 0) {
        const helpers = sf11_pawns.shiftUp(us, pos.physical.pieces(us, .pawn)) &
            ~pos.physical.by_color[them_idx] &
            (~ctx.attacked_by2[them_idx] | ctx.attacked_by[us_idx][0]);
        b &= ~blocked_passers | sf11_pawns.shiftWest(helpers) | sf11_pawns.shiftEast(helpers);
    }

    while (b != 0) {
        const sq: usize = @intCast(@ctz(b));
        b &= b - 1;
        const r = sf11_pawns.relativeRank(us, sq >> 3);
        recordPair(snap, @intCast(groupBase("passed_rank_mg") + r), @intCast(groupBase("passed_rank_eg") + r), sign);

        if (r > 2) {
            const ri = r - 3;
            const block_sq: usize = if (us == .white) sq + 8 else sq - 8;
            const prox_them: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_them, block_sq), 5));
            const prox_us: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_us, block_sq), 5));
            if (prox_them != 0) snap.add(@intCast(groupBase("passed_king_them_eg") + ri * 5 + (prox_them - 1)), sign);
            if (prox_us != 0) snap.add(@intCast(groupBase("passed_king_us_eg") + ri * 5 + (prox_us - 1)), sign);
            if (r != 6) {
                const block_sq2: usize = if (us == .white) block_sq + 8 else block_sq - 8;
                const prox_us2: usize = @intCast(@min(sf11_pawns.chebyshevDist(ksq_us, block_sq2), 5));
                if (prox_us2 != 0) snap.add(@intCast(groupBase("passed_king_us2_eg") + ri * 5 + (prox_us2 - 1)), sign);
            }
            if (pos.physical.board[block_sq] == .none) {
                const squares_to_queen = sf11_pawns.forwardFileBb(us, sq);
                var unsafe_squares = sf11_pawns.passedPawnSpan(us, sq);
                const bb = sf11_pawns.forwardFileBb(them, sq) & rq_all;
                if ((pos.physical.by_color[them_idx] & bb) == 0) {
                    unsafe_squares &= ctx.attacked_by[them_idx][0];
                }
                const block_bit: Bitboard = @as(Bitboard, 1) << @intCast(block_sq);
                const path_state: usize = if (unsafe_squares == 0)
                    3
                else if ((unsafe_squares & squares_to_queen) == 0)
                    2
                else if ((unsafe_squares & block_bit) == 0)
                    1
                else
                    0;
                const defended: usize = @intFromBool(
                    (pos.physical.by_color[us_idx] & bb) != 0 or
                        (ctx.attacked_by[us_idx][0] & block_bit) != 0,
                );
                const off = ri * 8 + path_state * 2 + defended;
                recordPair(snap, @intCast(groupBase("passed_free_mg") + off), @intCast(groupBase("passed_free_eg") + off), sign);
            }
        }

        recordPair(snap, groupBase("passed_file_mg"), groupBase("passed_file_eg"), -sign * @as(i32, @intCast(sf11_params.edgeDistance(sq & 7))));
    }
}

fn recordThreatsSide(snap: *Snapshot, ctx: *const sf11_terms.EvalContext, comptime us: types.Color) void {
    const them = comptime us.opposite();
    const us_idx = comptime us.index();
    const them_idx = comptime them.index();
    const sign: i32 = if (us == .white) 1 else -1;
    const thr_mg = groupBase("threats_mg");
    const thr_eg = groupBase("threats_eg");
    const trank3: Bitboard = if (us == .white) sf11_pawns.rankBb(2) else sf11_pawns.rankBb(5);

    const pos = ctx.pos;
    const occ = pos.physical.occupied();
    const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
    const non_pawn_enemies = pos.physical.by_color[them_idx] & ~all_pawns;
    const strongly_protected = ctx.attacked_by[them_idx][types.PieceType.pawn.index()] |
        (ctx.attacked_by2[them_idx] & ~ctx.attacked_by2[us_idx]);
    const defended = non_pawn_enemies & strongly_protected;
    const weak = pos.physical.by_color[them_idx] & ~strongly_protected & ctx.attacked_by[us_idx][0];

    if ((defended | weak) != 0) {
        var b = (defended | weak) &
            (ctx.attacked_by[us_idx][types.PieceType.knight.index()] |
                ctx.attacked_by[us_idx][types.PieceType.bishop.index()]);
        while (b != 0) {
            const sq: usize = @intCast(@ctz(b));
            b &= b - 1;
            const pt = pos.physical.board[sq].pieceType();
            if (pt != .king) {
                const off: SlotId = @intCast(pt.index());
                recordPair(snap, thr_mg + off, thr_eg + off, sign);
            }
        }
        b = weak & ctx.attacked_by[us_idx][types.PieceType.rook.index()];
        while (b != 0) {
            const sq: usize = @intCast(@ctz(b));
            b &= b - 1;
            const pt = pos.physical.board[sq].pieceType();
            if (pt != .king) {
                const off: SlotId = @intCast(6 + pt.index());
                recordPair(snap, thr_mg + off, thr_eg + off, sign);
            }
        }
        if ((weak & ctx.attacked_by[us_idx][types.PieceType.king.index()]) != 0) {
            recordPair(snap, thr_mg + 16, thr_eg + 16, sign); // threat_by_king
        }
        const hang_mask = ~ctx.attacked_by[them_idx][0] | (non_pawn_enemies & ctx.attacked_by2[us_idx]);
        recordPair(snap, thr_mg + 12, thr_eg + 12, sign * @as(i32, @intCast(@popCount(weak & hang_mask))));
        recordPair(snap, thr_mg + 19, thr_eg + 19, sign * @as(i32, @intCast(@popCount(weak & ctx.attacked_by[them_idx][types.PieceType.queen.index()]))));
    }

    const restricted = ctx.attacked_by[them_idx][0] & ~strongly_protected & ctx.attacked_by[us_idx][0];
    recordPair(snap, thr_mg + 14, thr_eg + 14, sign * @as(i32, @intCast(@popCount(restricted))));

    const safe = ~ctx.attacked_by[them_idx][0] | ctx.attacked_by[us_idx][0];
    const safe_pawn_threats = sf11_pawns.pawnAttacksBb(us, pos.physical.pieces(us, .pawn) & safe) & non_pawn_enemies;
    recordPair(snap, thr_mg + 18, thr_eg + 18, sign * @as(i32, @intCast(@popCount(safe_pawn_threats))));

    var push = sf11_pawns.shiftUp(us, pos.physical.pieces(us, .pawn)) & ~occ;
    push |= sf11_pawns.shiftUp(us, push & trank3) & ~occ;
    push &= ~ctx.attacked_by[them_idx][types.PieceType.pawn.index()] & safe;
    const push_threats = sf11_pawns.pawnAttacksBb(us, push) & non_pawn_enemies;
    recordPair(snap, thr_mg + 17, thr_eg + 17, sign * @as(i32, @intCast(@popCount(push_threats))));

    if (pos.physical.piece_count[types.Piece.make(them, .queen).index()] == 1) {
        const queen_imbalance = pos.physical.piece_count[types.Piece.make(us, .queen).index()] == 0;
        const qsq: usize = @intCast(@ctz(pos.physical.pieces(them, .queen)));
        const qsq_enum = types.Square.fromIndex(@intCast(qsq));
        const qsafe = ctx.mobility_area[us_idx] & ~pos.physical.pieces(us, .pawn) & ~strongly_protected;
        const mult: i32 = 1 + @as(i32, @intFromBool(queen_imbalance));

        const knight_on_q = ctx.attacked_by[us_idx][types.PieceType.knight.index()] & attacks.knight[qsq] & qsafe;
        recordPair(snap, thr_mg + 13, thr_eg + 13, sign * @as(i32, @intCast(@popCount(knight_on_q))) * mult);

        const slider_on_q = ((ctx.attacked_by[us_idx][types.PieceType.bishop.index()] & attacks.bishop(qsq_enum, occ)) |
            (ctx.attacked_by[us_idx][types.PieceType.rook.index()] & attacks.rook(qsq_enum, occ))) &
            qsafe & ctx.attacked_by2[us_idx];
        recordPair(snap, thr_mg + 15, thr_eg + 15, sign * @as(i32, @intCast(@popCount(slider_on_q))) * mult);
    }
}

/// Evaluates `pos` while populating `FeatureRecorder` (`served_snapshot`,
/// optional `full_snapshot`, and complete `RowMeta`) for offline fitting and
/// exact `--verify` played-score reconstruction.
pub fn evaluateRecorded(
    table: *sf11_pawns.PawnTable,
    pos: *const position.Position,
    p: *const Values,
    rec: *FeatureRecorder,
) void {
    rec.reset();
    const s = sf11_params.structure_defaults;
    const mi = sf11_material.computeMaterialInfo(pos, p);
    const npm_total: i32 = @as(i32, mi.npm[0]) + @as(i32, mi.npm[1]);

    rec.meta.phase = mi.phase;
    rec.meta.npm = mi.npm;
    rec.meta.phase_bucket = mi.phase_bucket;
    rec.meta.queens_mask = mi.queens_mask;
    rec.meta.king_wing = .{
        @intFromBool((pos.physical.king_square[0].index() & 7) >= 4),
        @intFromBool((pos.physical.king_square[1].index() & 7) >= 4),
    };
    rec.meta.rule50 = pos.current.rule50;
    rec.meta.stm = @intFromBool(pos.side_to_move == .black);

    const eg_known = endgame.recognize(pos);
    if (eg_known) |recognized| switch (recognized) {
        .value => |known| {
            rec.meta.endgame_mode = .value;
            const stm_ov = if (pos.side_to_move == .white) known.white_value else -known.white_value;
            const uncl = sf11.clampUnwinnable(pos, stm_ov);
            rec.meta.unwinnable_clamped = (uncl == 0 and stm_ov != 0);
            rec.meta.undamped_cp = uncl;
            rec.meta.served_cp = sf11.scaleByRuleFifty(uncl, pos.current.rule50);
            return;
        },
        .scale => {},
    };

    const psq = sf11_material.computePsq(pos, p);
    const imb = Tapered{ .mg = mi.imbalance, .eg = mi.imbalance };
    const pe = sf11_pawns.probe(table, pos, p);
    const pwn = Tapered.minus(pe.pawnScore(.white), pe.pawnScore(.black));

    recordPsq(&rec.served_snapshot, pos);
    recordPawnsSide(&rec.served_snapshot, .white, pos);
    recordPawnsSide(&rec.served_snapshot, .black, pos);
    rec.served_snapshot.add(groupBase("tempo"), 1);

    rec.meta.rest_mg[0] = imb.mg;
    rec.meta.rest_eg[0] = imb.eg;

    var total = Tapered.plus(Tapered.plus(psq, imb), pwn);
    const abs1: i32 = @intCast(@abs(total.mg + total.eg));
    const skip1 = @divTrunc(abs1, 2) > s.lazy_threshold_1 + @divTrunc(npm_total, 64);

    if (skip1) {
        rec.meta.lazy_exit = 1;
    }

    var need_rest = !skip1 or rec.record_full;
    if (skip1 and rec.record_full) {
        rec.full_snapshot = rec.served_snapshot;
        rec.has_full_snapshot = true;
        rec.meta_full_rest_mg = rec.meta.rest_mg;
        rec.meta_full_rest_eg = rec.meta.rest_eg;
    }

    var full_total = total;
    if (need_rest) {
        const snap: *Snapshot = if (skip1) &rec.full_snapshot else &rec.served_snapshot;
        const r_mg: *[3]i32 = if (skip1) &rec.meta_full_rest_mg else &rec.meta.rest_mg;
        const r_eg: *[3]i32 = if (skip1) &rec.meta_full_rest_eg else &rec.meta.rest_eg;

        // SAFETY: `initInPlace` initializes all context fields read before
        // `piecesSide`, which initializes `attacked_by[side][2..6]` before reads.
        var ctx: sf11_terms.EvalContext = undefined;
        ctx.initInPlace(pos, pe, p);
        const kn = Tapered.minus(ctx.piecesSide(.white, .knight), ctx.piecesSide(.black, .knight));
        const bi = Tapered.minus(ctx.piecesSide(.white, .bishop), ctx.piecesSide(.black, .bishop));
        const ro = Tapered.minus(ctx.piecesSide(.white, .rook), ctx.piecesSide(.black, .rook));
        const qu = Tapered.minus(ctx.piecesSide(.white, .queen), ctx.piecesSide(.black, .queen));
        const mob = Tapered.minus(ctx.mobility[0], ctx.mobility[1]);
        const kng = Tapered.minus(ctx.kingSide(.white), ctx.kingSide(.black));
        const pas = Tapered.minus(ctx.passedSide(.white), ctx.passedSide(.black));

        inline for ([_]types.PieceType{ .knight, .bishop, .rook, .queen }) |pt| {
            recordPiecesSide(snap, &ctx, .white, pt);
            recordPiecesSide(snap, &ctx, .black, pt);
        }
        recordKingSide(snap, &ctx, .white, p, &r_mg[1], &r_eg[1]);
        recordKingSide(snap, &ctx, .black, p, &r_mg[1], &r_eg[1]);
        recordPassedSide(snap, &ctx, .white);
        recordPassedSide(snap, &ctx, .black);

        full_total.add(kn);
        full_total.add(bi);
        full_total.add(ro);
        full_total.add(qu);
        full_total.add(mob);
        full_total.add(kng);
        full_total.add(pas);
        if (!skip1) total = full_total;

        const abs2: i32 = @intCast(@abs(total.mg + total.eg));
        const skip2 = !skip1 and @divTrunc(abs2, 2) > s.lazy_threshold_2 + @divTrunc(npm_total, 64);
        if (skip2) {
            rec.meta.lazy_exit = 2;
            if (rec.record_full) {
                rec.full_snapshot = rec.served_snapshot;
                rec.has_full_snapshot = true;
                rec.meta_full_rest_mg = rec.meta.rest_mg;
                rec.meta_full_rest_eg = rec.meta.rest_eg;
            }
        }

        if (!skip2 or rec.record_full) {
            const snap2: *Snapshot = if (skip1 or skip2) &rec.full_snapshot else &rec.served_snapshot;
            const r2_mg: *[3]i32 = if (skip1 or skip2) &rec.meta_full_rest_mg else &rec.meta.rest_mg;
            const thr = Tapered.minus(ctx.threatsSide(.white), ctx.threatsSide(.black));
            const spc = Tapered.minus(ctx.spaceSide(.white, npm_total), ctx.spaceSide(.black, npm_total));
            recordThreatsSide(snap2, &ctx, .white);
            recordThreatsSide(snap2, &ctx, .black);
            r2_mg[2] = spc.mg;
            full_total.add(thr);
            full_total.add(spc);
            if (!skip1 and !skip2) total = full_total;
        }
    }
    _ = &need_rest;

    // Winnable & scale factor on served `total`
    const ksq_w: usize = pos.physical.king_square[0].index();
    const ksq_b: usize = pos.physical.king_square[1].index();
    const f_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w & 7)) - @as(i32, @intCast(ksq_b & 7))));
    const r_dist: i32 = @intCast(@abs(@as(i32, @intCast(ksq_w >> 3)) - @as(i32, @intCast(ksq_b >> 3))));
    const outflanking = f_dist - r_dist;
    const all_pawns = pos.physical.by_type[types.PieceType.pawn.index()];
    const pawns_both_flanks = (all_pawns & sf11_terms.queen_side) != 0 and (all_pawns & sf11_terms.king_side) != 0;
    const almost_unwinnable = outflanking < 0 and !pawns_both_flanks;
    const infiltration = (ksq_w >> 3) > 3 or (ksq_b >> 3) < 4;
    const total_pawns: i32 = @intCast(@popCount(all_pawns));

    const complexity = s.complexity_passed * pe.passedCount() +
        s.complexity_pawn * total_pawns +
        s.complexity_outflanking * outflanking +
        s.complexity_both_flanks * @as(i32, @intFromBool(pawns_both_flanks)) +
        s.complexity_infiltration * @as(i32, @intFromBool(infiltration)) +
        s.complexity_pawn_only * @as(i32, @intFromBool(npm_total == 0)) +
        s.complexity_almost_unwinnable * @as(i32, @intFromBool(almost_unwinnable)) +
        s.complexity_bias;

    const mg = total.mg;
    const eg = total.eg;
    const mg_sign: i32 = @as(i32, @intFromBool(mg > 0)) - @as(i32, @intFromBool(mg < 0));
    const eg_sign: i32 = @as(i32, @intFromBool(eg > 0)) - @as(i32, @intFromBool(eg < 0));
    const abs_mg: i32 = @intCast(@abs(mg));
    const abs_eg: i32 = @intCast(@abs(eg));
    const u = mg_sign * std.math.clamp(complexity + s.complexity_mg_offset, -abs_mg, 0);
    const v_eg = eg_sign * @max(complexity, -abs_eg);
    const mg_adj = mg + u;
    const eg_adj = eg + v_eg;

    const strong: types.Color = if (eg_adj > 0) .white else .black;
    const generalsf = sf11.generalScaleFactor(pos, pe, mi.npm, strong);
    const mat_sf: u8 = mi.factor[strong.index()];

    var sf_applied: i32 = 64;
    if (eg_known) |recognized| switch (recognized) {
        .scale => |known| {
            if (eg_adj != 0 and (known.strong_side == null or known.strong_side.? == strong)) {
                rec.meta.endgame_mode = .scale;
                sf_applied = known.factor;
            } else {
                sf_applied = if (mat_sf != 64) @as(i32, mat_sf) else generalsf;
            }
        },
        .value => unreachable,
    } else {
        sf_applied = if (mat_sf != 64) @as(i32, mat_sf) else generalsf;
    }

    const ph: i32 = mi.phase;
    const v_pre = @divTrunc(mg_adj * ph + @divTrunc(eg_adj * (128 - ph) * sf_applied, 64), 128);
    const white_cp = @divTrunc(v_pre * s.conversion_s, 1024);
    const tempo_cp = @divTrunc(@as(i32, p.tempo) * s.conversion_s, 1024);
    const stm_cp = (if (pos.side_to_move == .white) white_cp else -white_cp) + tempo_cp;
    const bounded = std.math.clamp(stm_cp, -s.general_eval_clamp, s.general_eval_clamp);
    const uncl = sf11.clampUnwinnable(pos, bounded);
    const served = sf11.scaleByRuleFifty(uncl, pos.current.rule50);

    rec.meta.complexity = complexity;
    rec.meta.mg_pre_win = mg;
    rec.meta.eg_pre_win = eg;
    rec.meta.strong_side = @intFromBool(strong == .black);
    rec.meta.material_sf = mat_sf;
    rec.meta.general_sf = generalsf;
    rec.meta.applied_sf = sf_applied;
    rec.meta.unwinnable_clamped = (uncl == 0 and bounded != 0);
    rec.meta.undamped_cp = uncl;
    rec.meta.served_cp = served;
    rec.meta_full_mg_pre_win = full_total.mg;
    rec.meta_full_eg_pre_win = full_total.eg;
}

/// Exact played-score forward model consuming only `weights`, a recorded
/// `Snapshot`, and `RowMeta` (no board access required). Must reproduce
/// `Sf11.evaluate()` bit-for-bit (`played_hash == served_hash`).
pub fn reconstructPlayedScore(
    weights: *const [total_slot_count]i32,
    snap: *const Snapshot,
    meta: *const RowMeta,
) struct { mg_pre: i32, eg_pre: i32, served_cp: i32 } {
    if (meta.endgame_mode == .value) {
        return .{ .mg_pre = 0, .eg_pre = 0, .served_cp = meta.served_cp };
    }
    const s = sf11_params.structure_defaults;
    var mg: i32 = meta.rest_mg[0] + meta.rest_mg[1] + meta.rest_mg[2];
    var eg: i32 = meta.rest_eg[0] + meta.rest_eg[1] + meta.rest_eg[2];
    var tempo_raw: i32 = 0;

    for (snap.slice()) |entry| {
        const w = weights[entry.slot];
        const c: i32 = entry.count;
        switch (slot_lanes[entry.slot]) {
            .mg => mg += w * c,
            .eg => eg += w * c,
            .scalar_post_taper => tempo_raw += w * c,
            else => {},
        }
    }

    const mg_sign: i32 = @as(i32, @intFromBool(mg > 0)) - @as(i32, @intFromBool(mg < 0));
    const eg_sign: i32 = @as(i32, @intFromBool(eg > 0)) - @as(i32, @intFromBool(eg < 0));
    const abs_mg: i32 = @intCast(@abs(mg));
    const abs_eg: i32 = @intCast(@abs(eg));
    const u = mg_sign * std.math.clamp(meta.complexity + s.complexity_mg_offset, -abs_mg, 0);
    const v_eg = eg_sign * @max(meta.complexity, -abs_eg);
    const mg_adj = mg + u;
    const eg_adj = eg + v_eg;

    const ph: i32 = meta.phase;
    const v_pre = @divTrunc(mg_adj * ph + @divTrunc(eg_adj * (128 - ph) * meta.applied_sf, 64), 128);
    const white_cp = @divTrunc(v_pre * s.conversion_s, 1024);
    const tempo_cp = @divTrunc(tempo_raw * s.conversion_s, 1024);
    const stm_cp = (if (meta.stm == 0) white_cp else -white_cp) + tempo_cp;
    const bounded = std.math.clamp(stm_cp, -s.general_eval_clamp, s.general_eval_clamp);
    const uncl = if (meta.unwinnable_clamped) 0 else bounded;
    const served = sf11.scaleByRuleFifty(uncl, meta.rule50);

    return .{ .mg_pre = mg, .eg_pre = eg, .served_cp = served };
}

test "sf11_fit surface inventory counts and deterministic root_sha256" {
    try std.testing.expectEqual(@as(usize, 59), knob_slot_count);
    const h1 = rootSha256Hex();
    const h2 = rootSha256Hex();
    try std.testing.expectEqualSlices(u8, &h1, &h2);
    var free_linear: usize = 0;
    for (0..linear_slot_count) |slot| {
        if (!isSlotFixed(@intCast(slot))) free_linear += 1;
    }
    // Verify expected free linear slot range (~1,280)
    try std.testing.expect(free_linear >= 1_200 and free_linear <= 1_450);
}
