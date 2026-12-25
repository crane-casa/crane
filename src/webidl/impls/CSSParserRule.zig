//! Implementation for CSSParserRule interface
//!
//! https://wicg.github.io/css-parser-api/#cssparserrule
//!
//! "Just a superclass", of the at-rules, the qualified rules and the declarations.

pub const State = @import("interfaces").CSSParserRule.State;

/// It holds nothing itself.
pub const InternalState = struct {
    /// The root of a chain whose other levels are kept by value (runtime.OwnState).
    pub const embedded_in_state = true;
};
