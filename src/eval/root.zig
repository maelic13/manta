//! Evaluator-facing score, phase, update, and diagnostic composition boundary.
pub const cohorts = @import("cohorts.zig");
pub const contract = @import("contract.zig");
pub const endgame = @import("endgame.zig");
pub const fit = @import("fit.zig");
pub const hce = @import("hce.zig");
pub const phase = @import("phase.zig");
pub const sf11 = @import("sf11.zig");
pub const sf11_fit = @import("sf11_fit.zig");
pub const sf11_material = @import("sf11_material.zig");
pub const sf11_params = @import("sf11_params.zig");
pub const sf11_pawns = @import("sf11_pawns.zig");
pub const sf11_terms = @import("sf11_terms.zig");
pub const trace = @import("trace.zig");
pub const winnability = @import("winnability.zig");

test {
    _ = cohorts;
    _ = contract;
    _ = endgame;
    _ = fit;
    _ = hce;
    _ = phase;
    _ = sf11;
    _ = sf11_fit;
    _ = sf11_material;
    _ = sf11_params;
    _ = sf11_pawns;
    _ = sf11_terms;
    _ = trace;
    _ = winnability;
}
