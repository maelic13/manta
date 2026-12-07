//! Exact integer parity test suite against the pinned Stockfish 11 (`9587eeeb`)
//! reference fixture (`tests/data/sf11_parity_v1.tsv`).
const std = @import("std");
const manta = @import("manta");

const chess = manta.chess;
const sf11 = manta.eval.sf11;

const fixture_path = "tests/data/sf11_parity_v1.tsv";

const RefRow = struct {
    source: []const u8,
    band: []const u8,
    fen: []const u8,
    specialised: i32,
    registered: i32,
    lazy: i32,
    psq_mg: i32,
    psq_eg: i32,
    imbalance_mg: i32,
    imbalance_eg: i32,
    pawns_mg: i32,
    pawns_eg: i32,
    shelter_mg: i32,
    shelter_eg: i32,
    knights_mg: i32,
    knights_eg: i32,
    bishops_mg: i32,
    bishops_eg: i32,
    rooks_mg: i32,
    rooks_eg: i32,
    queens_mg: i32,
    queens_eg: i32,
    mobility_mg: i32,
    mobility_eg: i32,
    king_mg: i32,
    king_eg: i32,
    threats_mg: i32,
    threats_eg: i32,
    passed_mg: i32,
    passed_eg: i32,
    space_mg: i32,
    space_eg: i32,
    complexity_mg: i32,
    complexity_eg: i32,
    adjusted_mg: i32,
    adjusted_eg: i32,
    ph: i32,
    strong: i32,
    entrysf_w: i32,
    entrysf_b: i32,
    scalefn: i32,
    generalsf: i32,
    sf_applied: i32,
    v_pre_grain: i32,
    final_evalraw: i32,
};

fn nextInt(it: *std.mem.SplitIterator(u8, .scalar)) !i32 {
    const tok = it.next() orelse return error.InvalidFixtureRow;
    return try std.fmt.parseInt(i32, tok, 10);
}

fn parseRow(line: []const u8) !RefRow {
    var it = std.mem.splitScalar(u8, line, '\t');
    const source = it.next() orelse return error.InvalidFixtureRow;
    const band = it.next() orelse return error.InvalidFixtureRow;
    const fen = it.next() orelse return error.InvalidFixtureRow;
    const row = RefRow{
        .source = source,
        .band = band,
        .fen = fen,
        .specialised = try nextInt(&it),
        .registered = try nextInt(&it),
        .lazy = try nextInt(&it),
        .psq_mg = try nextInt(&it),
        .psq_eg = try nextInt(&it),
        .imbalance_mg = try nextInt(&it),
        .imbalance_eg = try nextInt(&it),
        .pawns_mg = try nextInt(&it),
        .pawns_eg = try nextInt(&it),
        .shelter_mg = try nextInt(&it),
        .shelter_eg = try nextInt(&it),
        .knights_mg = try nextInt(&it),
        .knights_eg = try nextInt(&it),
        .bishops_mg = try nextInt(&it),
        .bishops_eg = try nextInt(&it),
        .rooks_mg = try nextInt(&it),
        .rooks_eg = try nextInt(&it),
        .queens_mg = try nextInt(&it),
        .queens_eg = try nextInt(&it),
        .mobility_mg = try nextInt(&it),
        .mobility_eg = try nextInt(&it),
        .king_mg = try nextInt(&it),
        .king_eg = try nextInt(&it),
        .threats_mg = try nextInt(&it),
        .threats_eg = try nextInt(&it),
        .passed_mg = try nextInt(&it),
        .passed_eg = try nextInt(&it),
        .space_mg = try nextInt(&it),
        .space_eg = try nextInt(&it),
        .complexity_mg = try nextInt(&it),
        .complexity_eg = try nextInt(&it),
        .adjusted_mg = try nextInt(&it),
        .adjusted_eg = try nextInt(&it),
        .ph = try nextInt(&it),
        .strong = try nextInt(&it),
        .entrysf_w = try nextInt(&it),
        .entrysf_b = try nextInt(&it),
        .scalefn = try nextInt(&it),
        .generalsf = try nextInt(&it),
        .sf_applied = try nextInt(&it),
        .v_pre_grain = try nextInt(&it),
        .final_evalraw = try nextInt(&it),
    };
    if (it.next() != null) return error.ExtraFixtureColumns;
    return row;
}

test "sf11 Ticket 1+2+3 exact integer parity: psq, phase, entrysf, imbalance, pawns, shelter, pieces, mobility" {
    const allocator = std.testing.allocator;
    const raw = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        fixture_path,
        allocator,
        .limited(16 * 1024 * 1024),
    );
    defer allocator.free(raw);

    var lines = std.mem.splitScalar(u8, raw, '\n');
    const header = lines.next() orelse return error.EmptyFixture;
    try std.testing.expect(std.mem.startsWith(u8, header, "source\tband\tfen\tspecialised"));

    var warm_table: sf11.pawns.PawnTable = .{};
    try warm_table.initHeap(allocator);
    defer warm_table.deinit(allocator);

    var total_rows: usize = 0;
    var general_rows: usize = 0;
    var non_registered_rows: usize = 0;
    var non_lazy1_rows: usize = 0;

    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        const row = try parseRow(line);
        total_rows += 1;

        var state: chess.position.PositionState = .{};
        const pos = try chess.fen.parse(row.fen, &state);
        const br_warm = sf11.evaluateUpToPieces(&warm_table, &pos, &sf11.params.defaults);

        var cold_table: sf11.pawns.PawnTable = .{};
        const br_cold = sf11.evaluateUpToPieces(&cold_table, &pos, &sf11.params.defaults);
        try std.testing.expectEqual(br_cold.pawns, br_warm.pawns);
        try std.testing.expectEqual(br_cold.shelter, br_warm.shelter);

        try std.testing.expectEqual(row.ph, @as(i32, br_warm.phase));
        if (row.specialised == 0) {
            general_rows += 1;
            try std.testing.expectEqual(row.psq_mg, br_warm.psq.mg);
            try std.testing.expectEqual(row.psq_eg, br_warm.psq.eg);
            try std.testing.expectEqual(row.pawns_mg, br_warm.pawns.mg);
            try std.testing.expectEqual(row.pawns_eg, br_warm.pawns.eg);
            try std.testing.expectEqual(row.shelter_mg, br_warm.shelter.mg);
            try std.testing.expectEqual(row.shelter_eg, br_warm.shelter.eg);
            if (row.lazy != 1) {
                non_lazy1_rows += 1;
                try std.testing.expectEqual(row.knights_mg, br_warm.knights.mg);
                try std.testing.expectEqual(row.knights_eg, br_warm.knights.eg);
                try std.testing.expectEqual(row.bishops_mg, br_warm.bishops.mg);
                try std.testing.expectEqual(row.bishops_eg, br_warm.bishops.eg);
                try std.testing.expectEqual(row.rooks_mg, br_warm.rooks.mg);
                try std.testing.expectEqual(row.rooks_eg, br_warm.rooks.eg);
                try std.testing.expectEqual(row.queens_mg, br_warm.queens.mg);
                try std.testing.expectEqual(row.queens_eg, br_warm.queens.eg);
                try std.testing.expectEqual(row.mobility_mg, br_warm.mobility.mg);
                try std.testing.expectEqual(row.mobility_eg, br_warm.mobility.eg);
            }
            if (row.registered == 0) {
                non_registered_rows += 1;
                try std.testing.expectEqual(row.imbalance_mg, br_warm.imbalance.mg);
                try std.testing.expectEqual(row.imbalance_eg, br_warm.imbalance.eg);
                try std.testing.expectEqual(row.entrysf_w, @as(i32, br_warm.entrysf_w));
                try std.testing.expectEqual(row.entrysf_b, @as(i32, br_warm.entrysf_b));
            }
        }
    }

    try std.testing.expect(total_rows >= 12_000);
    try std.testing.expect(general_rows >= 11_000);
    try std.testing.expect(non_registered_rows >= 11_000);
    try std.testing.expect(non_lazy1_rows >= 10_000);
}
