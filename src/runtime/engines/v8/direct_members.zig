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
//!     fn (node: *NodeBase, type: *dom.CallText, callback: runtime.BorrowedCallbackInterface, capture: bool) T
//!                                                               addEventListener, removeEventListener (`answerListener`)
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
//! A member that MAKES a node (`document.createElement('div')`, and `node.cloneNode(true)` and `document.importNode(content,
//! true)`; lane ins653, GitHub #758) is direct too, by its type:
//!
//!     fn (node: *const NodeBase, tag: dom.CallText.HtmlTag) AskGeneric!*NodeBase
//!     fn (node: *const NodeBase, subtree: bool) AskGeneric!*NodeBase                             with an optional `boolean`
//!     fn (document: *const NodeBase, node: *const NodeBase, subtree: bool) AskGeneric!*NodeBase  ... after a required `Node`
//!
//! whose answer is no node's to be null: the node it made, whole, held by its creator's reference, or `error.AskGeneric`
//! with nothing made. What can say no is asked before it is called (`tryAnswerMade`), and the wrapper is the last thing
//! the call makes: one that has no memory takes the node with it, and the generic callback throws what it throws. The
//! wrapper's reference is the creator's, taken over.
//!
//! What makes an object for script runs outside the bracket too, but the bracket's end is where an agent frees what
//! collections found dead and tells its engine what its nodes hold. A member that makes a node pays that at its own return,
//! as a writer does (below); one that only gives a node its wrapper leaves both to the bracketed code while anything is owed
//! (dom_algorithm.owesAtReturn).
//!
//! A CONSTRUCTOR with one string argument - `new Event('x')` - is direct when codegen's list names its interface:
//!
//!     fn (realm: runtime.Context, text: dom.CallText) AskGeneric!*runtime.Instance
//!
//! `direct_constructor`, whose answer is the object it made or `error.AskGeneric` with nothing made. V8 has made the
//! object script gets, and that object's map says whose realm it is (`tryConstruct`).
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
//! So may one change the TREE: `parent.appendChild(node)`, `node.remove()` of a node with a few under it at most, where nothing
//! is told of it (dom.mutation insertDirectly). Its arguments are nodes to write too, `*NodeBase`, and the `*NodeBase` it
//! answers with is one of them: the call's result is the value that was passed, so nothing after the write can say no. A
//! child that goes and that nobody holds is queued for its teardown, as any tree is whose last holder is gone
//! (dom.refcount_teardown): it is freed at the exit, or later.
//!
//! An operation that takes any number of arguments - `parent.append(...)`, `classList.add(...)` - is direct for the call a
//! page makes most, with one, and says so by nothing: that its last parameter is a list is read of the generic function
//! (`Arguments`), so an impl cannot forget the count: it is handed a list of up to eight (dom/call_lists.zig).
//!
//! An object that is no node is given to its writer as its State, `*State`. One that only goes to another node is a writer too:
//! `walker.nextNode()` (lane sel667, GitHub #785) lets go of the node it was at where something else holds that, and else leaves
//! the step to the generic callback.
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
const plain_object_wrap = @import("plain_object_wrap.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");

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
    if (comptime makesElement(@TypeOf(read))) {
        tryAnswerMade(Interface, read, info) catch return false;
    } else if (comptime makesNode(@TypeOf(read))) {
        tryAnswerAfter(Interface, read, info) catch return false;
    } else tryAnswer(Interface, read, info) catch return false;
    return true;
}

/// Whether a direct member makes the node it answers: it is given a tag.
fn makesElement(comptime Read: type) bool {
    const function = @typeInfo(Read).@"fn";
    return function.param_types.len == 2 and function.param_types[1].? == dom.CallText.HtmlTag;
}

/// Whether a direct member makes the node it answers after another: its result is a node it may write, and never null, of a
/// receiver it only reads. (One that writes its receiver answers with a node it was given.)
fn makesNode(comptime Read: type) bool {
    const function = @typeInfo(Read).@"fn";
    const Result = function.return_type.?;
    return function.param_types[0].? == *const NodeBase and @typeInfo(Result) == .error_union and @typeInfo(Result).error_union.payload == *NodeBase;
}

/// Answer the call `info` is, of an operation of `Interface` that makes a node after another, its object or its argument, with
/// `make`.
///
/// Another argument than a node and a boolean is the generic callback's, whatever it is: its conversion can run script. So is a
/// node of another realm than the function's, one of a realm that has ended or is detached (its table is closed), and a call
/// with something owed at the agent's safe point. None of that is made any different by `make`, which runs no script and
/// starts no collection; the wrapper's own allocation may, with the node whole and held.
inline fn tryAnswerAfter(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    // A test gives every copy to the generic callback, to compare with what that makes.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const receiver = try nodeReceiver(Interface, isolate, info);
    const realm = receiver.instance().ctx;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const table = plain_node_wrap.openTable(isolate, realm) orelse return error.AskGeneric;
    if (dom_algorithm.owesAtReturn(isolate)) return error.AskGeneric;
    const node = try if (comptime @typeInfo(@TypeOf(make)).@"fn".param_types.len == 2)
        make(receiver, try optionalBoolean(isolate, info, 0) orelse false)
    else
        make(receiver, try nodeToWrite(isolate, info, 0), try optionalBoolean(isolate, info, 1) orelse false);
    if (comptime checks) invariant.assert(node.instance().ctx == realm, @src());
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(table, isolate, node, node.instance(), .in_a_callback) != null) {
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, node.instance())) {
        dom.node_creation.destroyUninserted(node.instance());
        return error.AskGeneric;
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_makes");
}

/// Answer the call `info` is, of an operation of `Interface` that makes an element from a name, with `make`.
///
/// The optional arguments are the generic callback's, whatever they are: their conversion can run script. So is a node of
/// another realm than the function's, one of a realm that has ended or is detached (its table is closed), and a name that is
/// no tag's. None of that is made any different by `make`, which runs no script and starts no collection; the wrapper's own
/// allocation may, with the node whole and held.
///
/// A page makes its elements in one document, and the frame of each call says the same three words as the last one's: what
/// they came to is kept (`Made`), and found by comparing them. Each was asked again: the receiver's map, its place in V8's
/// pointer table, its anchor, its node, that node's realm, the realm's context and its table, 80 of an element's 1,480
/// instructions.
inline fn tryAnswerMade(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    comptime std.debug.assert(std.mem.eql(u8, Interface.Meta.name, "Document"));
    const isolate = layout.isolateOf(info);
    if (layout.argumentCount(info) != 1) return error.AskGeneric;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return error.AskGeneric;
    const teardown = storage.deferred_teardown orelse return error.AskGeneric;
    const last = storage.last_call orelse firstCall(isolate, storage) orelse return error.AskGeneric;
    const made = &last.made;
    if (made.receiver != layout.receiverAddress(info) or made.context != layout.contextAddress(info)) {
        if (!learnMaker(Interface, isolate, info, made)) return error.AskGeneric;
    } else if (comptime checks) auditMaker(Interface, isolate, info, made);
    if (made.name != layout.argumentAddress(info, 0)) {
        if (!learnTag(isolate, info, made)) return error.AskGeneric;
    } else if (comptime checks) invariant.assert(made.tag == @backingInt(dom.prepared_elements.tagOf(string_caches.textArgument(isolate, info, 0).?).?), @src());
    const receiver = makerOf(made);
    // [ruling lean1-5], as `nodeOfSlot` asks it.
    if (!receiver.ownerIsAddress()) return error.AskGeneric;
    const node = try make(receiver, @fromBackingInt(@as(u8, @truncate(made.tag))));
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(tableOf(made), isolate, node, node.instanceOfNew(), .in_a_callback) != null) {
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, node.instance())) {
        dom.node_creation.destroyUninserted(node.instance());
        return error.AskGeneric;
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

const Made = ffi.LastCall.Made;

/// The node `made.receiver` is the wrapper of, and its realm's open table: each word read as what it is (`learnMaker` wrote it).
inline fn makerOf(made: *const Made) *const NodeBase {
    return @as(*const *const NodeBase, @ptrCast(&made.node)).*;
}
inline fn tableOf(made: *const Made) *plain_node_wrap.Table {
    return @as(*const *plain_node_wrap.Table, @ptrCast(&made.table)).*;
}

noinline fn firstCall(isolate: *ffi.Isolate, storage: *isolate_templates.IsolateTemplates) ?*ffi.LastCall {
    storage.last_call = ffi.v8_Isolate_LastCall(isolate);
    return storage.last_call;
}

/// `made` says from here what the receiver and the context of the call `info` come to; false, and it says nothing, when they
/// are the generic callback's.
noinline fn learnMaker(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *Made) bool {
    protocol_agents.countReadPath(isolate, "maker_lookups");
    made.receiver = 0;
    const node = nodeReceiver(Interface, isolate, info) catch return false;
    const realm = node.instance().ctx;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return false)))) return false;
    made.table = plain_node_wrap.openTable(isolate, realm) orelse return false;
    made.node = node;
    // Read after V8 may have been asked, which moves nothing.
    made.context = layout.contextAddress(info);
    made.receiver = layout.receiverAddress(info);
    return true;
}

/// `made` says from here which tag the name the call `info` passes is; false for one that is none.
///
/// Reading a String may flatten it, and that collect: everything `made` said is gone then, and is said again.
noinline fn learnTag(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *Made) bool {
    protocol_agents.countReadPath(isolate, "maker_lookups");
    const receiver = made.*;
    made.name = 0;
    const text = string_caches.textArgument(isolate, info, 0) orelse return false;
    const tag = dom.prepared_elements.tagOf(text) orelse return false;
    if (made.receiver == 0) {
        made.node = receiver.node;
        made.table = receiver.table;
        made.context = layout.contextAddress(info);
        made.receiver = layout.receiverAddress(info);
    }
    made.tag = @backingInt(tag);
    made.name = layout.argumentAddress(info, 0);
    return true;
}

/// Debug builds: what `made` says of the call `info` is what asking says.
fn auditMaker(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *const Made) void {
    const node = nodeReceiver(Interface, isolate, info) catch invariant.fail(@src(), "a maker's receiver is no node any more");
    invariant.assert(node == makerOf(made) and plain_node_wrap.openTable(isolate, node.instance().ctx) == tableOf(made), @src());
    invariant.assert(layout.runsInContext(info, @ptrCast(@alignCast(node.instance().ctx.engine_ctx.?))), @src());
}

/// Answer the construct call `info` is, of `Interface`'s constructor, with `make`, its impl's `direct_constructor`. False
/// with nothing done when it cannot.
pub inline fn construct(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryConstruct(Interface, make, info) catch return false;
    return true;
}

/// One string argument, a construct call, and an object of the map a realm's prepared object has: then the realm is that
/// one, the call is the main world's, and NewTarget is the interface object itself - nothing the constructor's steps ask
/// can be different (plain_object_wrap.zig `Constructor`). What makes nothing different is asked last: with something owed
/// at a binding's return the generic callback answers, and pays it.
inline fn tryConstruct(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    if (layout.argumentCount(info) != 1) return error.AskGeneric;
    const object = layout.constructed(info) orelse return error.AskGeneric;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return error.AskGeneric;
    const known = storage.constructors.find(&Interface.vtable, object) orelse return error.AskGeneric;
    if (dom_algorithm.owesAtReturn(isolate)) return error.AskGeneric;
    const instance = try make(known.realm, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric);
    plain_object_wrap.takeReceiver(isolate, info, known, instance) catch {
        runtime.gc.releaseFailedConstruction(instance);
        return error.AskGeneric;
    };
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
    else if (comptime function.param_types[1].? == *dom.CallText)
        read(receiver, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric)
    else if (comptime function.param_types[1].? == u32)
        // WebIDL 3.2.4.6, an `unsigned long`: an integer modulo 2^32.
        read(receiver, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric))
    else
        read(receiver, try nodeArgument(isolate, info, 0));
    try setResult(isolate, info, if (comptime @typeInfo(@TypeOf(result)) == .error_union) try result else result);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// Whether `member`, a direct member of `Interface`, is a writer: it is given its object to write.
pub fn isWriter(comptime Interface: type, comptime member: anytype) bool {
    const Receiver = @typeInfo(@TypeOf(member)).@"fn".param_types[0].?;
    return Receiver == *NodeBase or (Receiver != *const NodeBase and Receiver == *Interface.State);
}

/// What a writer's IDL says of how many arguments a call has.
pub const Arguments = enum {
    /// The ones the member takes. A call that has more has them ignored (WebIDL 3.7.6), and one that has fewer has none
    /// there, which every reader below says no to.
    declared,
    /// Any number: the member is given a list (`GivenList`).
    any_number,
};

/// Make the change the call `info` asks for with `change`, `Interface`'s direct member and a writer. False with nothing done
/// when it cannot.
pub inline fn write(comptime Interface: type, comptime change: anytype, comptime arguments: Arguments, info: *const ffi.FunctionCallbackInfo) bool {
    tryWrite(Interface, change, arguments, info) catch return false;
    return true;
}

inline fn tryWrite(comptime Interface: type, comptime change: anytype, comptime arguments: Arguments, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // A test gives every write to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const takes = @typeInfo(@TypeOf(change)).@"fn".param_types;
    const takes_nodes = comptime takes.len == 2 and takes[1].? == *const dom.CallNodes;
    const takes_texts = comptime takes.len == 2 and takes[1].? == *const dom.CallTexts;
    const takes_list = comptime takes_nodes or takes_texts;
    if (comptime takes_list != (arguments == .any_number)) @compileError("a direct member of an operation that takes any number of arguments is given a list of them, and no other is");
    // The commonest no of a member that takes a list, before anything is read of the object.
    if (comptime takes_list) if (layout.argumentCount(info) > dom.call_lists.most) return error.AskGeneric;
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const object = if (comptime takes[0].? == *NodeBase)
        @constCast(try nodeReceiver(Interface, isolate, info))
    else
        @constCast(try objectReceiver(Interface, isolate, info, returnsWrapper(@typeInfo(@TypeOf(change)).@"fn".return_type.?)));
    const queued = if (comptime checks) teardown.queued_total else {};
    // Two nodes: the second is the one the member hands back (replaceChild), or a place, which may be null (insertBefore).
    const hands_back_second = comptime takes.len == 3 and takes[2].? == *NodeBase;
    var list: if (takes_nodes) GivenList(dom.CallNodes) else if (takes_texts) GivenList(dom.CallTexts) else void = undefined;
    var nodes: if (takes_nodes) [dom.call_lists.most]?*NodeBase else void = undefined;
    const result = if (comptime takes.len == 1)
        change(object)
    else if (comptime takes_nodes)
        change(object, try list.ofNodes(isolate, info, &nodes))
    else if (comptime takes_texts)
        change(object, try list.ofTexts(isolate, info))
    else if (comptime takes.len == 2 and takes[1].? == *NodeBase)
        change(object, try nodeToWrite(isolate, info, 0))
    else if (comptime takes.len == 2 and takes[1].? == bool)
        change(object, layout.booleanArgument(isolate, info, 0) orelse return error.AskGeneric)
    else if (comptime takes.len == 2 and (takes[1].? == i32 or takes[1].? == u32))
        // WebIDL 3.2.4.5 and 3.2.4.6: an integer modulo 2^32, as either type has it.
        change(object, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric))
    else if (comptime takes.len == 2)
        change(object, try textToWrite(isolate, info, 0, 0))
    else if (comptime hands_back_second)
        change(object, try nodeToWrite(isolate, info, 0), try nodeToWrite(isolate, info, 1))
    else if (comptime takes[1].? == *NodeBase)
        change(object, try nodeToWrite(isolate, info, 0), @constCast(try nodeArgument(isolate, info, 1)))
    else if (comptime takes[2].? == ?bool)
        change(object, try textToWrite(isolate, info, 0, 0), try optionalBoolean(isolate, info, 1))
    else two: {
        // Two texts, each where the table has it: when the second took the first one's place (string_caches.zig: a
        // slot a String, by its address) the first is gone. One String passed twice is in one place too. The text of a
        // number has a place by the argument's own index.
        const first = try textToWrite(isolate, info, 0, 0);
        const second = try textToWrite(isolate, info, 1, 1);
        if (first == second and layout.heapObjectArgument(info, 0).? != layout.heapObjectArgument(info, 1).?) return error.AskGeneric;
        break :two change(object, first, second);
    };
    const value = try result;
    if (comptime @TypeOf(value) == *NodeBase) {
        // The node an argument is, by the value that was passed.
        const passed = comptime @intFromBool(hands_back_second);
        if (comptime checks) invariant.assert(value == nodeToWrite(isolate, info, passed) catch null and !value.rc_flags.garbage, @src());
        layout.returnArgument(info, passed);
    } else try setResult(isolate, info, value);
    // Nothing it was given is freed below: the trees it may have queued for their teardown are ones that nobody held
    // (dom.mutation `Going`), and its node is held by the wrapper it is.
    if (comptime checks) invariant.assert(if (comptime takes[0].? == *NodeBase) !object.rc_flags.garbage else teardown.queued_total == queued, @src());
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_writes");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

/// The agent's teardown queue; null for an isolate that is no agent's.
inline fn teardownQueue(isolate: *ffi.Isolate) ?*runtime.gc.DeferredTeardown {
    return (isolate_templates.getTemplateStorage(isolate) orelse return null).deferred_teardown;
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

/// The interface whose direct member answers the special operation of `Interface` that its generated function `function` runs
/// (webidl.SpecialOperations), or null for none: the nearest of `Interface` and its ancestors that declares the operation.
/// `select.options[0]` is HTMLCollection's; `form.elements.email` HTMLFormControlsCollection's own.
pub fn definerOf(comptime Interface: type, comptime function: []const u8) ?type {
    if (!std.mem.startsWith(u8, function, "call_")) return null;
    const member = function["call_".len..];
    if (@hasDecl(Interface, declarationName(member))) return Interface;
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

/// Answer the indexed interceptor's read `info` is - WebIDL 3.9.1 [[GetOwnProperty]], for an index - with `Definer`'s direct
/// member of the operation that is `Interface`'s indexed getter (`item`; `definerOf`): the item's own wrapper, or no such
/// index. `list[i]` is the read `list.item(i)` is but for its null, so the one function answers both.
pub inline fn answerIndexed(comptime Interface: type, comptime Definer: type, comptime read: anytype, index: u32, info: *const ffi.PropertyCallbackInfo) Indexed {
    const isolate = layout.isolateOfProperty(info);
    const list = holderState(Interface, isolate, info, true) catch return .ask_generic;
    const item = (read(stateOfDefiner(Definer, list), index) catch return .ask_generic) orelse return .no_such_index;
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

/// `Interface`'s State of the object an interceptor's holder - a list, a form; for `heir[i]` too - is the own wrapper of; with
/// `main_world`, only when the wrapper is the main world's, which a node's always is here (the module's comment).
pub inline fn holderState(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo, comptime main_world: bool) AskGeneric!*const Interface.State {
    switch (layout.holderWrapped(isolate, info)) {
        .none => return error.AskGeneric,
        .node => |slot| {
            if (comptime Interface.vtable.counted == null) return error.AskGeneric;
            const instance = (try nodeOfSlot(slot orelse return error.AskGeneric)).instance();
            // The interceptor is the interface's own template's, and it has no heirs that are nodes.
            if (instance.vtable != &Interface.vtable) return error.AskGeneric;
            return @ptrCast(@alignCast(instance.state));
        },
        .object => |link| {
            if (comptime Interface.vtable.counted != null) return error.AskGeneric;
            const object = try stateOfLink(Interface, link);
            if (comptime main_world) if (!isMainWorlds(link, object.instance)) return error.AskGeneric;
            return object.state;
        },
    }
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
        // The field read as what it is: a cast of its value would test its alignment at every read.
        const state = @as(*const *const Interface.State, @ptrCast(&linked.state)).*;
        if (comptime checks) invariant.assert(state == linked.stateAs(Interface.State), @src());
        return .{ .instance = linked, .state = state };
    }
    const instance = try instanceOfLink(link);
    return .{ .instance = instance, .state = instance.stateAs(Interface.State) orelse return error.AskGeneric };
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

/// Argument `index`, of type `Node?`.
inline fn nodeArgument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!?*const NodeBase {
    return switch (layout.nodeArgument(isolate, info, index)) {
        .none => null,
        .slot => |slot| try nodeOfSlot(slot),
        .other => error.AskGeneric,
    };
}

/// Argument `index`, of type `Node`, for a member that writes it.
inline fn nodeToWrite(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!*NodeBase {
    return switch (layout.nodeArgument(isolate, info, index)) {
        .slot => |slot| @constCast(try nodeOfSlot(slot)),
        .none, .other => error.AskGeneric,
    };
}

/// Argument `index` as the text a writer takes: a String's, or that of a number or a boolean, which has `place` of the two there
/// are for one.
inline fn textToWrite(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, index: c_int, place: u1) AskGeneric!*dom.CallText {
    if (string_caches.textArgument(isolate, info, index)) |text| return text;
    return string_caches.primitiveArgument(isolate, info, index, place) orelse error.AskGeneric;
}

/// The arguments of the call `info` as a member is given them that takes any number: `List`, dom.CallNodes or dom.CallTexts.
fn GivenList(comptime List: type) type {
    return struct {
        list: List,
        isolate: *ffi.Isolate,
        info: *const ffi.FunctionCallbackInfo,

        const Self = @This();

        /// Nearly every call has one.
        inline fn ofNodes(self: *Self, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, nodes: *[dom.call_lists.most]?*NodeBase) AskGeneric!*const List {
            const count = layout.argumentCount(info);
            self.* = .{ .list = .{ .nodes = nodes, .count = @intCast(count), .texts = 0, .text_at = &textAt }, .isolate = isolate, .info = info };
            if (count != 0) try self.takeNode(0);
            if (count > 1) try self.takeRest(count);
            return &self.list;
        }

        noinline fn takeRest(self: *Self, count: c_int) AskGeneric!void {
            inline for (1..dom.call_lists.most) |index| {
                if (index == count) return;
                try self.takeNode(index);
            }
        }

        inline fn takeNode(self: *Self, comptime index: c_int) AskGeneric!void {
            self.list.nodes[index] = switch (layout.nodeArgument(self.isolate, self.info, index)) {
                .slot => |slot| @constCast(try nodeOfSlot(slot)),
                // A String, a number, a boolean, or a value that is the generic callback's to convert.
                .other => null,
                .none => return error.AskGeneric,
            };
            if (self.list.nodes[index] == null) self.list.texts += 1;
        }

        inline fn ofTexts(self: *Self, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!*const List {
            const count = layout.argumentCount(info);
            if (count == 0) return error.AskGeneric;
            self.* = .{ .list = .{ .first = try textToWrite(isolate, info, 0, 0), .count = @intCast(count), .text_at = &textAt }, .isolate = isolate, .info = info };
            return &self.list;
        }

        /// `List.text_at`.
        fn textAt(list: *const List, index: u8) ?*dom.CallText {
            const self: *const Self = @alignCast(@fieldParentPtr("list", list));
            return textToWrite(self.isolate, self.info, index, 0) catch null;
        }
    };
}

/// Argument `index`, of type `optional boolean`: null where the call has none, or undefined (WebIDL 3.7.6: an optional
/// argument that is undefined is a missing one).
inline fn optionalBoolean(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!?bool {
    if (layout.argumentCount(info) <= index) return null;
    if (layout.booleanArgument(isolate, info, index)) |given| return given;
    return if (layout.nullishArgument(isolate, info, index) == .undefined) null else error.AskGeneric;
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
