//! DOM Level 3 XPath 1.4: what one evaluation gave, as a page reads it - a number, a text, a truth value, one node, or nodes in a row.
//!
//! A result keeps its nodes for script, and with each the tree it is in, one that is in no document too (dom.node_holds). An iterator also
//! keeps the document of the node it was asked at, whose version says whether the tree has changed since.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const invariant = @import("invariant");
const NodeBase = dom.NodeBase;
const NodeMemberHold = dom.node_holds.NodeMemberHold;
const Node = runtime.Instance;

pub const State = interfaces.XPathResult.State;
const Own = runtime.OwnState(State, InternalState);
pub const ImplError = error{ TypeError, InvalidStateError, OutOfMemory };
pub const construction_args = .{ "result_type", "number_value", "string_value", "boolean_value", "nodes", "document" };

const node_slot: engine.TracedSlot = .{ .name = "xpath:node" };
const document_slot: engine.TracedSlot = .{ .name = "xpath:document" };

const Type = enum(u16) {
    any = 0,
    number = 1,
    string = 2,
    boolean = 3,
    unordered_iterator = 4,
    ordered_iterator = 5,
    unordered_snapshot = 6,
    ordered_snapshot = 7,
    any_unordered_node = 8,
    first_ordered_node = 9,

    fn isIterator(self: Type) bool {
        return self == .unordered_iterator or self == .ordered_iterator;
    }

    fn isSnapshot(self: Type) bool {
        return self == .unordered_snapshot or self == .ordered_snapshot;
    }

    fn isOneNode(self: Type) bool {
        return self == .any_unordered_node or self == .first_ordered_node;
    }
};

pub const InternalState = struct {
    /// In the result's own State (runtime.OwnState): a page makes a result for each expression that it asks.
    pub const embedded_in_state = true;

    type: Type = .any,
    boolean: bool = false,
    /// How many nodes iterateNext() has given.
    position: u32 = 0,
    number: f64 = 0,
    /// Owned.
    string: []const u8 = "",
    /// The node of a result that is one node.
    node: NodeMemberHold = .{},
    /// An iterator's nodes, or a snapshot's.
    nodes: dom.node_holds.Holder,
    /// An iterator's document, and its version when the nodes were found.
    document: NodeMemberHold = .{},
    version: ?u64 = null,

    /// runtime.VTable.trace_held_nodes: the result's nodes and its document. Makes no wrapper.
    pub fn traceHeldNodes(instance: *Node, tracer: *engine.Tracer) void {
        const self = Own.get(instance) orelse return;
        self.node.trace(tracer);
        self.nodes.trace(tracer);
        self.document.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: no block is its own, and it lets go of no node that something else does not hold.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "type", "boolean", "position", "number", "string", "node", "nodes", "document", "version" });
        }
        const self: *const InternalState = &state._embedded;
        return self.string.len == 0 and self.nodes.holds.len == 0 and self.document.hold.node == null and NodeMemberHold.endPlainly(&.{&self.node});
    }

    pub fn letGo(state: anytype) void {
        const self: *InternalState = &state._embedded;
        self.node.letGo();
    }

    /// Whether the tree has changed since an iterator's nodes were found.
    fn isInvalid(self: *const InternalState) bool {
        if (!self.type.isIterator()) return false;
        const document = self.document.get() orelse return self.version != null;
        return self.version != dom.live_collections.treeVersion(document);
    }

    /// The next node of an iterator that is valid, or null after its last.
    fn next(self: *InternalState) ?*NodeBase {
        const node = self.nodes.baseAt(self.position) orelse return null;
        self.position += 1;
        return node;
    }
};

pub fn initOwn(instance: *Node, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const Args = @TypeOf(args);
    const internal = Own.createFor(StateType, instance);
    errdefer Own.remove(instance);
    internal.* = .{ .nodes = .init(allocator) };
    if (comptime @hasField(Args, "result_type")) internal.type = std.enums.fromInt(Type, args.result_type) orelse invariant.fail(@src(), "a result's type is one of ten");
    if (comptime @hasField(Args, "number_value")) internal.number = args.number_value;
    if (comptime @hasField(Args, "boolean_value")) internal.boolean = args.boolean_value;
    if (comptime @hasField(Args, "string_value")) internal.string = try allocator.dupe(u8, args.string_value);
    errdefer allocator.free(internal.string);
    if (comptime @hasField(Args, "nodes")) {
        const nodes: []const *Node = args.nodes;
        if (!internal.type.isOneNode()) try internal.nodes.hold(*Node, nodes) else if (nodes.len != 0) internal.node.take(instance, nodes[0], node_slot);
    }
    if (comptime @hasField(Args, "document")) if (internal.type.isIterator()) if (args.document) |document| {
        internal.document.take(instance, document, document_slot);
        internal.version = dom.live_collections.treeVersion(document);
    };
}

pub fn deinitOwn(instance: *Node) void {
    const internal = Own.get(instance) orelse return;
    internal.node.release(instance, node_slot);
    internal.nodes.release();
    internal.document.release(instance, document_slot);
    internal.nodes.allocator.free(internal.string);
    Own.remove(instance);
}

fn read(instance: *Node) error{InvalidStateError}!*InternalState {
    return Own.get(instance) orelse error.InvalidStateError;
}

/// The result, if it `is` of the type that a member is for. "TYPE_ERR: raised if resultType is not ...".
fn of(instance: *Node, comptime is: fn (Type) bool) ImplError!*InternalState {
    const internal = try read(instance);
    return if (is(internal.type)) internal else error.TypeError;
}

fn only(comptime wanted: Type) fn (Type) bool {
    return struct {
        fn is(self: Type) bool {
            return self == wanted;
        }
    }.is;
}

pub fn get_resultType(instance: *Node) anyerror!u16 {
    return @backingInt((try read(instance)).type);
}

pub fn get_numberValue(instance: *Node) anyerror!f64 {
    return (try of(instance, only(.number))).number;
}

/// Borrowed from the result, which the call keeps.
pub fn get_stringValue(instance: *Node) anyerror!runtime.DOMString {
    return .initInterned((try of(instance, only(.string))).string);
}

pub fn get_booleanValue(instance: *Node) anyerror!bool {
    return (try of(instance, only(.boolean))).boolean;
}

pub fn get_singleNodeValue(instance: *Node) anyerror!?*Node {
    return (try of(instance, Type.isOneNode)).node.get();
}

pub fn get_invalidIteratorState(instance: *Node) anyerror!bool {
    return (try read(instance)).isInvalid();
}

pub fn get_snapshotLength(instance: *Node) anyerror!u32 {
    return @intCast((try of(instance, Type.isSnapshot)).nodes.holds.len);
}

pub fn call_snapshotItem(instance: *Node, index: u32) anyerror!?*Node {
    return (try of(instance, Type.isSnapshot)).nodes.get(index);
}

/// "INVALID_STATE_ERR: The document has been mutated since the result was returned."
pub fn call_iterateNext(instance: *Node) anyerror!?*Node {
    const internal = try of(instance, Type.isIterator);
    if (internal.isInvalid()) return error.InvalidStateError;
    return (internal.next() orelse return null).instance();
}

// The same as direct members (codegen direct_members.zig): of the result's State alone. What throws is asked of the ones above.

fn direct(state: *const State, comptime is: fn (Type) bool) error{AskGeneric}!*const InternalState {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    return if (is(internal.type)) internal else error.AskGeneric;
}

fn anyType(_: Type) bool {
    return true;
}

pub fn direct_resultType(state: *const State) error{AskGeneric}!u16 {
    return @backingInt((try direct(state, anyType)).type);
}

pub fn direct_numberValue(state: *const State) error{AskGeneric}!f64 {
    return (try direct(state, only(.number))).number;
}

pub fn direct_stringValue(state: *const State) error{AskGeneric}![]const u8 {
    return (try direct(state, only(.string))).string;
}

pub fn direct_booleanValue(state: *const State) error{AskGeneric}!bool {
    return (try direct(state, only(.boolean))).boolean;
}

pub fn direct_singleNodeValue(state: *const State) error{AskGeneric}!?*const Node {
    return (try direct(state, Type.isOneNode)).node.get();
}

pub fn direct_invalidIteratorState(state: *const State) error{AskGeneric}!bool {
    return (try direct(state, anyType)).isInvalid();
}

pub fn direct_snapshotLength(state: *const State) error{AskGeneric}!u32 {
    return @intCast((try direct(state, Type.isSnapshot)).nodes.holds.len);
}

pub fn direct_snapshotItem(state: *const State, index: u32) error{AskGeneric}!?*const Node {
    return (try direct(state, Type.isSnapshot)).nodes.get(index);
}

pub fn direct_iterateNext(state: *State) error{AskGeneric}!?*const NodeBase {
    const internal = @constCast(try direct(state, Type.isIterator));
    if (internal.isInvalid()) return error.AskGeneric;
    return internal.next();
}
