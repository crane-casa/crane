//! Filter Effects: this leaf inherits its component-transfer implementation.
//! Its generated construction/destruction chain owns all parent state.
const interfaces = @import("interfaces");
pub const State = interfaces.SVGFEFuncBElement.State;
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};
