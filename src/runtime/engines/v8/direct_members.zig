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
//!     fn (node: *const NodeBase, index: u32) T                  an operation with one `unsigned long` argument
//!
//! or, for an interface whose objects are not nodes - a list, a signal, an event - of its generated State:
//!
//!     fn (state: *const State) T              and with an argument, as above
//!
//! - which is given no isolate and no realm: it makes no handle, runs no script, starts no collection, frees nothing
//! and throws nothing. That is what makes it safe outside the DOM-algorithm bracket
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
//! that does not implement the interface, an isolated world's, an argument that needs a conversion, an object that is no
//! node and has no wrapper yet, `error.AskGeneric` - has it answer false with nothing done, and the caller runs today's
//! callback from its first step. So every TypeError, realm and wrap is made by the same code as before.
//!
//! A node with no wrapper yet is given one (lane sel667 round 6, GitHub #689): `document.querySelector('.menu')` is most
//! often asked once, of an element script has not seen, and a query run again to answer the same is the dearest read there
//! is. Its wrapper is a copy of its realm's prepared object, made with no bracket around it (`wrapPlainly`, GitHub #650),
//! or the generic callback's own conversion's, which takes any object (binding_plumbing.returnNewWrapper). Like a string's,
//! that step is the last thing the call does.
//!
//! A member that MAKES a node (`document.createElement('div')`) is direct too, by its type:
//!
//!     fn (node: *const NodeBase, text: dom.CallText) AskGeneric!*NodeBase
//!
//! whose answer is no node's to be null: the node it made, whole, held by its creator's reference, or `error.AskGeneric`
//! with nothing made. What can say no is asked before it is called (`tryAnswerMade`), and the wrapper is the last thing
//! the call makes: one that has no memory takes the node with it, and the generic callback throws what it throws. The
//! wrapper's reference is the creator's, taken over.
//!
//! What makes an object for script runs outside the bracket too, but the bracket's end is where an agent frees what
//! collections found dead and tells its engine what its nodes hold: so while anything is owed there (dom_algorithm.
//! owesAtReturn) neither a node nor a wrapper is made here, and the bracketed code that makes it pays.
//!
//! A string argument is what the argument table keeps of it (string_caches.zig), or is read into the table first; a
//! longer one is the generic callback's. A string result is found among the kept Strings by its text, or made: the one
//! thing on this path that allocates in V8's heap, and the last thing the call does. The text is the node's own, and
//! the node outlives the collection that allocation may start: its wrapper is the call's receiver, on the frame, and no
//! collection frees a node (the adapter tears nothing down inside one: isolate_templates.CallRoots, gc_integration).
//!
//! A [SameObject] attribute whose object is made is one more read of that kind (`answerKept`): codegen writes its
//! getter's first step - "the owner keeps this child" - as a function of its own, `kept_<attribute>`, and the child's
//! wrapper is the call's result when it is tied to this owner already.
//!
//! Worlds: the wrapper a call returns is the main world's, so its receiver must be. A node's anchor says so: only the
//! main world's wrapper of a node has a NodeAnchor (platform_anchor.bindInWorld). Any other object's main-world wrapper
//! is the one whose record the object itself names (wrapper_cache.mainRecordOf). Blink answers so where the receiver is
//! the main world's (V8SetReturnValue with the receiver, DOMDataStore::SetReturnValueFast). A boolean, a number or a
//! string is every world's.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const protocol_agents = @import("protocol_agents.zig");
const wrapper_cache = @import("wrapper_cache.zig");
const node_wrappers = @import("node_wrappers.zig");
const string_caches = @import("string_caches.zig");
const binding_plumbing = @import("binding_plumbing.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const dom_algorithm = @import("dom_algorithm.zig");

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
    if (comptime makesNode(@TypeOf(read))) {
        tryAnswerMade(Interface, read, info) catch return false;
    } else tryAnswer(Interface, read, info) catch return false;
    return true;
}

/// Whether a direct member makes the node it answers: its result is a node it may write, and never null.
fn makesNode(comptime Read: type) bool {
    const Result = @typeInfo(Read).@"fn".return_type.?;
    return @typeInfo(Result) == .error_union and @typeInfo(Result).error_union.payload == *NodeBase;
}

/// Answer the call `info` is, of an operation of `Interface` that makes a node from a name, with `make`.
///
/// The optional arguments are the generic callback's, whatever they are: their conversion can run script. So is a node of
/// another realm than the function's, one of a realm that has ended or is detached (its table is closed), and a call
/// with something owed at the agent's safe point. None of that is made any different by `make`, which runs no script and
/// starts no collection; the wrapper's own allocation may, with the node whole and held.
inline fn tryAnswerMade(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    if (layout.argumentCount(info) != 1) return error.AskGeneric;
    const receiver = try nodeReceiver(Interface, isolate, info);
    const realm = receiver.instance().ctx;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const table = plain_node_wrap.openTable(isolate, realm) orelse return error.AskGeneric;
    if (dom_algorithm.owesAtReturn(isolate)) return error.AskGeneric;
    const node = try make(receiver, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric);
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(table, isolate, node, node.instance(), .in_a_callback) != null) {
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, node.instance())) {
        dom.node_creation.destroyUninserted(node.instance());
        return error.AskGeneric;
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

inline fn tryAnswer(comptime Interface: type, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const receiver = if (comptime function.param_types[0].? == *const NodeBase)
        try nodeReceiver(Interface, isolate, info)
    else
        try objectReceiver(Interface, isolate, info, returnsWrapper(function.return_type.?));
    const result = if (comptime function.param_types.len == 1)
        read(receiver)
    else if (comptime function.param_types[1].? == dom.CallText)
        read(receiver, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric)
    else if (comptime function.param_types[1].? == u32)
        // WebIDL 3.2.4.6, an `unsigned long`: an integer modulo 2^32.
        read(receiver, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric))
    else
        read(receiver, try nodeArgument(isolate, info));
    try setResult(isolate, info, if (comptime @typeInfo(@TypeOf(result)) == .error_union) try result else result);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// Answer the call `info` is, of `Interface`'s [SameObject] attribute, with the child its object keeps - `kept`, codegen's
/// `kept_<attribute>` of the node or of the State. False with nothing done when there is none yet, or when the child's
/// main-world wrapper is not tied to this owner: the generic getter makes the one, and draws the other's edges
/// (binding_plumbing.linkSameObject).
pub inline fn answerKept(comptime Interface: type, comptime node_interface: bool, comptime kept: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryAnswerKept(Interface, node_interface, kept, info) catch return false;
    return true;
}

inline fn tryAnswerKept(comptime Interface: type, comptime node_interface: bool, comptime kept: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    const Reads = @typeInfo(@TypeOf(kept)).@"fn".param_types[0].?;
    var owner: *const runtime.Instance = undefined;
    const child = child: {
        if (comptime node_interface) {
            const node = try nodeReceiver(Interface, isolate, info);
            owner = node.instance();
            break :child if (comptime Reads == *const NodeBase) kept(node) else kept(owner.stateAs(Interface.State) orelse return error.AskGeneric);
        }
        const link = layout.receiverPlatformLink(isolate, info);
        const object = try stateOfLink(Interface, link);
        owner = object.instance;
        if (!isMainWorlds(link, owner)) return error.AskGeneric;
        break :child kept(object.state);
    } orelse return error.AskGeneric;
    const record = wrapper_cache.mainRecordOf(child) orelse return error.AskGeneric;
    if (record.bits.boxed or !layout.returnLinkedChild(isolate, info, @ptrCast(&record.wrapper), owner)) return error.AskGeneric;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// What an indexed read of a list came to.
pub const Indexed = enum { answered, no_such_index, ask_generic };

/// Answer the indexed interceptor's read `info` is - WebIDL 3.9.1 [[GetOwnProperty]], for an index - with `read`, the
/// direct member of `Interface`'s indexed getter (`item`): the item's own wrapper, or no such index. `list[i]` is the read
/// `list.item(i)` is but for its null, so the one function answers both.
pub inline fn answerIndexed(comptime Interface: type, comptime read: anytype, index: u32, info: *const ffi.PropertyCallbackInfo) Indexed {
    const isolate = layout.isolateOfProperty(info);
    const link = switch (layout.holderWrapped(isolate, info)) {
        .object => |link| link,
        .none, .node => return .ask_generic,
    };
    const list = stateOfLink(Interface, link) catch return .ask_generic;
    if (!isMainWorlds(link, list.instance)) return .ask_generic;
    const item = (read(list.state, index) catch return .ask_generic) orelse return .no_such_index;
    // A node, by its own slot; no other list's getter is a direct member's.
    comptime std.debug.assert(@TypeOf(item) == *const runtime.Instance);
    if (item.vtable.counted == null) return .ask_generic;
    const slot = node_wrappers.slotOfInstance(@constCast(item)) orelse return .ask_generic;
    if (!layout.returnPropertyWrapper(info, @ptrCast(slot))) {
        if (!wrapPlainly(isolate, @constCast(item))) return .ask_generic;
        invariant.assert(layout.returnPropertyWrapper(info, @ptrCast(slot)), @src());
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// The node `this` is, when it is a node's own wrapper and the node implements `Interface`.
inline fn nodeReceiver(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!*const NodeBase {
    const node = try nodeOfSlot(layout.receiverNodeSlot(isolate, info) orelse return error.AskGeneric);
    const implements = if (comptime NodeBase.typesImplementing(Interface.Meta.name)) |types|
        types == NodeBase.every_type or types & (@as(u16, 1) << @intCast(node.node_type)) != 0
    else
        node.instance().implements(Interface.State);
    if (comptime checks) invariant.assert(implements == node.instance().implements(Interface.State), @src());
    return if (implements) node else error.AskGeneric;
}

/// `Interface`'s State of the object `this` is, when it is a non-node platform object's own wrapper and the object
/// implements `Interface`; with `main_world`, only when the wrapper is the main world's.
inline fn objectReceiver(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime main_world: bool) AskGeneric!*const Interface.State {
    const link = layout.receiverPlatformLink(isolate, info);
    const object = try stateOfLink(Interface, link);
    if (comptime main_world) if (!isMainWorlds(link, object.instance)) return error.AskGeneric;
    return object.state;
}

/// The object `link` reaches, and its `Interface` State.
///
/// Most objects of an interface are its own and no heir's, and say so by the one word that is read first: their vtable is
/// `Interface.vtable` - which nothing freed and nothing of another type has, so the net and the brand check are this one
/// comparison - and their State starts with `Interface.State`. An heir's object (a RadioNodeList, for NodeList) is found
/// in its ancestry (runtime.Instance.stateAs).
inline fn stateOfLink(comptime Interface: type, link: layout.PlatformLink) AskGeneric!struct { instance: *const runtime.Instance, state: *const Interface.State } {
    const linked: *const runtime.Instance = @ptrCast(link.instance() orelse return error.AskGeneric);
    if (linked.vtable == &Interface.vtable) {
        const state: *const Interface.State = @ptrCast(@alignCast(linked.state));
        if (comptime checks) invariant.assert(state == linked.stateAs(Interface.State), @src());
        return .{ .instance = linked, .state = state };
    }
    const instance = try instanceOfLink(link);
    return .{ .instance = instance, .state = instance.stateAs(Interface.State) orelse return error.AskGeneric };
}

/// Whether `link` is what the object's main-world wrapper names.
inline fn isMainWorlds(link: layout.PlatformLink, instance: *const runtime.Instance) bool {
    return link.isRecord(wrapper_cache.mainRecordOf(instance) orelse return false);
}

/// The instance `link` reaches: null for no wrapper and for a severed one.
///
/// The one word a use after free would show in is read and tested first, as a node's is (`nodeOfSlot`): the instance's
/// vtable, which the slab zeroes when it frees the slot, and which no poison is.
inline fn instanceOfLink(link: layout.PlatformLink) AskGeneric!*const runtime.Instance {
    const instance: *const runtime.Instance = @ptrCast(link.instance() orelse return error.AskGeneric);
    if (@intFromPtr(instance.vtable) -% 1 >= (1 << 48) - 1) return error.AskGeneric;
    return instance;
}

/// The node whose wrapper slot `slot` is; not one that is not registered.
///
/// [ruling lean1-5], [ruling bind621-2]: in every build, the one word a use after free would show in - the node's owner
/// - is read and tested before anything else of the node is (NodeBase.ownerIsAddress). An anchor is severed before its
/// node is freed, so it never fails; it is the net for the day that stops being the rule. Six instructions.
inline fn nodeOfSlot(slot: *layout.NodeSlot) AskGeneric!*const NodeBase {
    const node: *const NodeBase = dom.refcount.nodeOfWrapperSlot(@ptrCast(slot));
    return if (node.ownerIsAddress()) node else error.AskGeneric;
}

inline fn nodeArgument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!?*const NodeBase {
    return switch (layout.nodeArgument(isolate, info, 0)) {
        .none => null,
        .slot => |slot| try nodeOfSlot(slot),
        .other => error.AskGeneric,
    };
}

/// Whether a direct member's result is a platform object, whose wrapper is one world's.
fn returnsWrapper(comptime Result: type) bool {
    return switch (@typeInfo(Result)) {
        .error_union => |failable| returnsWrapper(failable.payload),
        .optional => |nullable| returnsWrapper(nullable.child),
        .pointer => |pointer| pointer.size == .one,
        else => false,
    };
}

/// Give `instance`, a node with no wrapper yet that a main-world read met, the one that is a copy of its realm's prepared
/// object. False, with nothing done, when its wrap is more than a copy or something is owed at a binding's return: the
/// generic conversion's then. Out of line: the read of a node that has its wrapper is the one to be small.
noinline fn wrapPlainly(isolate: *ffi.Isolate, instance: *runtime.Instance) bool {
    return !dom_algorithm.owesAtReturn(isolate) and plain_node_wrap.wrap(isolate, instance, .in_a_callback) != null;
}

/// `instance`, a node with no wrapper yet whose slot `slot` is, as the call's return value.
inline fn returnNewNode(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, instance: *runtime.Instance, slot: *const anyopaque) AskGeneric!void {
    if (wrapPlainly(isolate, instance)) return invariant.assert(layout.returnNodeWrapper(info, slot), @src());
    if (!binding_plumbing.returnNewWrapper(info, instance)) return error.AskGeneric;
}

/// The result as the call's return value. Nothing is set for an object with no wrapper yet that is no node.
inline fn setResult(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, value: anytype) AskGeneric!void {
    switch (@TypeOf(value)) {
        // V8 starts the return slot at undefined (builtins, Generate_CallApiCallbackImpl).
        void => {},
        bool => layout.returnBool(isolate, info, value),
        u8, u16, i16, i32, u32 => layout.returnInteger(info, value),
        ?*const NodeBase, ?*NodeBase => {
            const node = value orelse return layout.returnNull(isolate, info);
            if (layout.returnNodeWrapper(info, &node.wrapper)) return;
            try returnNewNode(isolate, info, node.registeredInstance() orelse return error.AskGeneric, &node.wrapper);
        },
        // An object of any kind: a node by its own slot, another by its main-world record - but a realm's global, whose
        // record is a box, or one no main-world cache holds, by the generic conversion.
        ?*const runtime.Instance, ?*runtime.Instance => {
            const instance = value orelse return layout.returnNull(isolate, info);
            if (instance.vtable.counted != null) {
                const slot = node_wrappers.slotOfInstance(@constCast(instance)) orelse return error.AskGeneric;
                if (layout.returnNodeWrapper(info, @ptrCast(slot))) return;
                return returnNewNode(isolate, info, @constCast(instance), @ptrCast(slot));
            }
            const record = wrapper_cache.mainRecordOf(instance) orelse return error.AskGeneric;
            if (record.bits.boxed or !layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
        },
        []const u8 => binding_plumbing.returnText(isolate, info, value),
        ?[]const u8 => if (value) |text| binding_plumbing.returnText(isolate, info, text) else layout.returnNull(isolate, info),
        else => |T| @compileError("a direct member cannot return " ++ @typeName(T)),
    }
}
