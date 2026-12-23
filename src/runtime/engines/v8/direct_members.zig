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
//!     fn (node: *const NodeBase, text: *dom.CallText) T         an operation with one `DOMString` argument
//!     fn (node: *const NodeBase, index: u32) T                  an operation with one `unsigned long` argument
//!     fn (node: *const NodeBase, options: dom.Omitted) T        an operation with one optional argument, called without it
//!     fn (node: *const NodeBase, text: *dom.CallText, options: dom.Omitted) T   one with an optional argument after its text
//!     fn (node: *const NodeBase, list: *dom.TextList) T         an operation with no argument and a list of texts for its result,
//!                                                               which the member writes; T is nothing
//!     fn (node: *NodeBase, type: *dom.CallText, callback: runtime.BorrowedCallbackInterface, capture: bool) T
//!                                                               addEventListener, removeEventListener (`answerListener`)
//!
//! or, for an interface whose objects are not nodes - a list, a signal, an event - of its generated State:
//!
//!     fn (state: *const State) T              and with an argument, as above
//!
//! or, for a mixin of several such interfaces, whose States differ, the same with `object: *const runtime.Instance` first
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
//! A receiver that is not the interface's never gets here: V8 refuses it before it calls, by the member's v8::Signature
//! (`Receiver.signed`; interface.zig `signs_receivers`), as it does for every member of Blink's - the binding's own check
//! of the receiver's type, eight instructions of each read, is V8's to make once, for a map, where it compiles the call.
//!
//! A receiver, an argument or a result the direct path does not know - an isolated world's wrapper, a severed one, an
//! argument that needs a conversion, an object that is no node and has no wrapper yet, `error.AskGeneric` - has it answer
//! false with nothing done, and the caller runs today's callback from its first step. So every other TypeError, realm and
//! wrap is made by the same code as before.
//!
//! A node with no wrapper yet is given one by the generic callback's own conversion (binding_plumbing.returnNewWrapper;
//! lane sel667 round 6, GitHub #689): `document.querySelector('.menu')` is most often asked once, of an element script has
//! not seen, and a query run again to answer the same is the dearest read there is. Like a string's, that step is the last
//! thing the call does - and the callback leaves with a jump to it (`Left`, `returnNewNode`), as it does for the generic
//! callback: a call it came back from would cost every read, of a node that has its wrapper too, the frame to come back to,
//! thirteen instructions of `node.nextSibling` (lane node650).
//!
//! A string argument is what the argument table keeps of it (string_caches.zig), or is read into the table first; a
//! longer one is the generic callback's. A string result is found among the kept Strings by its text, or made: the one
//! thing on this path that allocates in V8's heap, and the last thing the call does. The text is the node's own, and
//! the node outlives the collection that allocation may start: its wrapper is the call's receiver, on the frame, and no
//! collection frees a node (the adapter tears nothing down inside one: isolate_templates.CallRoots, gc_integration).
//!
//! A direct member may WRITE its node (lane ins653, GitHub #653): `element.id = 'a'`, `el.setAttribute('data-x', 'y')`, the change
//! of one attribute where nothing is told of it. It is given the node to write and is held to the same promise - no
//! handle, no script, no collection, nothing freed that script has, nothing thrown - with one rule more: it asks everything
//! that can say no before its first write, so `error.AskGeneric` still means that nothing was done. An attribute's setter is
//! `direct_set_<attribute>`; codegen's list says which. And one duty of the bracket stays, that of its exit: what the agent's
//! teardown queue owes - the finalizers of collected wrappers, the bytes the engine is to be told of - is paid where a binding
//! returns to script (runtime.gc.DeferredTeardown `returnToScript`), the last thing a write does. A loop of writes is a loop
//! of such exits, as it is of the generic callback's. Blink answers every reflecting setter with a function of its own that
//! takes the receiver, the String and the attribute's name (platform/bindings,
//! PerformAttributeSetCEReactionsReflectTypeString), and its bindings have no bracket to leave out.
//!
//! So may one change the TREE: `parent.appendChild(node)`, `node.remove()` of a node with no child, where nothing is told of it
//! (dom.mutation insertDirectly). Its arguments are nodes to write too, `*NodeBase`, and the `*NodeBase` it answers with is
//! its first argument: the call's result is the value that was passed, so nothing after the write can say no.
//!
//! A [SameObject] attribute whose object is made is one more read of that kind (`answerKept`): codegen writes its
//! getter's first step - "the owner keeps this child" - as a function of its own, `kept_<attribute>`, and the child's
//! wrapper is the call's result when it is tied to this owner already.
//!
//! What one step hands the next is one word: a node, a State, a text's address (dom.CallText), an index. A struct, an
//! optional of a number or an error union with a value goes through memory where it is made on more than one path, and is
//! read back wider than it was written, which costs the call a dozen cycles each time (lane sel667, GitHub #689;
//! tests/dom/sel667_one_word_test.zig). So a member that can ask for the generic callback says it with a `return` of its
//! own - `if (answer == .ask) return error.AskGeneric;` - and not as one arm of the value it returns.
//!
//! Worlds: the wrapper a call returns is the main world's, so its receiver must be. A node's anchor says so: only the
//! main world's wrapper of a node has a NodeAnchor (platform_anchor.bindInWorld). Any other object's main-world wrapper
//! is the one whose record the object itself names (wrapper_cache.mainRecordOf). Blink answers so where the receiver is
//! the main world's (V8SetReturnValue with the receiver, DOMDataStore::SetReturnValueFast). An isolated world's call, whose
//! receiver is a wrapper of its own, leaves with a jump to world_members.zig (`error.Elsewhere`).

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
const world_members = @import("world_members.zig");
const isolate_templates = @import("isolate_templates.zig");
const webidl_conversions = @import("webidl_conversions.zig");
const context_manager = @import("context_manager.zig");

const NodeBase = dom.NodeBase;
const checks = builtin.mode == .debug;

/// How a page's own call reaches the member's function: in line. A function that has more callers than one - the same call from an
/// isolated world (world_members.zig), V8's fast one, the indexed getter that is `item` too - is a call of its own to the compiler,
/// and its answer comes back through memory: 25 instructions of an `el.getAttribute(name)`, 50 of a `list.item(i)`.
pub const page_call: std.builtin.CallModifier = .always_inline;

/// What a direct member answers when the state it met is the generic callback's to handle.
pub const AskGeneric = error{AskGeneric};

/// Why a call has no answer here: that, or its receiver is no wrapper of the main world's (world_members.zig).
const Unanswered = AskGeneric || error{Elsewhere};

/// The name of the function an interface declares for its direct member `member`.
pub fn declarationName(comptime member: []const u8) []const u8 {
    return "direct_" ++ member;
}

/// Whether `Interface` declares a direct member `member`. A reflecting attribute's declaration is empty where the impl has a
/// getter of its own (codegen writer.zig, dom.reflection.Direct).
pub fn declares(comptime Interface: type, comptime member: []const u8) bool {
    const name = declarationName(member);
    return @hasDecl(Interface, name) and @TypeOf(@field(Interface, name)) != void;
}

/// Whether `Interface` says where its objects keep the child of their [SameObject] attribute `attribute`: `kept_<attribute>`, empty for
/// a child an impl keeps and does not say where (codegen writer.zig, impl_kept_same_object).
pub fn keeps(comptime Interface: type, comptime attribute: []const u8) bool {
    const name = "kept_" ++ attribute;
    return @hasDecl(Interface, name) and @TypeOf(@field(Interface, name)) != void;
}

/// `read`, an operation's direct member, where the operation's argument is a USVString or a ByteString: `Argument`, its Zig type, is
/// `[]const u8` for both. Each has a step more than a DOMString (WebIDL 3.2.12 replaces a lone surrogate, 3.2.11 refuses a character above
/// U+00FF), which an ASCII text has nothing for: another is the generic callback's.
pub fn ofArgument(comptime read: anytype, comptime Argument: type) if (Argument == []const u8) @TypeOf(Ascii(read).ask) else @TypeOf(read) {
    return if (Argument == []const u8) Ascii(read).ask else read;
}

fn Ascii(comptime read: anytype) type {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    const Object = parameters[0].?;
    return struct {
        const ask = if (parameters.len == 2) ask1 else ask2;

        inline fn ask1(object: Object, text: *dom.CallText) Answered(read) {
            return if (text.isAscii()) read(object, text) else error.AskGeneric;
        }

        inline fn ask2(object: Object, text: *dom.CallText, omitted: dom.Omitted) Answered(read) {
            return if (text.isAscii()) read(object, text, omitted) else error.AskGeneric;
        }
    };
}

/// `read`, the direct member of an attribute or an operation whose result is a ByteString if `bytes`: a String of its bytes (WebIDL 3.2.11),
/// which a text is where they are ASCII.
pub fn ofResult(comptime read: anytype, comptime bytes: bool) if (bytes) @TypeOf(Bytes(read).ask) else @TypeOf(read) {
    return if (bytes) Bytes(read).ask else read;
}

fn Bytes(comptime read: anytype) type {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    const Object = parameters[0].?;
    return struct {
        const ask = if (parameters.len == 1) ask1 else ask2;

        inline fn ask1(object: Object) Answered(read) {
            return checked(@as(Answered(read), read(object)));
        }

        inline fn ask2(object: Object, argument: parameters[1].?) Answered(read) {
            return checked(@as(Answered(read), read(object, argument)));
        }

        inline fn checked(answered: Answered(read)) Answered(read) {
            const text: ?[]const u8 = try answered;
            return if (text != null and !binding_plumbing.allAscii(text.?)) error.AskGeneric else answered;
        }
    };
}

/// Who tells a direct member that its receiver is an object of its interface.
pub const Receiver = enum {
    /// V8, before it calls: the member's template has the interface's as its v8::Signature (interface.zig `signs_receivers`).
    /// What is left to ask is what no template says: that the object is there still.
    signed,
    /// The member itself: `this` can be any object.
    any,
    /// The page's own Location, asked by the page itself. `this` is the Proxy script has for it, and V8's access check does not see
    /// through one: what HTML asks before a Location's member runs, of the function's realm and of the entry settings object, is
    /// answered when both are the realm the Location was made in (v8_wrapper.cpp v8_FunctionCallbackInfo_OwnLocationLink). Every other
    /// call, a frame's Location read from its container's page too, is the generic callback's, which asks and throws.
    own_location,
    /// The global object of the realm the call runs in, which `this` is: `innerWidth`, and `window.innerWidth` of the page's own
    /// (context_manager.currentGlobal, step 1 of the Window-receiver rule). Another realm's global, and a `this` that is none, are
    /// the generic callback's.
    own_global,
};

/// What is left of a call its direct member answered, in one word: nothing, or - any other value - the wrapper of the node at
/// that address, which has none yet.
pub const Left = enum(usize) {
    nothing = 0,
    _,

    inline fn wrapperOf(node: *runtime.Instance) Left {
        return @fromBackingInt(@intCast(@intFromPtr(node)));
    }
};

/// The rest of a member's callback: its generic steps, from the first.
pub const Rest = fn (info: *const ffi.FunctionCallbackInfo) callconv(.c) void;

/// Answer the call `info` is with `read`, `Interface`'s direct member, and end it: with nothing more, or with a jump to what is
/// left (the module's comment). `rest` has had nothing done of it.
pub inline fn answer(comptime Interface: type, comptime checked: Receiver, comptime read: anytype, info: *const ffi.FunctionCallbackInfo, comptime rest: Rest) void {
    const left = tryAnswer(Interface, checked, read, info) catch |why| switch (why) {
        error.AskGeneric => return rest(info),
        // An isolated world's write is the generic callback's, and so is its call of the page's own Location and global.
        error.Elsewhere => return if (comptime writesNode(read) or checked == .own_location or checked == .own_global) rest(info) else world_members.Member(Interface, checked, read, rest).call(info),
    };
    if (left == .nothing) return;
    return returnNewNode(info, @ptrFromInt(@backingInt(left)), &rest);
}

/// The end of a call that answered with `node`, which has no wrapper yet: the wrapper, or - with no memory for it - the generic
/// callback, which throws what it throws.
noinline fn returnNewNode(info: *const ffi.FunctionCallbackInfo, node: *runtime.Instance, rest: *const Rest) callconv(.c) void {
    if (!binding_plumbing.returnNewWrapper(info, node)) return rest(info);
    if (comptime checks) protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
}

inline fn tryAnswer(comptime Interface: type, comptime checked: Receiver, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!Left {
    const isolate = layout.isolateOf(info);
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const Of = function.param_types[0].?;
    // A node's wrapper names no object's record: given the State, the member would ask for the generic callback at every call.
    if (comptime (Interface.vtable.counted != null) != (Of == *const NodeBase or Of == *NodeBase)) @compileError("a direct member of " ++ Interface.Meta.name ++ ", or of a mixin of it, takes " ++ (if (Interface.vtable.counted != null) "the node" else "the State or the object") ++ ", not " ++ @typeName(Of));
    const writes = comptime writesNode(read);
    // A test gives every write to the generic callback, to compare with what that does.
    if (comptime writes) if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const teardown = if (comptime writes) teardownQueue(isolate) orelse return error.AskGeneric else {};
    const receiver = if (comptime writes)
        @constCast(try nodeReceiver(Interface, checked, isolate, info))
    else if (comptime Of == *const NodeBase)
        try nodeReceiver(Interface, checked, isolate, info)
    else
        partOf(Of, try objectReceiver(Interface, checked, isolate, info, returnsWrapper(function.return_type.?)));
    if (comptime writesTexts(read)) {
        try answerTexts(read, receiver, info);
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .nothing;
    }
    const queued = if (comptime checks and writes) teardown.queued_total else {};
    // A write is a function of some size, and its call one of many instructions.
    const how: std.builtin.CallModifier = comptime if (writes) .auto else page_call;
    const result: Answered(read) = if (comptime function.param_types.len == 2 and function.param_types[1].? == ?*const NodeBase)
        @call(how, read, .{ receiver, try nodeArgument(isolate, info, 0) })
    else if (comptime function.param_types.len == 2 and function.param_types[1].? == *NodeBase)
        @call(how, read, .{ receiver, try nodeToWrite(isolate, info) })
    else if (comptime function.param_types.len == 3 and function.param_types[1].? == *NodeBase)
        @call(how, read, .{ receiver, try nodeToWrite(isolate, info), @constCast(try nodeArgument(isolate, info, 1)) })
    else
        ask(how, read, receiver, isolate, info);
    const left = try setResult(isolate, info, try result);
    if (comptime checks) if (left == .nothing) protocol_agents.countReadPath(isolate, "direct_member_calls");
    if (comptime writes) {
        // It queued no tree to tear down: nothing it was given is freed below.
        if (comptime checks) invariant.assert(left == .nothing and teardown.queued_total == queued, @src());
        protocol_agents.countReadPath(isolate, "direct_writes");
        // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
        teardown.returnToScript();
    }
    return left;
}

/// Whether `member`, a direct member, writes its node.
fn writesNode(comptime member: anytype) bool {
    return @typeInfo(@TypeOf(member)).@"fn".param_types[0].? == *NodeBase;
}

/// The agent's teardown queue; null for an isolate that is no agent's.
pub inline fn teardownQueue(isolate: *ffi.Isolate) ?*runtime.gc.DeferredTeardown {
    return (isolate_templates.getTemplateStorage(isolate) orelse return null).deferred_teardown;
}

/// What a direct member is given of its object, which is no node: its State, or itself.
pub inline fn partOf(comptime Of: type, object: anytype) Of {
    return if (comptime Of == *const runtime.Instance) object.instance else object.state;
}

/// What a direct member comes to: its answer, or AskGeneric whether or not it can say so itself.
pub fn Answered(comptime read: anytype) type {
    const Result = @typeInfo(@TypeOf(read)).@"fn".return_type.?;
    return switch (@typeInfo(Result)) {
        .error_union => |failable| AskGeneric!failable.payload,
        else => AskGeneric!Result,
    };
}

/// Whether `read` answers with a list of texts it writes.
pub fn writesTexts(comptime read: anytype) bool {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    return parameters.len == 2 and parameters[1].? == *dom.TextList;
}

/// The texts `read` writes of `receiver` as the call's result: an Array of Strings, of the function's realm (WebIDL 3.2.21). A list
/// longer than there is room for, and a text with a lone surrogate, are the generic callback's.
pub noinline fn answerTexts(comptime read: anytype, receiver: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // The buffers, with ReleaseSafe's 0xAA fill off for their declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var list: dom.TextList = undefined;
    var items: [dom.TextList.capacity]ffi.ListItem = undefined;
    return answerTextsIn(&list, &items, read, receiver, info);
}

fn answerTextsIn(list: *dom.TextList, items: *[dom.TextList.capacity]ffi.ListItem, comptime read: anytype, receiver: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    list.count = 0;
    try read(receiver, list);
    for (list.slice(), items[0..list.count]) |text, *item| item.* = webidl_conversions.textItem(text) orelse return error.AskGeneric;
    if (!ffi.v8_FunctionCallbackInfo_SetReturnList(info, items, list.count)) return error.AskGeneric;
}

/// What `read` says of `receiver` with the call's arguments, for a member whose arguments, if it has any, are no objects: a
/// text or a number is every world's.
pub inline fn ask(comptime how: std.builtin.CallModifier, comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) Answered(read) {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    if (comptime parameters.len == 1) return @call(how, read, .{receiver});
    if (comptime parameters[1].? == *dom.CallText) {
        const text = string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric;
        if (comptime parameters.len == 2) return @call(how, read, .{ receiver, text });
        if (comptime parameters[2].? == dom.Omitted) return if (layout.argumentCount(info) == 1) @call(how, read, .{ receiver, text, .omitted }) else error.AskGeneric;
        // Two texts, each where the table has it: when the second took the first one's place (string_caches.zig: a
        // slot a String, by its address) the first is gone. One String passed twice is in one place too.
        comptime std.debug.assert(parameters[2].? == *dom.CallText);
        const second = string_caches.textArgument(isolate, info, 1) orelse return error.AskGeneric;
        if (text == second and layout.heapObjectArgument(info, 0).? != layout.heapObjectArgument(info, 1).?) return error.AskGeneric;
        return @call(how, read, .{ receiver, text, second });
    }
    if (comptime parameters[1].? == dom.Omitted) return if (layout.argumentCount(info) == 0) @call(how, read, .{ receiver, .omitted }) else error.AskGeneric;
    // WebIDL 3.2.4.6, an `unsigned long`: an integer modulo 2^32.
    comptime std.debug.assert(parameters[1].? == u32);
    return @call(how, read, .{ receiver, @as(u32, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric)) });
}

/// What V8's optimized code calls for a member in place of the binding's callback, and what it answers with.
pub const FastCall = struct { function: *const anyopaque, answer: ffi.FastAnswer };

/// The fast call of `read`, `Interface`'s direct member (v8_wrapper.cpp fastCallOf says what one is, and the rule for it), or
/// null for a member that can have none: one with an argument, one that can ask for the generic callback - which a fast call
/// has not - one that writes, and one that answers with anything but a number or a boolean.
pub fn fastOf(comptime Interface: type, comptime read: anytype) ?FastCall {
    const function = @typeInfo(@TypeOf(read)).@"fn";
    if (function.param_types.len != 1 or writesNode(read)) return null;
    const answers: ffi.FastAnswer = switch (function.return_type.?) {
        bool => .boolean,
        u8, u16, i16, i32 => .int32,
        u32 => .uint32,
        f32, f64 => .number,
        else => return null,
    };
    return .{ .function = @ptrCast(&Fast(Interface, read).call), .answer = answers };
}

fn Fast(comptime Interface: type, comptime read: anytype) type {
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const Answer = switch (function.return_type.?) {
        bool => bool,
        u32 => u32,
        f32, f64 => f64,
        else => i32,
    };
    return struct {
        /// `receiver` is a Local, `options` FastApiCallbackOptions: each by its address, a word of V8's. The receiver is one the
        /// member's v8::Signature takes: V8 compiled the call for its map.
        ///
        /// Of an object that is gone - its wrapper severed at its realm's end - the callback throws a TypeError, and this says 0
        /// or false: a fast call throws nothing. No browser throws there, as its objects outlive their realm.
        fn call(receiver: usize, options: usize) callconv(.c) Answer {
            const isolate = layout.isolateOfFast(options);
            const object = layout.objectOfLocal(receiver);
            const of = if (comptime function.param_types[0].? == *const NodeBase) node: {
                const slot = layout.signedNodeSlot(isolate, object);
                const node = (if (slot) |main| nodeOfSlot(main) catch null else elsewhere(layout.signedPlatformLink(isolate, object))) orelse return gone;
                if (comptime checks) invariant.assert(node.instance().implements(Interface.State), @src());
                break :node node;
            } else partOf(function.param_types[0].?, stateOfLink(Interface, layout.signedPlatformLink(isolate, object)) catch return gone);
            protocol_agents.countReadPath(isolate, "direct_member_calls");
            protocol_agents.countReadPath(isolate, "fast_member_calls");
            return @call(page_call, read, .{of});
        }

        const gone: Answer = if (Answer == bool) false else 0;
    };
}

/// The node an isolated world's wrapper names, for a fast call, which has no callback to leave with a jump to. Out of line.
noinline fn elsewhere(link: layout.PlatformLink) ?*const NodeBase {
    return world_members.nodeOf(link);
}

/// Answer the call `info` is, of addEventListener or removeEventListener, with `change`, the direct member that changes a
/// node's listeners (EventTarget.direct_addEventListener). False with nothing done for any other receiver, for a callback
/// that is no object - null adds nothing, and the rest throw - and for an `options` that is a dictionary.
///
/// The callback is lent from the call's frame (HandleOwner.frame), as the generic conversion lends it: the list makes the
/// one hold it keeps. The conversions run no script here, whatever order they are asked in: a String is its text, an
/// object is an object, a boolean is itself.
pub inline fn answerListener(comptime change: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const node = nodeOfSlot(layout.receiverNodeSlot(isolate, info) orelse return false) catch return false;
    const given = layout.argumentCount(info);
    if (given < 2) return false;
    const capture = given > 2 and (layout.booleanArgument(isolate, info, 2) orelse no: {
        if (layout.nullishArgument(isolate, info, 2) != .undefined) return false;
        break :no false;
    });
    if (!ffi.v8_FunctionCallbackInfo_ArgumentIsObject(info, 1)) return false;
    const text = string_caches.textArgument(isolate, info, 0) orelse return false;
    var word: usize = undefined;
    const callback: runtime.BorrowedCallbackInterface = .{ .object = .{ .handle = .{ .ptr = @ptrCast(layout.argumentHandle(info, 1, &word)) } }, .owner = .frame };
    // Past the call the word names nothing (interface.endBorrowedCallback).
    defer if (comptime checks) {
        word = 0;
    };
    change(@constCast(node), text, callback, capture) catch return false;
    protocol_agents.countReadPath(isolate, "callback_frame_reads");
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// Whether `direct`, a direct member, changes a node's listeners (`answerListener`).
pub fn changesListeners(comptime direct: anytype) bool {
    return @typeInfo(@TypeOf(direct)).@"fn".param_types.len == 4;
}

/// Answer the call `info` is, of `Interface`'s [SameObject] attribute, with the child its object keeps - `kept`, codegen's
/// `kept_<attribute>` of the node or of the State - and end it. `rest` is what there is to do when there is none yet, or when
/// the child's main-world wrapper is not tied to this owner: the generic getter makes the one, and draws the other's edges
/// (binding_plumbing.linkSameObject).
pub inline fn answerKept(comptime Interface: type, comptime checked: Receiver, comptime node_interface: bool, comptime kept: anytype, info: *const ffi.FunctionCallbackInfo, comptime rest: Rest) void {
    tryAnswerKept(Interface, checked, node_interface, kept, info) catch |why| switch (why) {
        error.AskGeneric => return rest(info),
        error.Elsewhere => return if (comptime checked == .signed) world_members.Kept(Interface, node_interface, kept, rest).call(info) else rest(info),
    };
}

inline fn tryAnswerKept(comptime Interface: type, comptime checked: Receiver, comptime node_interface: bool, comptime kept: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    const isolate = layout.isolateOf(info);
    const Reads = @typeInfo(@TypeOf(kept)).@"fn".param_types[0].?;
    var owner: *const runtime.Instance = undefined;
    const child = child: {
        if (comptime node_interface) {
            const node = try nodeReceiver(Interface, checked, isolate, info);
            owner = node.instance();
            break :child if (comptime Reads == *const NodeBase) kept(node) else kept(owner.stateAs(Interface.State) orelse return error.AskGeneric);
        }
        const link = platformLinkOfReceiver(checked, isolate, info);
        const object = try stateOfLink(Interface, link);
        owner = object.instance;
        if (!isMainWorlds(link, owner)) return error.Elsewhere;
        break :child kept(object.state);
    } orelse return error.AskGeneric;
    const record = wrapper_cache.mainRecordOf(child) orelse return error.AskGeneric;
    // Both edges between the two wrappers are in place (Cell.same_object_owner; only a wrapper the cache holds by its anchor is
    // ever tied, so the record is not a boxed one).
    if (record.same_object_owner != owner) return error.AskGeneric;
    if (comptime checks) invariant.assert(!record.bits.boxed and ffi.v8_Value_SameObjectLinkedTo(isolate, @ptrCast(record.handle()), owner), @src());
    if (!layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// What an indexed read of a list came to.
pub const Indexed = enum { answered, no_such_index, ask_generic };

/// The interface whose direct member answers the special operation of `Interface` that its generated function `function` runs
/// (webidl.SpecialOperations), or null for none: the nearest of `Interface` and its ancestors that declares the operation.
/// `select.options[0]` is HTMLCollection's; `form.elements.email` HTMLFormControlsCollection's own.
pub fn definerOf(comptime Interface: type, comptime function: []const u8) ?type {
    if (!std.mem.startsWith(u8, function, "call_")) return null;
    const member = function["call_".len..];
    if (declares(Interface, member)) return Interface;
    // An operation of its own with no direct member shadows its ancestor's.
    inline for (Interface.Meta.own_methods) |own| if (std.mem.eql(u8, own, member)) return null;
    return if (@hasDecl(Interface.Meta, "ParentInterface")) definerOf(Interface.Meta.ParentInterface, function) else null;
}

/// The name of `definerOf`'s direct member.
pub fn declarationOf(comptime function: []const u8) []const u8 {
    return declarationName(function["call_".len..]);
}

/// `Definer`'s part of `state`, the State of an interface that is `Definer` or an heir of it: a State nests its parent's
/// (runtime.FlattenedState).
pub inline fn stateOfDefiner(comptime Definer: type, state: anytype) *const Definer.State {
    return if (comptime @TypeOf(state) == *const Definer.State) state else stateOfDefiner(Definer, &state.base);
}

/// What `read`, `Definer`'s direct member of an indexed getter, says of the object whose State `state` is and of `index`: it takes
/// the object's node, or the definer's part of the State.
pub inline fn askIndexed(comptime how: std.builtin.CallModifier, comptime Definer: type, comptime read: anytype, state: anytype, index: u32) Answered(read) {
    if (comptime @typeInfo(@TypeOf(read)).@"fn".param_types[0].? == *const NodeBase) return @call(how, read, .{ dom.node_base.ofState(state), index });
    return @call(how, read, .{ stateOfDefiner(Definer, state), index });
}

/// Answer the indexed interceptor's read `info` is - WebIDL 3.9.1 [[GetOwnProperty]], for an index - with `Definer`'s direct
/// member of the operation that is `Interface`'s indexed getter (`item`; `definerOf`): the item's own wrapper, or no such
/// index. `list[i]` is the read `list.item(i)` is but for its null, so the one function answers both.
pub inline fn answerIndexed(comptime Interface: type, comptime Definer: type, comptime read: anytype, index: u32, info: *const ffi.PropertyCallbackInfo) Indexed {
    const isolate = layout.isolateOfProperty(info);
    const list = holderState(Interface, isolate, info, true) catch |why| switch (why) {
        error.AskGeneric => return .ask_generic,
        error.Elsewhere => return world_members.indexed(Interface, Definer, read, index, info),
    };
    const item = (askIndexed(page_call, Definer, read, list, index) catch return .ask_generic) orelse return .no_such_index;
    // A node, by its own slot; no other list's getter is a direct member's.
    comptime std.debug.assert(@TypeOf(item) == *const NodeBase);
    if (!layout.returnPropertyWrapper(info, &item.wrapper)) return .ask_generic;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// `Interface`'s State of the object an interceptor's holder - a list, a form; for `heir[i]` too - is the own wrapper of; with
/// `main_world`, only when the wrapper is the main world's, which a node's always is here (the module's comment).
pub inline fn holderState(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo, comptime main_world: bool) Unanswered!*const Interface.State {
    if (comptime Interface.vtable.counted != null) {
        const instance = (try nodeOfSlot(layout.holderNodeSlot(isolate, info) orelse return error.Elsewhere)).instance();
        // The interceptor is the interface's own template's, and it has no heirs that are nodes.
        if (instance.vtable != &Interface.vtable) return error.AskGeneric;
        return @ptrCast(@alignCast(instance.state));
    }
    const link = layout.holderPlatformLink(isolate, info);
    const object = try stateOfLink(Interface, link);
    if (comptime main_world) if (!isMainWorlds(link, object.instance)) return error.Elsewhere;
    return object.state;
}

/// The node `this` is, when it is a node's main-world wrapper and the node implements `Interface`.
inline fn nodeReceiver(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) Unanswered!*const NodeBase {
    if (comptime checked == .signed) {
        // A wrapper is made from the template of its node's own interface: an heir of `Interface`, V8 says.
        const signed = try nodeOfSlot(layout.signedReceiverNodeSlot(isolate, info) orelse return error.Elsewhere);
        if (comptime checks) invariant.assert(signed.instance().implements(Interface.State), @src());
        return signed;
    }
    protocol_agents.countReadPath(isolate, "receiver_type_checks");
    const node = try nodeOfSlot(layout.receiverNodeSlot(isolate, info) orelse return error.AskGeneric);
    const implements = if (comptime NodeBase.typesImplementing(Interface.Meta.name)) |types|
        types == NodeBase.every_type or types & (@as(u16, 1) << @intCast(node.node_type)) != 0
    else
        node.instance().implements(Interface.State);
    if (comptime checks) invariant.assert(implements == node.instance().implements(Interface.State), @src());
    return if (implements) node else error.AskGeneric;
}

/// The object `this` is, and its `Interface` State, when it is a non-node platform object's own wrapper and the object
/// implements `Interface`; with `main_world`, only when the wrapper is the main world's.
inline fn objectReceiver(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime main_world: bool) Unanswered!Linked(Interface) {
    if (comptime checked == .own_global) {
        if (comptime main_world) @compileError("a direct member of a global answers with no object: its global's wrapper does not say which world's it is");
        const global = context_manager.currentGlobalObject(info) orelse return error.AskGeneric;
        return .{ .instance = global, .state = global.stateAs(Interface.State) orelse return error.AskGeneric };
    }
    const link = platformLinkOfReceiver(checked, isolate, info);
    const object = try stateOfLink(Interface, link);
    if (comptime main_world) if (!isMainWorlds(link, object.instance)) return error.Elsewhere;
    return object;
}

/// What a wrapper that is no node's names.
fn Linked(comptime Interface: type) type {
    return struct { instance: *const runtime.Instance, state: *const Interface.State };
}

pub inline fn platformLinkOfReceiver(comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) layout.PlatformLink {
    if (comptime checked == .signed) return layout.signedReceiverPlatformLink(isolate, info);
    if (comptime checked == .own_location) return .{ .word = ffi.v8_FunctionCallbackInfo_OwnLocationLink(info) };
    protocol_agents.countReadPath(isolate, "receiver_type_checks");
    return layout.receiverPlatformLink(isolate, info);
}

/// The object `link` reaches, and its `Interface` State.
///
/// Most objects of an interface are its own and no heir's, and say so by the one word that is read first: their vtable is
/// `Interface.vtable` - which nothing freed and nothing of another type has, so the net and the brand check are this one
/// comparison - and their State starts with `Interface.State`. An heir's object (a RadioNodeList, for NodeList) is found
/// in its ancestry (runtime.Instance.stateAs).
pub inline fn stateOfLink(comptime Interface: type, link: layout.PlatformLink) AskGeneric!Linked(Interface) {
    const linked: *const runtime.Instance = @ptrCast(link.instance() orelse return error.AskGeneric);
    if (linked.vtable == &Interface.vtable) {
        // The field read as what it is: a cast of its value would test its alignment at every read.
        const state = @as(*const *const Interface.State, @ptrCast(&linked.state)).*;
        if (comptime checks) invariant.assert(state == linked.stateAs(Interface.State), @src());
        return .{ .instance = linked, .state = state };
    }
    if (!hasVtable(linked)) return error.AskGeneric;
    return .{ .instance = linked, .state = linked.stateAs(Interface.State) orelse return error.AskGeneric };
}

/// Whether `link` is what the object's main-world wrapper names.
inline fn isMainWorlds(link: layout.PlatformLink, instance: *const runtime.Instance) bool {
    const main = link.isMainWorlds();
    if (comptime checks) invariant.assert(main == if (wrapper_cache.mainRecordOf(instance)) |record| link.isRecord(record) else false, @src());
    return main;
}

/// The instance `link` reaches: null for no wrapper and for a severed one.
///
/// The one word a use after free would show in is read and tested first, as a node's is (`nodeOfSlot`): the instance's
/// vtable, which the slab zeroes when it frees the slot, and which no poison is.
pub inline fn instanceOfLink(link: layout.PlatformLink) AskGeneric!*const runtime.Instance {
    const instance: *const runtime.Instance = @ptrCast(link.instance() orelse return error.AskGeneric);
    return if (hasVtable(instance)) instance else error.AskGeneric;
}

/// The net of `instanceOfLink`: the word is an address, as a freed slot's is not.
inline fn hasVtable(instance: *const runtime.Instance) bool {
    return @intFromPtr(instance.vtable) -% 1 < (1 << 48) - 1;
}

/// The node whose wrapper slot `slot` is; not one that is not registered.
///
/// [ruling lean1-5], [ruling bind621-2]: in every build, the one word a use after free would show in - the node's owner
/// - is read and tested before anything else of the node is (NodeBase.ownerIsAddress). An anchor is severed before its
/// node is freed, so it never fails; it is the net for the day that stops being the rule. Six instructions.
pub inline fn nodeOfSlot(slot: *layout.NodeSlot) AskGeneric!*const NodeBase {
    const node: *const NodeBase = dom.refcount.nodeOfWrapperSlot(@ptrCast(slot));
    return if (node.ownerIsAddress()) node else error.AskGeneric;
}

/// Argument `index`, of type `Node?`.
inline fn nodeArgument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!?*const NodeBase {
    return switch (layout.nodeArgument(isolate, info, index)) {
        .none => null,
        .slot => |slot| try nodeOfSlot(slot),
        .other => error.AskGeneric,
    };
}

/// The first argument, of type `Node`, for a member that writes it.
inline fn nodeToWrite(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!*NodeBase {
    return switch (layout.nodeArgument(isolate, info, 0)) {
        .slot => |slot| @constCast(try nodeOfSlot(slot)),
        .none, .other => error.AskGeneric,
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

/// The result `text`, put together for the call. A longer one than `longest_joined` is the generic callback's.
noinline fn returnJoined(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, text: dom.JoinedText) AskGeneric!Left {
    // The buffer, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var buffer: [longest_joined]u8 = undefined;
    return returnJoinedIn(&buffer, isolate, info, text);
}

fn returnJoinedIn(buffer: *[longest_joined]u8, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, text: dom.JoinedText) AskGeneric!Left {
    if (text.len() > buffer.len) return error.AskGeneric;
    binding_plumbing.returnText(isolate, info, text.copy(buffer));
    return .nothing;
}

const longest_joined = 1024;

/// The result as the call's return value, and what is left to do: nothing, or the wrapper of a node that has none. Nothing is
/// set for an object with no wrapper yet that is no node.
pub inline fn setResult(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, value: anytype) AskGeneric!Left {
    switch (@TypeOf(value)) {
        // V8 starts the return slot at undefined (builtins, Generate_CallApiCallbackImpl).
        void => {},
        bool => layout.returnBool(isolate, info, value),
        u8, u16, i16, i32, u32 => layout.returnInteger(info, value),
        // A writer's: the node its first argument is, by the value that was passed.
        *NodeBase => layout.returnArgument(info, 0),
        f32, f64 => layout.returnNumber(info, value),
        ?*const NodeBase, ?*NodeBase => if (value) |node| {
            if (!layout.returnNodeWrapper(info, &node.wrapper)) return .wrapperOf(node.registeredInstance() orelse return error.AskGeneric);
        } else layout.returnNull(isolate, info),
        // An object of any kind: a node by its own slot, another by its main-world record - but a realm's global, whose
        // record is a box, or one no main-world cache holds, by the generic conversion.
        ?*const runtime.Instance, ?*runtime.Instance => if (value) |instance| {
            if (instance.vtable.counted != null) {
                const slot = node_wrappers.slotOfInstance(@constCast(instance)) orelse return error.AskGeneric;
                if (!layout.returnNodeWrapper(info, @ptrCast(slot))) return .wrapperOf(@constCast(instance));
            } else {
                const record = wrapper_cache.mainRecordOf(instance) orelse return error.AskGeneric;
                if (record.bits.boxed or !layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
            }
        } else layout.returnNull(isolate, info),
        []const u8 => binding_plumbing.returnText(isolate, info, value),
        ?[]const u8 => if (value) |text| binding_plumbing.returnText(isolate, info, text) else layout.returnNull(isolate, info),
        dom.JoinedText => {
            if (value.second.len == 0) {
                binding_plumbing.returnText(isolate, info, value.first);
                return .nothing;
            }
            return returnJoined(isolate, info, value);
        },
        // WebIDL 3.2.18: an enumeration's value is its string.
        else => |T| if (comptime @typeInfo(T) == .@"enum") binding_plumbing.returnText(isolate, info, T.idl_values[@backingInt(value)]) else @compileError("a direct member cannot return " ++ @typeName(T)),
    }
    return .nothing;
}
