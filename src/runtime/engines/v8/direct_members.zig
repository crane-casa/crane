//! Direct members: a DOM member that only reads its node, answered from the node (lane bind621, GitHub #621).
//!
//! `node.nodeType`, `node.firstChild`, `node.hasChildNodes()`, `node.contains(other)`: each is a few loads from the
//! node and changes nothing. A binding callback around one still paid for what a callback MAY do - the exception text,
//! the call roots' frame, the deferred-teardown depth, the instance and its state, an error union, a result converted
//! by its type. A direct member may do none of it, by its type: codegen's list names it (src/webidl/codegen/
//! direct_members.zig), its impl declares it as `direct_<member>`, a function of nodes and nothing else -
//!
//!     fn (node: *const NodeBase) T            an attribute, an operation with no argument
//!     fn (node: *const NodeBase, other: ?*const NodeBase) T     an operation with one `Node?` argument
//!     fn (node: *const NodeBase, text: dom.CallText) T          an operation with one `DOMString` argument
//!
//! - with no Instance, no allocator, no isolate and no realm in reach, so it can make no handle, run no script, start
//! no collection, free nothing and throw nothing. That is what makes it safe outside the DOM-algorithm bracket
//! (dom_algorithm.zig): the bracket keeps what an algorithm holds from being freed under it, and nothing can be freed
//! under a read that returns before anything else runs. The impl's own `get_`/`call_` function reads through the same
//! function, so there is one implementation of each.
//!
//! The browsers do the same for the same members. Gecko marks them in its IDL: [Pure] with [Affects=Nothing] or
//! [DependsOn=DOM] tells the JIT a getter has no side effects, and `infallible` in Bindings.conf that it throws nothing
//! (dom/bindings/Codegen.py, CGDOMJITInfo; js/src/jit/CodeGenerator.cpp visitGetDOMProperty calls it with the unwrapped
//! object). WebKit's DOMJIT attribute gives JSC a native reader for a list of Node members - firstChild, lastChild,
//! nextSibling, previousSibling, parentNode, nodeType, ownerDocument (Source/WebCore/domjit/JSNodeDOMJIT.cpp). Blink's
//! generated getter has no bracket to leave out: `ToImpl(receiver)->nodeType()` and a Smi stored. Gecko's shape is the
//! one taken here: a list, and a type that makes the promise.
//!
//! A receiver, an argument or a result the direct path does not know - a receiver that is no node's own wrapper, one
//! that does not implement the interface, an isolated world's, an argument that needs a conversion, a node with no
//! wrapper yet, `error.AskGeneric` - has it answer false with nothing done, and the caller runs today's callback from
//! its first step. So every TypeError, realm and wrap is made by the same code as before.
//!
//! A string argument is what the argument table keeps of it (string_caches.zig), or is read into the table first; a
//! longer one is the generic callback's. A string result is found among the kept Strings by its text, or made: the one
//! thing on this path that allocates in V8's heap, and the last thing the call does. The text is the node's own, and
//! the node outlives the collection that allocation may start: its wrapper is the call's receiver, on the frame, and no
//! collection frees a node (the adapter tears nothing down inside one: isolate_templates.CallRoots, gc_integration).
//!
//! No isolated-world check: the receiver's anchor is a NodeAnchor, which only the main world's wrapper of a node has
//! (platform_anchor.bindInWorld), and the wrapper returned is its node's own, the main world's too. Blink answers so
//! where the receiver is the main world's (V8SetReturnValue with the receiver, DOMDataStore::SetReturnValueFast).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const protocol_agents = @import("protocol_agents.zig");
const string_caches = @import("string_caches.zig");
const binding_plumbing = @import("binding_plumbing.zig");

const NodeBase = dom.NodeBase;
const checks = builtin.mode == .debug;

/// What a direct member answers when the state it met is the generic callback's to handle.
pub const AskGeneric = error{AskGeneric};

/// The name of the function an interface declares for its direct member `member`.
pub fn declarationName(comptime member: []const u8) []const u8 {
    return "direct_" ++ member;
}

/// Answer the call `info` is with `read`, `Interface`'s direct member. False with nothing done when it cannot.
pub inline fn answer(comptime Interface: type, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const node = receiver(Interface, isolate, info) orelse return false;
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const result = if (comptime function.param_types.len == 1)
        read(node)
    else if (comptime function.param_types[1].? == dom.CallText)
        read(node, string_caches.textArgument(isolate, info, 0) orelse return false)
    else
        read(node, argument(isolate, info) catch return false);
    const value = if (comptime @typeInfo(@TypeOf(result)) == .error_union) result catch return false else result;
    if (!setResult(isolate, info, value)) return false;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// The node `this` is, when it is a node's own wrapper and the node implements `Interface`.
inline fn receiver(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) ?*const NodeBase {
    const node = nodeOfSlot(layout.receiverNodeSlot(isolate, info) orelse return null) orelse return null;
    const implements = if (comptime NodeBase.typesImplementing(Interface.Meta.name)) |types|
        types == NodeBase.every_type or types & (@as(u16, 1) << @intCast(node.node_type)) != 0
    else
        node.instance().implements(Interface.State);
    if (comptime checks) invariant.assert(implements == node.instance().implements(Interface.State), @src());
    return if (implements) node else null;
}

/// The node whose wrapper slot `slot` is, or null for a node that is not registered.
///
/// [ruling lean1-5], [ruling bind621-2]: in every build, the one word a use after free would show in - the node's owner
/// - is read and tested before anything else of the node is (NodeBase.ownerIsAddress). An anchor is severed before its
/// node is freed, so it never fails; it is the net for the day that stops being the rule. Four instructions.
inline fn nodeOfSlot(slot: *anyopaque) ?*const NodeBase {
    const node: *const NodeBase = @ptrCast(@alignCast(dom.refcount.wrapperTargetOfSlot(@ptrCast(@alignCast(slot)))));
    if (!node.ownerIsAddress()) return null;
    return node;
}

inline fn argument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!?*const NodeBase {
    return switch (layout.nodeArgument(isolate, info, 0)) {
        .none => null,
        .slot => |slot| nodeOfSlot(slot) orelse error.AskGeneric,
        .other => error.AskGeneric,
    };
}

/// The result as the call's return value; false with nothing set for a node with no wrapper yet.
inline fn setResult(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, value: anytype) bool {
    switch (@TypeOf(value)) {
        bool => layout.returnBool(isolate, info, value),
        u8, u16, i16, i32, u32 => layout.returnInteger(info, value),
        ?*const NodeBase, ?*NodeBase => {
            const node = value orelse {
                layout.returnNull(isolate, info);
                return true;
            };
            return layout.returnNodeWrapper(info, dom.refcount.wrapperSlotOf(@constCast(node)));
        },
        []const u8 => binding_plumbing.setReturnWtf8(info, value),
        ?[]const u8 => if (value) |text| binding_plumbing.setReturnWtf8(info, text) else layout.returnNull(isolate, info),
        else => |T| @compileError("a direct member cannot return " ++ @typeName(T)),
    }
    return true;
}
