//! Single authoritative parameter surface for the rebuilt Stockfish 11 (`9587eeeb`)
//! classical HCE (`B.1.1`).
//!
//! All internal values remain in exact `sf_11` (`9587eeeb`) integer units until
//! the single post-taper conversion `@divTrunc(v * conversion_s, 1024)` (`conversion_s = 512`).
//! Donor seed values are temporary unreleased (`1.3.0-dev`) defaults until Phase D
//! refits every linear slot and nonlinear constant on Manta's own games.
const std = @import("std");
const types = @import("../chess/types.zig");

pub const Score2 = extern struct {
    mg: i16 = 0,
    eg: i16 = 0,

    pub inline fn toVec(self: Score2) @Vector(2, i32) {
        return .{ self.mg, self.eg };
    }
};

pub const Tapered = extern struct {
    mg: i32 = 0,
    eg: i32 = 0,

    pub inline fn toVec(self: Tapered) @Vector(2, i32) {
        return .{ self.mg, self.eg };
    }

    pub inline fn fromVec(v: @Vector(2, i32)) Tapered {
        return .{ .mg = v[0], .eg = v[1] };
    }

    pub inline fn fromScore2(s: Score2) Tapered {
        return fromVec(s.toVec());
    }

    pub inline fn add(self: *Tapered, other: Tapered) void {
        self.* = fromVec(self.toVec() + other.toVec());
    }

    pub inline fn sub(self: *Tapered, other: Tapered) void {
        self.* = fromVec(self.toVec() - other.toVec());
    }

    pub inline fn addScore2(self: *Tapered, s: Score2) void {
        self.* = fromVec(self.toVec() + s.toVec());
    }

    pub inline fn subScore2(self: *Tapered, s: Score2) void {
        self.* = fromVec(self.toVec() - s.toVec());
    }

    pub inline fn addScaled(self: *Tapered, s: Score2, count: i32) void {
        self.* = fromVec(self.toVec() + s.toVec() * @as(@Vector(2, i32), @splat(count)));
    }

    pub inline fn subScaled(self: *Tapered, s: Score2, count: i32) void {
        self.* = fromVec(self.toVec() - s.toVec() * @as(@Vector(2, i32), @splat(count)));
    }

    pub inline fn plus(a: Tapered, b: Tapered) Tapered {
        return fromVec(a.toVec() + b.toVec());
    }

    pub inline fn minus(a: Tapered, b: Tapered) Tapered {
        return fromVec(a.toVec() - b.toVec());
    }
};

fn s2(mg: i16, eg: i16) Score2 {
    return .{ .mg = mg, .eg = eg };
}

/// Fixed reference non-pawn material values (`sf_11` `9587eeeb`), intentionally
/// decoupled from fitted linear piece values so phase, lazy thresholds, space
/// threshold, winnable, and scale factors stay gauge-invariant in Phase D.
pub const npm_ref = [6]u16{
    0, // pawn
    781, // knight
    825, // bishop
    1276, // rook
    2538, // queen
    0, // king
};

/// Structure constants inventoried explicitly for schema v2 (`manta-eval-surface-v2`).
pub const StructureConstants = struct {
    midgame_limit: i32 = 15258,
    endgame_limit: i32 = 3915,
    lazy_threshold_1: i32 = 1400,
    lazy_threshold_2: i32 = 1300,
    space_threshold: i32 = 12222,
    king_danger_threshold: i32 = 100,
    king_danger_mg_div: i32 = 4096,
    king_danger_eg_div: i32 = 16,
    // Complexity (winnable) 9 constants
    complexity_passed: i32 = 9,
    complexity_pawn: i32 = 12,
    complexity_outflanking: i32 = 9,
    complexity_both_flanks: i32 = 21,
    complexity_infiltration: i32 = 24,
    complexity_pawn_only: i32 = 51,
    complexity_almost_unwinnable: i32 = -43,
    complexity_bias: i32 = -110,
    complexity_mg_offset: i32 = 50,
    // General scale factor 9 constants
    sf_ocb_pure_base: i32 = 18,
    sf_ocb_pure_passer: i32 = 4,
    sf_ocb_mixed_base: i32 = 22,
    sf_ocb_mixed_piece: i32 = 3,
    sf_rook_one_flank: i32 = 36,
    sf_queen_single_base: i32 = 37,
    sf_queen_single_minor: i32 = 3,
    sf_low_pawn_base: i32 = 36,
    sf_low_pawn_per_pawn: i32 = 7,
    // MaterialEntry pawnless scaling 3 constants
    sf_pawnless_draw: u8 = 0,
    sf_pawnless_small: u8 = 4,
    sf_pawnless_medium: u8 = 14,
    // Shelter base
    shelter_base_mg: i32 = 5,
    shelter_base_eg: i32 = 5,
    // Fixed gauge conversion and clamp
    conversion_s: i32 = 512,
    general_eval_clamp: i32 = 9_999,
};

pub const structure_defaults: StructureConstants = .{};

/// Raw `sf_11` symmetric half-file PST bonuses for N/B/R/Q/K (`[rank][edge_dist]`).
const raw_bonus = [6][8][4]Score2{
    // Pawn unused here (uses asymmetric raw_pbonus)
    @splat(@splat(.{})),
    // Knight
    .{
        .{ s2(-175, -96), s2(-92, -65), s2(-74, -49), s2(-73, -21) },
        .{ s2(-77, -67), s2(-41, -54), s2(-27, -18), s2(-15, 8) },
        .{ s2(-61, -40), s2(-17, -27), s2(6, -8), s2(12, 29) },
        .{ s2(-35, -35), s2(8, -2), s2(40, 13), s2(49, 28) },
        .{ s2(-34, -45), s2(13, -16), s2(44, 9), s2(51, 39) },
        .{ s2(-9, -51), s2(22, -44), s2(58, -16), s2(53, 17) },
        .{ s2(-67, -69), s2(-27, -50), s2(4, -51), s2(37, 12) },
        .{ s2(-201, -100), s2(-83, -88), s2(-56, -56), s2(-26, -17) },
    },
    // Bishop
    .{
        .{ s2(-53, -57), s2(-5, -30), s2(-8, -37), s2(-23, -12) },
        .{ s2(-15, -37), s2(8, -13), s2(19, -17), s2(4, 1) },
        .{ s2(-7, -16), s2(21, -1), s2(-5, -2), s2(17, 10) },
        .{ s2(-5, -20), s2(11, -6), s2(25, 0), s2(39, 17) },
        .{ s2(-12, -17), s2(29, -1), s2(22, -14), s2(31, 15) },
        .{ s2(-16, -30), s2(6, 6), s2(1, 4), s2(11, 6) },
        .{ s2(-17, -31), s2(-14, -20), s2(5, -1), s2(0, 1) },
        .{ s2(-48, -46), s2(1, -42), s2(-14, -37), s2(-23, -24) },
    },
    // Rook
    .{
        .{ s2(-31, -9), s2(-20, -13), s2(-14, -10), s2(-5, -9) },
        .{ s2(-21, -12), s2(-13, -9), s2(-8, -1), s2(6, -2) },
        .{ s2(-25, 6), s2(-11, -8), s2(-1, -2), s2(3, -6) },
        .{ s2(-13, -6), s2(-5, 1), s2(-4, -9), s2(-6, 7) },
        .{ s2(-27, -5), s2(-15, 8), s2(-4, 7), s2(3, -6) },
        .{ s2(-22, 6), s2(-2, 1), s2(6, -7), s2(12, 10) },
        .{ s2(-2, 4), s2(12, 5), s2(16, 20), s2(18, -5) },
        .{ s2(-17, 18), s2(-19, 0), s2(-1, 19), s2(9, 13) },
    },
    // Queen
    .{
        .{ s2(3, -69), s2(-5, -57), s2(-5, -47), s2(4, -26) },
        .{ s2(-3, -55), s2(5, -31), s2(8, -22), s2(12, -4) },
        .{ s2(-3, -39), s2(6, -18), s2(13, -9), s2(7, 3) },
        .{ s2(4, -23), s2(5, -3), s2(9, 13), s2(8, 24) },
        .{ s2(0, -29), s2(14, -6), s2(12, 9), s2(5, 21) },
        .{ s2(-4, -38), s2(10, -18), s2(6, -12), s2(8, 1) },
        .{ s2(-5, -50), s2(6, -27), s2(10, -24), s2(8, -8) },
        .{ s2(-2, -75), s2(-2, -52), s2(1, -43), s2(-2, -36) },
    },
    // King
    .{
        .{ s2(271, 1), s2(327, 45), s2(271, 85), s2(198, 76) },
        .{ s2(278, 53), s2(303, 100), s2(234, 133), s2(179, 135) },
        .{ s2(195, 88), s2(258, 130), s2(169, 169), s2(120, 175) },
        .{ s2(164, 103), s2(190, 156), s2(138, 172), s2(98, 172) },
        .{ s2(154, 96), s2(179, 166), s2(105, 199), s2(70, 199) },
        .{ s2(123, 92), s2(145, 172), s2(81, 184), s2(31, 191) },
        .{ s2(88, 47), s2(120, 121), s2(65, 116), s2(33, 131) },
        .{ s2(59, 11), s2(89, 59), s2(45, 73), s2(-1, 78) },
    },
};

/// Raw `sf_11` asymmetric pawn PST bonuses (`[rank][file]`).
const raw_pbonus = [8][8]Score2{
    @splat(.{}),
    .{ s2(3, -10), s2(3, -6), s2(10, 10), s2(19, 0), s2(16, 14), s2(19, 7), s2(7, -5), s2(-5, -19) },
    .{ s2(-9, -10), s2(-15, -10), s2(11, -10), s2(15, 4), s2(32, 4), s2(22, 3), s2(5, -6), s2(-22, -4) },
    .{ s2(-4, 6), s2(-23, -2), s2(6, -8), s2(20, -4), s2(40, -13), s2(17, -12), s2(4, -10), s2(-8, -9) },
    .{ s2(13, 10), s2(0, 5), s2(-13, 4), s2(1, -5), s2(11, -5), s2(-2, -5), s2(-13, 14), s2(5, 9) },
    .{ s2(5, 28), s2(-12, 20), s2(-7, 21), s2(22, 28), s2(-8, 30), s2(-5, 7), s2(-15, 6), s2(-8, 13) },
    .{ s2(-7, 0), s2(7, -11), s2(-3, 12), s2(-13, 21), s2(5, 25), s2(-16, 19), s2(10, 4), s2(-8, 7) },
    @splat(.{}),
};

const raw_connected_rank = [7]i32{ 0, 7, 8, 12, 29, 48, 86 };

pub inline fn edgeDistance(file_idx: usize) usize {
    return @min(file_idx, 7 - file_idx);
}

pub inline fn connectedIndex(r: usize, phalanx: bool, opposed: bool, support: usize) usize {
    std.debug.assert(r >= 1 and r <= 6);
    std.debug.assert(support <= 2);
    return (r - 1) * 12 + @as(usize, @intFromBool(phalanx)) * 6 + @as(usize, @intFromBool(opposed)) * 3 + support;
}

pub inline fn connectedCellReachable(idx: usize) bool {
    const r = idx / 12 + 1;
    const rem = idx % 12;
    const phalanx = rem >= 6;
    const rem2 = rem % 6;
    const opposed = rem2 >= 3;
    const support = rem2 % 3;
    if (!phalanx and support == 0) return false;
    if (r == 1 and support > 0) return false;
    if (r == 6 and opposed) return false;
    return true;
}

fn buildFullPst(comptime is_eg: bool) [6][64]i16 {
    @setEvalBranchQuota(10_000);
    var out: [6][64]i16 = @splat(@splat(0));
    for (0..6) |pt| {
        for (0..64) |sq| {
            const r = sq >> 3;
            const f = sq & 7;
            const entry = if (pt == 0) raw_pbonus[r][f] else raw_bonus[pt][r][edgeDistance(f)];
            out[pt][sq] = if (is_eg) entry.eg else entry.mg;
        }
    }
    return out;
}

fn buildConnected(comptime is_eg: bool) [72]i16 {
    @setEvalBranchQuota(10_000);
    var out: [72]i16 = @splat(0);
    for (1..7) |r| {
        for (0..2) |ph| {
            for (0..2) |op| {
                for (0..3) |sup| {
                    const idx = connectedIndex(r, ph != 0, op != 0, sup);
                    if (!connectedCellReachable(idx)) continue;
                    const v: i32 = raw_connected_rank[r] * (2 + @as(i32, @intCast(ph)) - @as(i32, @intCast(op))) +
                        21 * @as(i32, @intCast(sup));
                    out[idx] = @intCast(if (is_eg) @divTrunc(v * (@as(i32, @intCast(r)) - 2), 4) else v);
                }
            }
        }
    }
    return out;
}

fn buildPassedKingThemEg() [4][5]i16 {
    var out: [4][5]i16 = @splat(@splat(0));
    for (0..4) |ri| {
        const r: i32 = @intCast(ri + 3);
        const w: i32 = 5 * r - 13;
        for (0..5) |di| {
            const d: i32 = @intCast(di + 1);
            out[ri][di] = @intCast(@divTrunc(d * 19, 4) * w);
        }
    }
    return out;
}

fn buildPassedKingUsEg() [4][5]i16 {
    var out: [4][5]i16 = @splat(@splat(0));
    for (0..4) |ri| {
        const r: i32 = @intCast(ri + 3);
        const w: i32 = 5 * r - 13;
        for (0..5) |di| {
            const d: i32 = @intCast(di + 1);
            out[ri][di] = @intCast(-(d * 2) * w);
        }
    }
    return out;
}

fn buildPassedKingUs2Eg() [4][5]i16 {
    var out: [4][5]i16 = @splat(@splat(0));
    for (0..3) |ri| {
        const r: i32 = @intCast(ri + 3);
        const w: i32 = 5 * r - 13;
        for (0..5) |di| {
            const d: i32 = @intCast(di + 1);
            out[ri][di] = @intCast(-d * w);
        }
    }
    return out;
}

fn buildPassedFree() [4][8]Score2 {
    const k_bases = [4]i32{ 0, 9, 20, 35 };
    var out: [4][8]Score2 = @splat(@splat(.{}));
    for (0..4) |ri| {
        const r: i32 = @intCast(ri + 3);
        const w: i32 = 5 * r - 13;
        for (0..4) |path_state| {
            for (0..2) |defended| {
                const k: i32 = k_bases[path_state] + if (defended != 0) @as(i32, 5) else 0;
                const val: i16 = @intCast(k * w);
                out[ri][path_state * 2 + defended] = .{ .mg = val, .eg = val };
            }
        }
    }
    return out;
}

/// Complete `sf_11` (`9587eeeb`) parameter vector: every linear slot and
/// nonlinear knob is represented here with zero hidden constants.
pub const Values = struct {
    // --- Linear material & 64-square PSTs (White POV, a1=0..h8=63) ---
    piece_mg: [6]i16 = .{ 124, 781, 825, 1276, 2538, 0 },
    piece_eg: [6]i16 = .{ 206, 854, 915, 1380, 2682, 0 },
    pst_mg: [6][64]i16 = buildFullPst(false),
    pst_eg: [6][64]i16 = buildFullPst(true),

    // --- Pawn structure ---
    backward: Score2 = s2(9, 24),
    doubled: Score2 = s2(11, 56),
    isolated: Score2 = s2(5, 15),
    weak_lever: Score2 = s2(0, 56),
    weak_unopposed: Score2 = s2(13, 27),
    blocked_pawn: [2]Score2 = .{ s2(-11, -4), s2(-3, 4) },
    connected_mg: [72]i16 = buildConnected(false),
    connected_eg: [72]i16 = buildConnected(true),

    // --- King shelter & pawn storm ---
    shelter_strength: [4][7]i16 = .{
        .{ -6, 81, 93, 58, 39, 18, 25 },
        .{ -43, 61, 35, -49, -29, -11, -63 },
        .{ -10, 75, 23, -2, 32, 3, -45 },
        .{ -39, -13, -29, -52, -48, -67, -166 },
    },
    unblocked_storm: [4][7]i16 = .{
        .{ 85, -289, -166, 97, 50, 45, 50 },
        .{ 46, -25, 122, 45, 37, -10, 20 },
        .{ -6, 51, 168, 34, -2, -22, -14 },
        .{ -15, -11, 101, 4, 11, -15, -29 },
    },
    blocked_storm: [7]Score2 = .{
        s2(0, 0),   s2(0, 0),  s2(76, 78), s2(-10, 15),
        s2(-7, 10), s2(-4, 6), s2(-1, 2),
    },
    king_pawn_distance_eg: i16 = 16,

    // --- Mobility ---
    mobility_knight: [9]Score2 = .{
        s2(-62, -81), s2(-53, -56), s2(-12, -31), s2(-4, -16), s2(3, 5),
        s2(13, 11),   s2(22, 17),   s2(28, 20),   s2(33, 25),
    },
    mobility_bishop: [14]Score2 = .{
        s2(-48, -59), s2(-20, -23), s2(16, -3), s2(26, 13), s2(38, 24),
        s2(51, 42),   s2(55, 54),   s2(63, 57), s2(63, 65), s2(68, 73),
        s2(81, 78),   s2(81, 86),   s2(91, 88), s2(98, 97),
    },
    mobility_rook: [15]Score2 = .{
        s2(-60, -78), s2(-20, -17), s2(2, 23),   s2(3, 39),   s2(3, 70),
        s2(11, 99),   s2(22, 103),  s2(31, 121), s2(40, 134), s2(40, 139),
        s2(41, 158),  s2(48, 164),  s2(57, 168), s2(57, 169), s2(62, 172),
    },
    mobility_queen: [28]Score2 = .{
        s2(-30, -48), s2(-12, -30), s2(-8, -7),   s2(-9, 19),   s2(20, 40),
        s2(23, 55),   s2(23, 59),   s2(35, 75),   s2(38, 78),   s2(53, 96),
        s2(64, 96),   s2(65, 100),  s2(65, 121),  s2(66, 127),  s2(67, 131),
        s2(67, 133),  s2(72, 136),  s2(72, 141),  s2(77, 147),  s2(79, 150),
        s2(93, 151),  s2(108, 168), s2(108, 168), s2(108, 171), s2(110, 182),
        s2(114, 182), s2(114, 192), s2(116, 219),
    },

    // --- Pieces ---
    king_protector: [2]Score2 = .{ s2(8, 9), s2(6, 9) },
    outpost: [2]Score2 = .{ s2(56, 36), s2(30, 23) },
    rook_on_file: [2]Score2 = .{ s2(19, 7), s2(48, 29) },
    bad_outpost: Score2 = s2(-7, 36),
    bishop_on_king_ring: Score2 = s2(24, 0),
    bishop_pawns: Score2 = s2(3, 7),
    bishop_xray_pawns: Score2 = s2(4, 5),
    long_diagonal_bishop: Score2 = s2(45, 0),
    minor_behind_pawn: Score2 = s2(18, 3),
    queen_infiltration: Score2 = s2(-2, 14),
    reachable_outpost: Score2 = s2(31, 22),
    rook_on_king_ring: Score2 = s2(16, 0),
    rook_on_queen_file: Score2 = s2(6, 11),
    trapped_rook: Score2 = s2(55, 13),
    weak_queen: Score2 = s2(56, 15),

    // --- King flank linear terms ---
    flank_attacks: Score2 = s2(8, 0),
    pawnless_flank: Score2 = s2(17, 95),

    // --- Threats ---
    threat_by_minor: [6]Score2 = .{
        s2(0, 0), s2(5, 32), s2(57, 41), s2(77, 56), s2(88, 119), s2(79, 161),
    },
    threat_by_rook: [6]Score2 = .{
        s2(0, 0), s2(3, 46), s2(37, 68), s2(42, 60), s2(0, 38), s2(58, 41),
    },
    hanging: Score2 = s2(69, 36),
    knight_on_queen: Score2 = s2(16, 11),
    restricted_piece: Score2 = s2(7, 7),
    slider_on_queen: Score2 = s2(60, 18),
    threat_by_king: Score2 = s2(24, 89),
    threat_by_pawn_push: Score2 = s2(48, 39),
    threat_by_safe_pawn: Score2 = s2(173, 94),
    weak_queen_protection: Score2 = s2(14, 0),

    // --- Passed pawns (rank, file, linearized proximity & path tables) ---
    passed_rank: [7]Score2 = .{
        s2(0, 0), s2(10, 28), s2(17, 33), s2(15, 41), s2(62, 72), s2(168, 177), s2(276, 260),
    },
    passed_file: Score2 = s2(11, 8),
    passed_king_them_eg: [4][5]i16 = buildPassedKingThemEg(),
    passed_king_us_eg: [4][5]i16 = buildPassedKingUsEg(),
    passed_king_us2_eg: [4][5]i16 = buildPassedKingUs2Eg(),
    passed_free: [4][8]Score2 = buildPassedFree(),

    // --- Tempo (sf_11 units; converted to cp as @divTrunc(tempo * 512, 1024) = 14) ---
    tempo: i16 = 28,

    // --- Nonlinear knobs (59 total) ---
    // 1. Imbalance polynomial (36: 21 lower-triangle ours + 15 strictly-lower theirs)
    // Index order: 0=bishop_pair, 1=pawn, 2=knight, 3=bishop, 4=rook, 5=queen
    quadratic_ours: [6][6]i16 = .{
        .{ 1438, 0, 0, 0, 0, 0 },
        .{ 40, 38, 0, 0, 0, 0 },
        .{ 32, 255, -62, 0, 0, 0 },
        .{ 0, 104, 4, 0, 0, 0 },
        .{ -26, -2, 47, 105, -208, 0 },
        .{ -189, 24, 117, 133, -134, -6 },
    },
    quadratic_theirs: [6][6]i16 = .{
        .{ 0, 0, 0, 0, 0, 0 },
        .{ 36, 0, 0, 0, 0, 0 },
        .{ 9, 63, 0, 0, 0, 0 },
        .{ 59, 65, 42, 0, 0, 0 },
        .{ 46, 39, 24, -24, 0, 0 },
        .{ 97, 100, -42, 137, 268, 0 },
    },
    // 2. King danger knobs (22: 4 attack weights + 8 safe checks + 10 linear weights/offset)
    king_attack_weights: [4]i16 = .{ 81, 52, 44, 10 }, // N, B, R, Q
    safe_check: [4][2]i16 = .{
        .{ 792, 1283 }, // Knight
        .{ 645, 967 }, // Bishop
        .{ 1084, 1897 }, // Rook
        .{ 772, 1119 }, // Queen
    },
    kd_weak_ring: i16 = 185,
    kd_unsafe_checks: i16 = 148,
    kd_blockers: i16 = 98,
    kd_king_attacks: i16 = 69,
    kd_flank_attack_sq_num: i16 = 3, // * flank^2 / 8
    kd_no_queen: i16 = 873,
    kd_knight_defender: i16 = 100,
    kd_shelter_mg_num: i16 = 6, // * mg(shelter) / 8
    kd_flank_defense: i16 = 4,
    kd_offset: i16 = 37,
    // 3. Space weight knob (1: scale numerator out of 256 -> 16/256 == /16)
    space_weight_num: i16 = 16,
};

pub const defaults: Values = .{};

pub inline fn pieceValue(p: *const Values, pt: types.PieceType) Score2 {
    const idx = pt.index() - 1;
    return .{ .mg = p.piece_mg[idx], .eg = p.piece_eg[idx] };
}

pub inline fn pstValue(p: *const Values, side: types.Color, pt: types.PieceType, sq: types.Square) Score2 {
    const idx = pt.index() - 1;
    const rel_sq: usize = if (side == .white) sq.index() else sq.flipRank().index();
    return .{ .mg = p.pst_mg[idx][rel_sq], .eg = p.pst_eg[idx][rel_sq] };
}

test "sf11_params connected and passed linearized seeds match exact formulas" {
    // Check a few boundary connected cells including negative EG truncation at r=1
    const r1_idx = connectedIndex(1, true, false, 0);
    // r=1: v = 7 * (2 + 1 - 0) + 0 = 21; eg = trunc(21 * -1 / 4) = -5
    try std.testing.expectEqual(@as(i16, 21), defaults.connected_mg[r1_idx]);
    try std.testing.expectEqual(@as(i16, -5), defaults.connected_eg[r1_idx]);

    // Check passed proximity exact integer distributivity at r=5 (ri=2, w=12), d=3
    try std.testing.expectEqual(@as(i16, @divTrunc(3 * 19, 4) * 12), defaults.passed_king_them_eg[2][2]);
    try std.testing.expectEqual(@as(i16, -(3 * 2) * 12), defaults.passed_king_us_eg[2][2]);
    try std.testing.expectEqual(@as(i16, -3 * 12), defaults.passed_king_us2_eg[2][2]);
    try std.testing.expectEqual(@as(i16, 0), defaults.passed_king_us2_eg[3][2]);
}
