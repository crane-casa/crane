//! Implementation for CSSParserValue interface
//!
//! https://wicg.github.io/css-parser-api/#cssparservalue
//!
//! "Just a superclass", of the blocks and the functions.

pub const State = @import("interfaces").CSSParserValue.State;

/// It holds nothing itself.
pub const InternalState = struct {
    /// The root of a chain whose other levels are kept by value (runtime.OwnState).
    pub const embedded_in_state = true;
};
