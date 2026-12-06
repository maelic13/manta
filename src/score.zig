//! Search score domain, decisive bands, and evaluator-scale conversion.
const std = @import("std");
const chess_position = @import("chess/position.zig");
const chess_types = @import("chess/types.zig");

pub const max_ply: usize = chess_types.max_ply;
pub const units_per_pawn: i32 = 100;

pub const mate_raw: i32 = 32_000;
pub const infinity_raw: i32 = 32_001;
pub const none_raw: i32 = 32_002;
pub const mate_min_raw: i32 = mate_raw - max_ply;

// Future tablebase scores have one distinct value per possible search ply.
// Search owns their eventual distance semantics; evaluation may not enter them.
pub const tablebase_max_raw: i32 = mate_min_raw - 1;
pub const tablebase_min_raw: i32 = mate_min_raw - max_ply;
pub const ordinary_max_raw: i32 = tablebase_min_raw - 1;

pub const Score = struct {
    raw_value: i32,

    pub const zero: Score = .{ .raw_value = 0 };
    pub const mate: Score = .{ .raw_value = mate_raw };
    pub const infinity: Score = .{ .raw_value = infinity_raw };
    pub const none: Score = .{ .raw_value = none_raw };

    pub fn fromOrdinary(raw_value: i32) ?Score {
        if (raw_value < -ordinary_max_raw or raw_value > ordinary_max_raw) return null;
        return .{ .raw_value = raw_value };
    }

    pub fn mateIn(plies: usize) ?Score {
        if (plies > max_ply) return null;
        return .{ .raw_value = mate_raw - @as(i32, @intCast(plies)) };
    }

    pub fn matedIn(plies: usize) ?Score {
        if (plies > max_ply) return null;
        return .{ .raw_value = -mate_raw + @as(i32, @intCast(plies)) };
    }

    pub fn raw(self: Score) i32 {
        return self.raw_value;
    }

    pub fn isOrdinary(self: Score) bool {
        return self.raw_value >= -ordinary_max_raw and self.raw_value <= ordinary_max_raw;
    }

    pub fn isValid(self: Score) bool {
        return (self.raw_value >= -infinity_raw and self.raw_value <= infinity_raw) or self.isNone();
    }

    pub fn isTablebase(self: Score) bool {
        const magnitude = magnitudeOf(self.raw_value);
        return magnitude >= @as(u32, tablebase_min_raw) and magnitude <= @as(u32, tablebase_max_raw);
    }

    pub fn isMate(self: Score) bool {
        const magnitude = magnitudeOf(self.raw_value);
        return magnitude >= @as(u32, mate_min_raw) and magnitude <= @as(u32, mate_raw);
    }

    pub fn isNone(self: Score) bool {
        return self.raw_value == none_raw;
    }

    pub fn mateDistance(self: Score) ?i32 {
        if (!self.isMate()) return null;
        if (self.raw_value > 0) return mate_raw - self.raw_value;
        return -(mate_raw + self.raw_value);
    }

    pub fn negate(self: Score) ?Score {
        if (!self.isValid() or self.isNone()) return null;
        return .{ .raw_value = -self.raw_value };
    }
};

pub const EvaluatorScale = struct {
    internal_units_per_pawn: u32,

    /// Converts an evaluator-local value to Manta's stable search/cp scale.
    /// Division truncates toward zero, preserving exact color antisymmetry.
    pub fn toSearch(self: EvaluatorScale, internal_value: i32) ?Score {
        if (self.internal_units_per_pawn == 0) return null;
        const numerator = @as(i64, internal_value) * units_per_pawn;
        const converted = @divTrunc(numerator, @as(i64, self.internal_units_per_pawn));
        if (converted < -ordinary_max_raw or converted > ordinary_max_raw) return null;
        return Score.fromOrdinary(@intCast(converted));
    }
};

pub fn toCentipawns(value: Score) ?i32 {
    if (!value.isOrdinary()) return null;
    return value.raw();
}

/// Side-to-move win/draw/loss probabilities in permille (`win + draw + loss == 1000`).
pub const Wdl = struct {
    win: u16,
    draw: u16,
    loss: u16,
};

/// Material-dependent cubic logistic WDL model (`a(m)`, `b(m)` over normalized
/// non-king material `m / 58.0`), following the Stockfish-form UCI_ShowWDL
/// parameterization so future self-play calibration updates only these
/// coefficients without changing score or UCI plumbing.
pub const WdlModel = struct {
    pub const min_material: u16 = 17;
    pub const max_material: u16 = 78;
    pub const norm_material: f64 = 58.0;
    const score_clamp: f64 = 4000.0;

    /// Cubic coefficients `[c3, c2, c1, c0]` for the 50%-win centipawn threshold `a(m)`.
    a: [4]f64,
    /// Cubic coefficients `[c3, c2, c1, c0]` for the logistic spread `b(m)`.
    b: [4]f64,

    /// Provisional classical Manta-scale defaults prior to own-game WDL fitting.
    pub const default: WdlModel = .{
        .a = .{ 0.0, 0.0, 20.0, 160.0 },
        .b = .{ 0.0, 0.0, 10.0, 50.0 },
    };

    pub fn params(self: WdlModel, material: u16) struct { a: f64, b: f64 } {
        const clamped = std.math.clamp(material, min_material, max_material);
        const x = @as(f64, @floatFromInt(clamped)) / norm_material;
        const a_val = ((self.a[0] * x + self.a[1]) * x + self.a[2]) * x + self.a[3];
        const b_val = ((self.b[0] * x + self.b[1]) * x + self.b[2]) * x + self.b[3];
        return .{ .a = a_val, .b = b_val };
    }

    pub fn winRatePermille(self: WdlModel, centipawns: i32, material: u16) u16 {
        const p = self.params(material);
        const v = std.math.clamp(@as(f64, @floatFromInt(centipawns)), -score_clamp, score_clamp);
        const exponent = (p.a - v) / p.b;
        if (exponent >= 40.0) return 0;
        if (exponent <= -40.0) return 1000;
        const raw = 1000.0 / (1.0 + @exp(exponent));
        return @intFromFloat(std.math.clamp(@round(raw), 0.0, 1000.0));
    }

    pub fn compute(self: WdlModel, value: Score, material: u16) Wdl {
        if (value.isMate() or value.isTablebase()) {
            return if (value.raw() > 0)
                .{ .win = 1000, .draw = 0, .loss = 0 }
            else
                .{ .win = 0, .draw = 0, .loss = 1000 };
        }
        const cp = value.raw();
        const win = self.winRatePermille(cp, material);
        const loss_raw = self.winRatePermille(-cp, material);
        const loss = @min(loss_raw, 1000 - win);
        return .{
            .win = win,
            .draw = 1000 - win - loss,
            .loss = loss,
        };
    }
};

/// Non-king material sum (`P=1, N=3, B=3, R=5, Q=9`) used to parameterize WDL.
pub fn wdlMaterial(position: *const chess_position.Position) u16 {
    const by_type = position.physical.by_type;
    const pawns: u16 = @intCast(@popCount(by_type[chess_types.PieceType.pawn.index()]));
    const knights: u16 = @intCast(@popCount(by_type[chess_types.PieceType.knight.index()]));
    const bishops: u16 = @intCast(@popCount(by_type[chess_types.PieceType.bishop.index()]));
    const rooks: u16 = @intCast(@popCount(by_type[chess_types.PieceType.rook.index()]));
    const queens: u16 = @intCast(@popCount(by_type[chess_types.PieceType.queen.index()]));
    return pawns + 3 * knights + 3 * bishops + 5 * rooks + 9 * queens;
}

pub fn wdl(value: Score, material: u16) Wdl {
    return WdlModel.default.compute(value, material);
}

fn magnitudeOf(value: i32) u32 {
    const widened = @as(i64, value);
    return @intCast(if (widened < 0) -widened else widened);
}

comptime {
    std.debug.assert(@sizeOf(Score) == @sizeOf(i32));
    std.debug.assert(max_ply == 256);
    std.debug.assert(mate_min_raw == 31_744);
    std.debug.assert(tablebase_min_raw == 31_488);
    std.debug.assert(ordinary_max_raw < tablebase_min_raw);
    std.debug.assert(tablebase_max_raw < mate_min_raw);
}

test "score bands separate static evaluation, tablebases, mates, and sentinels" {
    // SCORE-002/SCORE-005: evaluator output cannot collide with decisive proof.
    try std.testing.expect(Score.fromOrdinary(ordinary_max_raw) != null);
    try std.testing.expect(Score.fromOrdinary(tablebase_min_raw) == null);
    try std.testing.expect((Score{ .raw_value = tablebase_min_raw }).isTablebase());
    try std.testing.expect((Score{ .raw_value = -tablebase_max_raw }).isTablebase());
    try std.testing.expect(!(Score{ .raw_value = tablebase_max_raw }).isMate());
    try std.testing.expect((Score.mateIn(max_ply) orelse unreachable).isMate());
    try std.testing.expectEqual(@as(i32, mate_min_raw), (Score.mateIn(max_ply) orelse unreachable).raw());
    try std.testing.expect(Score.mateIn(max_ply + 1) == null);
    try std.testing.expect(Score.none.negate() == null);
    try std.testing.expect(!(Score{ .raw_value = std.math.minInt(i32) }).isMate());
    try std.testing.expect((Score{ .raw_value = std.math.minInt(i32) }).negate() == null);
}

test "mate distance follows signed side-to-move ply semantics" {
    // SCORE-004: wins and losses preserve their distance and ordering bands.
    const win = Score.mateIn(7) orelse unreachable;
    const loss = Score.matedIn(7) orelse unreachable;
    try std.testing.expectEqual(@as(?i32, 7), win.mateDistance());
    try std.testing.expectEqual(@as(?i32, -7), loss.mateDistance());
    try std.testing.expectEqual(loss, win.negate().?);
    try std.testing.expectEqual(Score.matedIn(0).?, Score.mate.negate().?);
}

test "evaluator scale conversion is color-antisymmetric and cp-safe" {
    // SCORE-001/SCORE-008: later internal scales cross one explicit boundary.
    const scale = EvaluatorScale{ .internal_units_per_pawn = 256 };
    const positive = scale.toSearch(385) orelse unreachable;
    const negative = scale.toSearch(-385) orelse unreachable;
    try std.testing.expectEqual(@as(i32, 150), positive.raw());
    try std.testing.expectEqual(-positive.raw(), negative.raw());
    try std.testing.expectEqual(positive.raw(), toCentipawns(positive).?);
    try std.testing.expect(toCentipawns(Score.mate) == null);
    try std.testing.expect((EvaluatorScale{ .internal_units_per_pawn = 0 }).toSearch(1) == null);
}

test "WDL model preserves sum-to-1000, antisymmetry, monotonicity, and decisive bands" {
    // UCI_ShowWDL contract: every valid score produces permille values summing
    // to 1000, symmetric under score negation, monotone in score, and decisive
    // on proven mate and tablebase bands.
    for ([_]u16{ 0, 17, 36, 58, 78, 120 }) |material| {
        const even = wdl(Score.zero, material);
        try std.testing.expectEqual(@as(u16, 1000), even.win + even.draw + even.loss);
        try std.testing.expectEqual(even.win, even.loss);
        try std.testing.expect(even.draw > even.win);

        var prev_win: u16 = 0;
        var prev_loss: u16 = 1000;
        for ([_]i32{ -4000, -1000, -300, -180, -100, -25, 0, 25, 100, 180, 300, 1000, 4000 }) |cp| {
            const pos = wdl(Score.fromOrdinary(cp).?, material);
            const neg = wdl(Score.fromOrdinary(-cp).?, material);
            try std.testing.expectEqual(@as(u16, 1000), pos.win + pos.draw + pos.loss);
            try std.testing.expectEqual(pos.win, neg.loss);
            try std.testing.expectEqual(pos.draw, neg.draw);
            try std.testing.expectEqual(pos.loss, neg.win);
            try std.testing.expect(pos.win >= prev_win);
            try std.testing.expect(pos.loss <= prev_loss);
            prev_win = pos.win;
            prev_loss = pos.loss;
        }

        // Decisive mate and tablebase scores map strictly to 1000/0/0 or 0/0/1000.
        try std.testing.expectEqual(Wdl{ .win = 1000, .draw = 0, .loss = 0 }, wdl(Score.mateIn(3).?, material));
        try std.testing.expectEqual(Wdl{ .win = 0, .draw = 0, .loss = 1000 }, wdl(Score.matedIn(3).?, material));
        try std.testing.expectEqual(Wdl{ .win = 0, .draw = 0, .loss = 1000 }, wdl(Score.matedIn(0).?, material));
        try std.testing.expectEqual(Wdl{ .win = 1000, .draw = 0, .loss = 0 }, wdl(.{ .raw_value = tablebase_max_raw }, material));
        try std.testing.expectEqual(Wdl{ .win = 0, .draw = 0, .loss = 1000 }, wdl(.{ .raw_value = -tablebase_max_raw }, material));
    }
}
