//! Production handcrafted evaluation facade (`sf_11` classical HCE composed
//! with Manta's endgame, unwinnable clamp, and rule-50 damping layers).
const sf11 = @import("sf11.zig");
const trace = @import("trace.zig");

pub const Tapered = trace.EvalTapered;
pub const TraceValue = trace.EvalTraceValue;

/// Halfmove clock at which the remaining allowance starts to bound
/// conversion.
pub const rule_fifty_scale_start: u16 = 60;
/// The clock value at which the game is drawn on claim.
pub const rule_fifty_limit: u16 = 100;

/// Production classical evaluator.
pub const Hce = sf11.Sf11;
