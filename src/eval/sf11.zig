//! Rebuilt classical handcrafted evaluation (`B.1.1`) targeting exact integer
//! parity with Stockfish 11 (`9587eeeb`) composed with Manta's endgame,
//! unwinnable clamp, and rule-50 damping layers.
const std = @import("std");
const position = @import("../chess/position.zig");
const see = @import("../chess/see.zig");
const types = @import("../chess/types.zig");
const score = @import("../score.zig");
const contract = @import("contract.zig");
const hce_params = @import("hce_params.zig");
const sf11_material = @import("sf11_material.zig");
const sf11_params = @import("sf11_params.zig");
const sf11_pawns = @import("sf11_pawns.zig");
const sf11_terms = @import("sf11_terms.zig");
const trace = @import("trace.zig");

pub const params = sf11_params;
pub const material = sf11_material;
pub const pawns = sf11_pawns;
pub const terms = sf11_terms;

pub const Tapered = sf11_params.Tapered;
pub const TraceValue = trace.EvalTraceValue;

/// Exact integer breakdown emitted for parity verification against the pinned
/// Stockfish 11 (`9587eeeb`) reference fixture (`tests/data/sf11_parity_v1.tsv`).
pub const ReferenceBreakdown = struct {
    psq: Tapered = .{},
    imbalance: Tapered = .{},
    pawns: Tapered = .{},
    shelter: Tapered = .{},
    knights: Tapered = .{},
    bishops: Tapered = .{},
    rooks: Tapered = .{},
    queens: Tapered = .{},
    mobility: Tapered = .{},
    king: Tapered = .{},
    threats: Tapered = .{},
    passed: Tapered = .{},
    space: Tapered = .{},
    complexity: Tapered = .{},
    adjusted: Tapered = .{},
    lazy: u8 = 0,
    phase: u8 = 0,
    strong: u1 = 0,
    entrysf_w: u8 = 64,
    entrysf_b: u8 = 64,
    generalsf: i32 = 64,
    sf_applied: i32 = 64,
    v_pre_grain: i32 = 0,
    served_cp: i32 = 0,
    endgame_value_override: bool = false,
    endgame_scale_override: bool = false,
};

/// Evaluates Ticket 1+2+3 slices (`MaterialInfo`, `psq`, `imbalance`, `pawns`,
/// `shelter`, `knights`, `bishops`, `rooks`, `queens`, `mobility`) with exact
/// `sf_11` integer arithmetic using the supplied `PawnTable`.
pub fn evaluateUpToPieces(
    table: *sf11_pawns.PawnTable,
    pos: *const position.Position,
    p: *const sf11_params.Values,
) ReferenceBreakdown {
    const mi = sf11_material.computeMaterialInfo(pos, p);
    const psq = sf11_material.computePsq(pos, p);
    const pe = sf11_pawns.probe(table, pos, p);
    const pwn = Tapered.minus(pe.pawnScore(.white), pe.pawnScore(.black));
    const shl = Tapered.minus(pe.kingSafety(.white, pos, p), pe.kingSafety(.black, pos, p));

    var ctx = sf11_terms.EvalContext.init(pos, pe, p);
    const kn = Tapered.minus(ctx.piecesSide(.white, .knight), ctx.piecesSide(.black, .knight));
    const bi = Tapered.minus(ctx.piecesSide(.white, .bishop), ctx.piecesSide(.black, .bishop));
    const ro = Tapered.minus(ctx.piecesSide(.white, .rook), ctx.piecesSide(.black, .rook));
    const qu = Tapered.minus(ctx.piecesSide(.white, .queen), ctx.piecesSide(.black, .queen));
    const mob = Tapered.minus(ctx.mobility[0], ctx.mobility[1]);

    return .{
        .psq = psq,
        .imbalance = .{ .mg = mi.imbalance, .eg = mi.imbalance },
        .pawns = pwn,
        .shelter = shl,
        .knights = kn,
        .bishops = bi,
        .rooks = ro,
        .queens = qu,
        .mobility = mob,
        .phase = mi.phase,
        .entrysf_w = mi.factor[0],
        .entrysf_b = mi.factor[1],
    };
}

pub const Sf11 = struct {
    const Self = @This();

    params_ptr: *const sf11_params.Values = &sf11_params.defaults,

    pub const State = struct {
        pawn_table: sf11_pawns.PawnTable = .{},

        pub fn initHeap(self: *@This(), allocator: std.mem.Allocator) !void {
            try self.pawn_table.initHeap(allocator);
        }

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.pawn_table.deinit(allocator);
        }

        pub fn clear(self: *@This()) void {
            self.pawn_table.clear();
        }
    };

    pub const TraceEntry = TraceValue;

    /// Preserves `MAN-E19`'s centipawn SEE piece values during `B.1.1` so search
    /// SEE pruning stays isolated from the evaluator swap.
    pub const see_values: see.PieceValues = .{
        .pawn = hce_params.mg_val[types.PieceType.pawn.index()],
        .knight = hce_params.mg_val[types.PieceType.knight.index()],
        .bishop = hce_params.mg_val[types.PieceType.bishop.index()],
        .rook = hce_params.mg_val[types.PieceType.rook.index()],
        .queen = hce_params.mg_val[types.PieceType.queen.index()],
        .king = 0,
    };

    pub const backend: contract.Backend = .scalar;

    pub fn refresh(_: *const Self, _: *State, _: *const position.Position) void {}

    pub fn update(
        _: *const Self,
        _: *State,
        _: *const position.Position,
        _: contract.Update,
    ) void {}

    pub fn evaluate(
        comptime Sink: type,
        self: *const Self,
        evaluator_state: *State,
        pos: *const position.Position,
        sink: *Sink,
    ) score.Score {
        const br = evaluateUpToPieces(&evaluator_state.pawn_table, pos, self.params_ptr);
        var total = Tapered.plus(Tapered.plus(br.psq, br.imbalance), br.pawns);
        total.add(br.knights);
        total.add(br.bishops);
        total.add(br.rooks);
        total.add(br.queens);
        total.add(br.mobility);
        const ph: i32 = br.phase;
        const v = @divTrunc(total.mg * ph + total.eg * (128 - ph), 128);
        const s = sf11_params.structure_defaults;
        const white_cp = @divTrunc(v * s.conversion_s, 1024);
        const tempo_cp = @divTrunc(@as(i32, self.params_ptr.tempo) * s.conversion_s, 1024);
        const stm_cp = (if (pos.side_to_move == .white) white_cp else -white_cp) + tempo_cp;
        const clamped = std.math.clamp(stm_cp, -s.general_eval_clamp, s.general_eval_clamp);
        sink.emit("total", TraceValue{ .total = clamped });
        return score.Score.fromOrdinary(clamped).?;
    }
};

comptime {
    contract.requireEvaluator(Sf11);
}
