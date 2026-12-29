//! WebIDL typedef: CSSNumericValueOrCSSKeywordValueOrDOMString
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const runtime = @import("runtime");
const webidl = @import("webidl");
const typedefs = @import("root.zig");

pub const CSSNumericValueOrCSSKeywordValueOrDOMString = union(enum) {
    cssnumeric_value: *runtime.Instance,
    csskeyword_value: *runtime.Instance,
    domstring: runtime.DOMString,

    /// What each field's member type is, for the binding's union conversion
    /// (WebIDL 3.2.25; webidl.union_arms).
    pub const arms = [_]webidl.UnionArm{
        .{ .field = "cssnumeric_value", .kind = .{ .interface = "CSSNumericValue" } },
        .{ .field = "csskeyword_value", .kind = .{ .interface = "CSSKeywordValue" } },
        .{ .field = "domstring", .kind = .string },
    };
};
