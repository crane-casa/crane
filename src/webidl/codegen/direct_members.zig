//! Direct members: the DOM members that only read their object, which the binding answers with a function of the object
//! alone (lane bind621, GitHub #621; engines/v8 direct_members.zig says what the binding leaves out for them, and what
//! Gecko and WebKit do for the same members).
//!
//! An entry is a promise about the member's algorithm: it reads its object, or two nodes, and changes nothing a program
//! can see - no object made, no script run, no exception thrown. A member that does more in some states is one for the
//! rest: `removeAttribute` with no such attribute, `matches` and `querySelector` with a selector that parses. IDL has no word for that - Gecko adds its own, [Pure] and
//! [Affects=Nothing] - so it is declared here, a member at a time. The promise is kept by the TYPE of what the impl
//! declares, `direct_<member>`:
//!
//!     fn (node: *const NodeBase) T                                 an attribute, or an operation with no argument
//!     fn (node: *const NodeBase, other: ?*const NodeBase) T        an operation with one `Node?` argument
//!     fn (node: *const NodeBase, text: dom.CallText) T             an operation with one `DOMString` argument
//!     fn (node: *const NodeBase, index: u32) T                     an operation with one `unsigned long` argument
//!
//! - or, for an interface whose objects are no nodes, the same with `state: *const State`, its generated State, first.
//!
//! An operation that MAKES a node from a name says so (`makes`), and declares
//!
//!     fn (node: *const NodeBase, text: dom.CallText) error{AskGeneric}!*NodeBase
//!
//! which answers the node it made, or `error.AskGeneric` with nothing made. Its other arguments are optional ones, and a
//! call that passes any is the generic callback's: the function is not asked. The binding gives the node its wrapper as the
//! call's last step.
//!
//! T is a boolean, an integer, `?*const NodeBase`, `?*const runtime.Instance`, `[]const u8` (or null for `DOMString?`) or
//! nothing, or an error union of one with `error.AskGeneric` for a state the generic callback should answer. A text is BORROWED: an argument's for the
//! call, a result's from the node, whose bytes the binding hands to script before anything else runs. It is given
//! nothing to make an object or run script with. A member with an
//! entry and no such function does not compile.
//!
//! Codegen writes each entry beside the member's other delegates - in its definer's own module, and by alias in every
//! interface that includes a mixin's - and refuses one whose IDL asks for a step the direct path leaves out (`refusal`).
//! An entry that names no member of its definer writes nothing: a generation over part of the IDL - every codegen test's
//! - has a `Node` of its own. tests/html/bind621_direct_members_test.zig counts a call of each entry, over the whole.

const std = @import("std");
const types = @import("types.zig");
const same_object_children = @import("same_object_children.zig");

pub const Entry = struct {
    /// The interface or mixin that declares the member.
    definer: []const u8,
    member: []const u8,
    /// The member is an operation that makes the node it answers.
    makes: bool = false,
};

pub const entries = [_]Entry{
    .{ .definer = "Node", .member = "nodeType" },
    .{ .definer = "Node", .member = "isConnected" },
    .{ .definer = "Node", .member = "ownerDocument" },
    .{ .definer = "Node", .member = "parentNode" },
    .{ .definer = "Node", .member = "parentElement" },
    .{ .definer = "Node", .member = "firstChild" },
    .{ .definer = "Node", .member = "lastChild" },
    .{ .definer = "Node", .member = "previousSibling" },
    .{ .definer = "Node", .member = "nextSibling" },
    .{ .definer = "Node", .member = "hasChildNodes" },
    .{ .definer = "Node", .member = "isSameNode" },
    .{ .definer = "Node", .member = "contains" },
    .{ .definer = "ParentNode", .member = "firstElementChild" },
    .{ .definer = "ParentNode", .member = "lastElementChild" },
    .{ .definer = "ParentNode", .member = "childElementCount" },
    .{ .definer = "ParentNode", .member = "querySelector" },
    .{ .definer = "NonDocumentTypeChildNode", .member = "previousElementSibling" },
    .{ .definer = "NonDocumentTypeChildNode", .member = "nextElementSibling" },
    .{ .definer = "NonElementParentNode", .member = "getElementById" },
    .{ .definer = "Element", .member = "id" },
    .{ .definer = "Element", .member = "className" },
    .{ .definer = "Element", .member = "localName" },
    .{ .definer = "Element", .member = "tagName" },
    .{ .definer = "Element", .member = "getAttribute" },
    .{ .definer = "Element", .member = "hasAttribute" },
    .{ .definer = "Element", .member = "removeAttribute" },
    .{ .definer = "Element", .member = "matches" },
    .{ .definer = "Element", .member = "closest" },
    .{ .definer = "Document", .member = "documentElement" },
    .{ .definer = "Document", .member = "head" },
    .{ .definer = "Document", .member = "body" },
    .{ .definer = "Document", .member = "createElement", .makes = true },
    .{ .definer = "NodeList", .member = "length" },
    .{ .definer = "NodeList", .member = "item" },
    .{ .definer = "DOMTokenList", .member = "length" },
    .{ .definer = "DOMTokenList", .member = "contains" },
    .{ .definer = "AbortSignal", .member = "aborted" },
    .{ .definer = "Event", .member = "type" },
    .{ .definer = "Event", .member = "target" },
    .{ .definer = "Event", .member = "srcElement" },
    .{ .definer = "Event", .member = "currentTarget" },
    .{ .definer = "Event", .member = "eventPhase" },
    .{ .definer = "Event", .member = "cancelBubble" },
    .{ .definer = "Event", .member = "bubbles" },
    .{ .definer = "Event", .member = "cancelable" },
    .{ .definer = "Event", .member = "returnValue" },
    .{ .definer = "Event", .member = "defaultPrevented" },
    .{ .definer = "Event", .member = "composed" },
    .{ .definer = "MutationRecord", .member = "type" },
    .{ .definer = "MutationRecord", .member = "target" },
    .{ .definer = "TreeWalker", .member = "root" },
    .{ .definer = "TreeWalker", .member = "currentNode" },
    .{ .definer = "NodeIterator", .member = "root" },
    .{ .definer = "NodeIterator", .member = "referenceNode" },
    .{ .definer = "NodeIterator", .member = "pointerBeforeReferenceNode" },
};

pub const CheckError = error{DirectMember};

pub fn has(list: []const Entry, definer: []const u8, member: []const u8) bool {
    for (list) |entry| {
        if (std.mem.eql(u8, entry.definer, definer) and std.mem.eql(u8, entry.member, member)) return true;
    }
    return false;
}

/// The result types the direct path sets: a boolean, an integer a Smi or a heap number holds, a node, a string.
const result_types = [_][]const u8{ "bool", "u8", "u16", "i16", "i32", "u32", "*runtime.Instance", "runtime.DOMString" };

/// An operation's.
const operation_result_types = [_][]const u8{ "boolean", "DOMString", "Node", "Element", "undefined" };

/// The extended attributes whose steps the direct path does not run. [CEReactions] is none of them: its steps (HTML
/// 4.13.6) run the reactions the member enqueued, a direct member changes nothing that enqueues one, and a state in
/// which the member would is `error.AskGeneric`'s.
const refused_attributes = [_][]const u8{ "SameObject", "NewObject", "LegacyLenientThis" };

fn refusedAttribute(ext_attrs: []const types.ExtendedAttribute) ?[]const u8 {
    for (ext_attrs) |ext| {
        for (refused_attributes) |name| if (std.mem.eql(u8, ext.name, name)) return name;
    }
    return null;
}

/// Why `attr`, whose getter returns `return_type`, cannot be a direct member, or null when it can. A writable
/// attribute's getter can, its setter keeping its own path. [Reflect] is no refusal: the getter reads a content
/// attribute, and an impl that declares it does so (Element.id).
pub fn refusal(attr: types.Attribute, return_type: []const u8) ?[]const u8 {
    if (attr.static) return "it is static";
    if (refusedAttribute(attr.extAttrs) != null) return "its extended attribute asks for a step the direct path does not run";
    return typeRefusal(return_type);
}

fn typeRefusal(return_type: []const u8) ?[]const u8 {
    for (result_types) |name| if (std.mem.eql(u8, name, return_type)) return null;
    return "its type is not a boolean, an integer, a node or a DOMString";
}

/// Why the operation `op` cannot be a direct member, or null when it can. `overloads` is how many operations of its
/// definer have its name.
pub fn operationRefusal(op: types.Operation, overloads: usize) ?[]const u8 {
    if (op.static) return "it is static";
    if (overloads != 1) return "it is overloaded";
    if (refusedAttribute(op.extAttrs) != null) return "its extended attribute asks for a step the direct path does not run";
    if (op.arguments.len > 1) return "it takes more than one argument";
    if (op.arguments.len == 1) {
        const argument = op.arguments[0];
        const node = argument.idlType.nullable and std.mem.eql(u8, argument.idlType.type, "Node");
        const plain = !argument.idlType.nullable and argument.extAttrs.len == 0;
        const string = plain and std.mem.eql(u8, argument.idlType.type, "DOMString");
        const index = plain and std.mem.eql(u8, argument.idlType.type, "unsigned long");
        if (argument.optional or argument.variadic or !(node or string or index)) return "its argument is not a required `Node?`, `DOMString` or `unsigned long`";
    }
    for (operation_result_types) |name| if (std.mem.eql(u8, name, op.idlType.type)) return null;
    return "its result is not a boolean, a string, a node or nothing";
}

/// Why the operation `op` cannot be a direct member that makes a node, or null when it can: it answers a node of its own
/// making ([NewObject]) for a name, its one required argument.
pub fn makerRefusal(op: types.Operation, overloads: usize) ?[]const u8 {
    if (op.static) return "it is static";
    if (overloads != 1) return "it is overloaded";
    var new_object = false;
    for (op.extAttrs) |ext| {
        if (std.mem.eql(u8, ext.name, "NewObject")) new_object = true;
        if (std.mem.eql(u8, ext.name, "LegacyLenientThis")) return "its extended attribute asks for a step the direct path does not run";
    }
    if (!new_object) return "it makes no [NewObject]";
    if (op.arguments.len == 0) return "it takes no name";
    for (op.arguments, 0..) |argument, i| {
        if (i == 0) {
            if (argument.optional or argument.variadic or argument.idlType.nullable or argument.extAttrs.len != 0 or !std.mem.eql(u8, argument.idlType.type, "DOMString")) return "its first argument is not a required `DOMString`";
        } else if (!argument.optional) return "it takes more than one required argument";
    }
    const node = std.mem.eql(u8, op.idlType.type, "Node") or std.mem.eql(u8, op.idlType.type, "Element");
    return if (node and !op.idlType.nullable) null else "its result is not a node";
}

/// Every entry of `definer`, checked against its own members: each that names one names one `refusal`,
/// `operationRefusal` or `makerRefusal` allows. `types_of` answers an attribute's getter return type (`returnType(attr)`).
pub fn check(
    definer: []const u8,
    own_attributes: []const types.Attribute,
    every_operation: []const types.Operation,
    list: []const Entry,
    types_of: anytype,
) CheckError!void {
    for (list) |entry| {
        if (!std.mem.eql(u8, entry.definer, definer)) continue;
        const why = refusalOf(definer, entry, own_attributes, every_operation, types_of) orelse continue;
        std.debug.print("codegen: direct_members.zig: {s}.{s} cannot be a direct member: {s}\n", .{ definer, entry.member, why });
        return error.DirectMember;
    }
}

fn refusalOf(definer: []const u8, entry: Entry, own_attributes: []const types.Attribute, every_operation: []const types.Operation, types_of: anytype) ?[]const u8 {
    const member = entry.member;
    for (own_attributes) |attr| {
        if (attr.mixin != null or !std.mem.eql(u8, attr.name, member)) continue;
        // [SameObject] asks for a step where codegen caches the child. A node the object holds is cached nowhere.
        if (same_object_children.isHeldNode(definer, member)) return typeRefusal(types_of.returnType(attr));
        return if (entry.makes) "an attribute makes no node" else refusal(attr, types_of.returnType(attr));
    }
    var found: ?types.Operation = null;
    var overloads: usize = 0;
    for (every_operation) |op| {
        if (op.mixin != null or op.name == null or !std.mem.eql(u8, op.name.?, member)) continue;
        if (found == null) found = op;
        overloads += 1;
    }
    const op = found orelse return null;
    return if (entry.makes) makerRefusal(op, overloads) else operationRefusal(op, overloads);
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const Typed = struct {
    answer: []const u8,

    fn returnType(self: Typed, _: types.Attribute) []const u8 {
        return self.answer;
    }
};

test "an attribute that is a boolean, an integer, a node or a string can be a direct member; one that is not, or that caches, cannot" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    var reflect = [_]types.ExtendedAttribute{.{ .name = "Reflect" }};
    var reactions = [_]types.ExtendedAttribute{.{ .name = "CEReactions" }};
    const plain: types.Attribute = .{ .name = "a", .idlType = .{ .type = "Node" }, .readonly = true };
    for (result_types) |name| try testing.expectEqual(@as(?[]const u8, null), refusal(plain, name));
    try testing.expect(refusal(plain, "runtime.USVString") != null);
    try testing.expect(refusal(plain, "runtime.JSValue") != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .static = true }, "bool") != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .extAttrs = &same_object }, "*runtime.Instance") != null);
    try testing.expectEqual(@as(?[]const u8, null), refusal(.{ .name = "a", .idlType = .{ .type = "DOMString" }, .extAttrs = &reflect }, "runtime.DOMString"));
    // A getter enqueues no reaction.
    try testing.expectEqual(@as(?[]const u8, null), refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .extAttrs = &reactions }, "*runtime.Instance"));
}

test "a [SameObject] attribute can be a direct member where its value is a node the object holds, and nowhere else" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    const attributes = [_]types.Attribute{.{ .name = "target", .idlType = .{ .type = "Node" }, .readonly = true, .extAttrs = &same_object }};
    const node: Typed = .{ .answer = "*runtime.Instance" };
    try check("MutationRecord", &attributes, &.{}, &.{.{ .definer = "MutationRecord", .member = "target" }}, node);
    try testing.expectError(error.DirectMember, check("MutationRecord", &attributes, &.{}, &.{.{ .definer = "MutationRecord", .member = "target" }}, Typed{ .answer = "runtime.JSValue" }));
    try testing.expectError(error.DirectMember, check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "target" }}, node));
}

test "an operation can be a direct member with no argument or one required `Node?`, `DOMString` or `unsigned long`" {
    var reactions = [_]types.ExtendedAttribute{.{ .name = "CEReactions" }};
    var node_or_null = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node", .nullable = true } }};
    var node = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node" } }};
    var string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "DOMString" } }};
    var scalar_string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "USVString" } }};
    var null_to_empty = [_]types.ExtendedAttribute{.{ .name = "LegacyNullToEmptyString" }};
    var marked_string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "DOMString" }, .extAttrs = &null_to_empty }};
    var index = [_]types.Argument{.{ .name = "index", .idlType = .{ .type = "unsigned long" } }};
    var clamp = [_]types.ExtendedAttribute{.{ .name = "Clamp" }};
    var clamped = [_]types.Argument{.{ .name = "index", .idlType = .{ .type = "unsigned long" }, .extAttrs = &clamp }};
    var optional = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node", .nullable = true }, .optional = true }};
    const boolean: types.IDLType = .{ .type = "boolean" };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node_or_null }, 1));
    // `Node` alone throws a TypeError for null: the conversion's.
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &string }, 1));
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &scalar_string }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &index }, 1));
    // [Clamp] and [EnforceRange] are other conversions.
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &clamped }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &marked_string }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &optional }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean }, 2) != null);
    // A direct member enqueues no reaction, so it has none to run.
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .extAttrs = &reactions }, 1));
    var new_object = [_]types.ExtendedAttribute{.{ .name = "NewObject" }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Element" }, .extAttrs = &new_object }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "Element", .nullable = true } }, 1));
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "NodeList" } }, 1) != null);
}

test "an operation that makes a node is a direct member of its own kind: a [NewObject] for one name, whatever is optional" {
    var made = [_]types.ExtendedAttribute{ .{ .name = "CEReactions" }, .{ .name = "NewObject" } };
    const name: types.Argument = .{ .name = "localName", .idlType = .{ .type = "DOMString" } };
    const options: types.Argument = .{ .name = "options", .idlType = .{ .type = "ElementCreationOptions" }, .optional = true };
    var name_and_options = [_]types.Argument{ name, options };
    var two_names = [_]types.Argument{ name, name };
    var maybe_name = [_]types.Argument{options};
    const element: types.IDLType = .{ .type = "Element" };
    const op: types.Operation = .{ .name = "make", .idlType = element, .extAttrs = &made, .arguments = &name_and_options };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(op, 1));
    try testing.expect(makerRefusal(op, 2) != null);
    // It is no direct member of the other kind, nor is one of that kind a maker.
    try testing.expect(operationRefusal(op, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .arguments = &name_and_options }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &two_names }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &maybe_name }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "Element", .nullable = true }, .extAttrs = &made, .arguments = &name_and_options }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "Range" }, .extAttrs = &made, .arguments = &name_and_options }, 1) != null);
    try check("Box", &.{}, &.{op}, &.{.{ .definer = "Box", .member = "make", .makes = true }}, Typed{ .answer = "" });
}

test "an entry is checked against its definer's own member, and one that names none is no error" {
    const attributes = [_]types.Attribute{
        .{ .name = "nodeType", .idlType = .{ .type = "unsigned short" }, .readonly = true },
        .{ .name = "firstElementChild", .idlType = .{ .type = "Element" }, .readonly = true, .mixin = "ParentNode" },
    };
    const list = [_]Entry{.{ .definer = "Box", .member = "nodeType" }};
    try check("Box", &attributes, &.{}, &list, Typed{ .answer = "u16" });
    try testing.expectError(error.DirectMember, check("Box", &attributes, &.{}, &list, Typed{ .answer = "runtime.JSValue" }));
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "missing" }}, Typed{ .answer = "u16" });
    // A mixin's member is listed under the mixin, and checked there.
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "firstElementChild" }}, Typed{ .answer = "runtime.JSValue" });
    // Another definer's entries are not this one's.
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Other", .member = "missing" }}, Typed{ .answer = "u16" });
}
