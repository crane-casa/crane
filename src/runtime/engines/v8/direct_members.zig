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
//!     fn (state: *const State, list: *dom.CallObjects) T        ... or a list of platform objects (`tryAnswerObjects`)
//!     fn (target: anytype, type: *dom.CallText, callback: runtime.BorrowedCallbackInterface, options: *const Dictionary) T
//!                                                               addEventListener, removeEventListener (`answerListener`), whose
//!                                                               target is a *NodeBase or a dom.WithState(EventTarget.State)
//!     fn (target: *runtime.Instance, own: ?*const EventTarget.State, event: dom.WithState(Event.State), script: anytype) AskGeneric!bool
//!                                                               dispatchEvent, which runs script (`answerDispatch`)
//!     fn (object: dom.ToWrite(State), given: anytype, script: anytype) AskGeneric!void
//!                                                               abort(reason), which is given any value and runs script (`answerGiven`)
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
//! argument that needs a conversion, `error.AskGeneric` - has it answer false with nothing done, and the caller runs today's
//! callback from its first step. So every other TypeError and realm is made by the same code as before.
//!
//! An object with no wrapper yet is given one (lane sel667 round 6, GitHub #689): `document.querySelector('.menu')` is most
//! often asked once, of an element script has not seen, and a query run again to answer the same is the dearest read there
//! is. Its wrapper is a copy of its realm's prepared object, made with no bracket around it (`wrapPlainly`, GitHub #650),
//! or the generic callback's own conversion's, which takes any object (binding_plumbing.returnNewWrapper). Like a string's,
//! that step is the last thing the call does - and the callback leaves with a jump to it (`Left`, `returnNewWrapper`), as it
//! does for the generic callback: a call it came back from would cost every read, of a node that has its wrapper too, the
//! frame to come back to, thirteen instructions of `node.nextSibling` (lane node650).
//!
//! A member that MAKES a node (`document.createElement('div')`, and `node.cloneNode(true)` and `document.importNode(content,
//! true)`; lane ins653, GitHub #758) is direct too, by its type:
//!
//!     fn (node: *const NodeBase, tag: dom.CallText.HtmlTag) AskGeneric!*NodeBase
//!     fn (node: *const NodeBase, name: dom.CallText.ElementPlace) AskGeneric!*NodeBase   of a namespace and a name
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
//! A member that makes an object of another kind, from nothing or from a text - `document.createRange()`, `matchMedia(query)` -
//! is direct in the same way:
//!
//!     fn (node: *const NodeBase) AskGeneric!*runtime.Instance
//!     fn (node: *const NodeBase, text: *dom.CallText) AskGeneric!*NodeBase
//!     fn (node: *const NodeBase, namespace: dom.element_name.Namespace, text: *dom.CallText) AskGeneric!*NodeBase
//!     fn (window: *const runtime.Instance, text: *dom.CallText) AskGeneric!*runtime.Instance
//!     fn (node: *const NodeBase, other: *NodeBase, number: ?u32, filter: dom.Omitted) AskGeneric!*runtime.Instance
//!
//! and, of five arguments, `document.evaluate()`: a member has a parameter for each argument, and dom.Omitted for one that it does not
//! take.
//!
//! A CONSTRUCTOR with one string argument - `new Event('x')` - is direct when codegen's list names its interface:
//!
//!     fn (realm: runtime.Context, text: dom.CallText) AskGeneric!*runtime.Instance
//!
//! `direct_constructor`, whose answer is the object it made or `error.AskGeneric` with nothing made. V8 has made the
//! object script gets, and that object's map says whose realm it is (`tryConstruct`).
//!
//! One whose steps make an object and write it, no more, as codegen's other list says - `new XMLSerializer()`, `new DOMRect(0, 0,
//! w, h)`, `new StaticRange(init)` - is the interface's own `call_constructor`, called here when each argument given is a string,
//! an integer or an options object that is plain data (`constructPlainly`).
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
//! So is an observer that is given an element (`observer.observe(target)`; lane bst598, GitHub #968): it is a writer of its own
//! object, `dom.ToWrite(State)`, and of what it says of the element.
//!
//! An operation that takes any number of arguments - `parent.append(...)`, `classList.add(...)` - is direct for the call a
//! page makes most, with one, and says so by nothing: that its last parameter is a list is read of the generic function
//! (`Arguments`), so an impl cannot forget the count: it is handed a list of up to eight (dom/call_lists.zig).
//!
//! An object that is no node is given to its writer as its State, `*State`, or with it (dom.ToWrite). One that only goes to another node is a writer too:
//! `walker.nextNode()` (lane sel667, GitHub #785) lets go of the node it was at where something else holds that, and else leaves
//! the step to the generic callback.
//!
//! A [SameObject] attribute whose object is made is one more read of that kind (`answerKept`): codegen writes its
//! getter's first step - "the owner keeps this child" - as a function of its own, `kept_<attribute>`, and the child's
//! wrapper is the call's result when it is tied to this owner already. Where a field of each wrapper ties the two, the read
//! that makes the object is one too (`answerFirst`).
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
const hot = invariant.hot;
const hot_union = invariant.hot_union;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const protocol_agents = @import("protocol_agents.zig");
const protocol_realms = @import("protocol_realms.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const wrapper_cache = @import("wrapper_cache.zig");
const node_wrappers = @import("node_wrappers.zig");
const string_caches = @import("string_caches.zig");
const binding_plumbing = @import("binding_plumbing.zig");
const world_members = @import("world_members.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const plain_object_wrap = @import("plain_object_wrap.zig");
const young_objects = @import("young_objects.zig");
const observable_array = @import("observable_array.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");
const webidl_conversions = @import("webidl_conversions.zig");
const stateless_objects = @import("stateless_objects.zig");
const number_objects = @import("number_objects.zig");
const context_manager = @import("context_manager.zig");
const conversions = @import("conversions.zig");
const interface = @import("interface.zig");
const support = @import("protocol_support.zig");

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
/// U+00FF), which an ASCII text has nothing for: another is the generic callback's. (The engine does the step itself for a String it writes.)
pub fn ofArgument(comptime read: anytype, comptime Argument: type) if (Argument == []const u8 and !writesUtf8(read)) @TypeOf(Ascii(read).ask) else @TypeOf(read) {
    return if (Argument == []const u8 and !writesUtf8(read)) Ascii(read).ask else read;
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
/// (A result that writes itself is written in characters, as a ByteString's are.)
pub fn ofResult(comptime read: anytype, comptime bytes: bool) if (bytes and !takesCharacters(read)) @TypeOf(Bytes(read).ask) else @TypeOf(read) {
    return if (bytes and !takesCharacters(read)) Bytes(read).ask else read;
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
    /// The same, of a member that another window may use (HTML 7.2.1.3.1 CrossOriginProperties: `parent`, `length`), whose uses a
    /// Browser may watch (protocol_realms.reportWindowAccess). The script that asks may be another window's, so a Browser that
    /// watches has the generic callback say who asked.
    own_unwatched_global,

    pub fn isGlobal(self: Receiver) bool {
        return self == .own_global or self == .own_unwatched_global;
    }
};

/// What is left of a call its direct member answered, in one word: nothing, or - any other value - the wrapper of the object at
/// that address, which has none yet.
pub const Left = enum(usize) {
    nothing = 0,
    _,

    inline fn wrapperOf(instance: *runtime.Instance) Left {
        return @fromBackingInt(@intCast(@intFromPtr(instance)));
    }
};

/// The rest of a member's callback: its generic steps, from the first.
pub const Rest = fn (info: *const ffi.FunctionCallbackInfo) callconv(.c) void;

/// Answer the call `info` is with `read`, `Interface`'s direct member, and end it: with nothing more, or with a jump to what is
/// left (the module's comment). `rest` has had nothing done of it.
pub fn answer(comptime Interface: type, comptime checked: Receiver, comptime read: anytype, info: *const ffi.FunctionCallbackInfo, comptime rest: Rest) callconv(hot) void {
    // (An isolated world's call that makes an object is the generic callback's: its wrapper is a record of that world.)
    if (comptime makesElement(@TypeOf(read))) return tryAnswerMade(Interface, checked, read, info) catch rest(info);
    if (comptime makesNode(@TypeOf(read))) return tryAnswerAfter(Interface, checked, read, info) catch rest(info);
    if (comptime makesNameless(Interface, @TypeOf(read))) return tryAnswerNameless(Interface, checked, read, info) catch rest(info);
    if (comptime makes(@TypeOf(read))) return tryAnswerNew(Interface, checked, read, info) catch rest(info);
    if (comptime answersObjects(read)) return tryAnswerObjects(Interface, checked, read, info) catch rest(info);
    const left = tryAnswer(Interface, checked, read, info) catch |why| switch (why) {
        error.AskGeneric => return rest(info),
        // An isolated world's call of the page's own Location and global is the generic callback's.
        error.Elsewhere => return if (comptime checked == .own_location or checked.isGlobal() or isScripts(Payload(read))) rest(info) else world_members.Member(Interface, checked, read, rest).call(info),
    };
    if (left == .nothing) return;
    return returnNewWrapper(info, @ptrFromInt(@backingInt(left)), &rest);
}

/// The end of a call that answered with `instance`, which has no wrapper yet: the wrapper, or - with no memory for it - the
/// generic callback, which throws what it throws.
noinline fn returnNewWrapper(info: *const ffi.FunctionCallbackInfo, instance: *runtime.Instance, rest: *const Rest) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    if (!giveNewWrapper(isolate, info, instance)) return rest(info);
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// `instance`, which has no wrapper yet, as the call's return value, with one. False, with nothing set, when there is no memory
/// for it.
inline fn giveNewWrapper(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, instance: *runtime.Instance) bool {
    const wrapper = wrapPlainly(isolate, instance) orelse return binding_plumbing.returnNewWrapper(info, instance);
    invariant.assert(layout.returnNodeWrapper(info, wrapper), @src());
    return true;
}

/// Give `instance`, an object with no wrapper yet that a main-world read met, the one that is a copy of its realm's prepared
/// object, BORROWED. Null, with nothing done, when its wrap is more than a copy or something is owed at a binding's return: the
/// generic conversion's then.
inline fn wrapPlainly(isolate: *ffi.Isolate, instance: *runtime.Instance) ?*ffi.Object {
    return if (dom_algorithm.owesAtReturn(isolate)) null else copyOfPrepared(isolate, instance);
}

inline fn copyOfPrepared(isolate: *ffi.Isolate, instance: *runtime.Instance) ?*ffi.Object {
    return if (instance.vtable.counted != null) plain_node_wrap.wrap(isolate, instance, .in_a_callback) else plain_object_wrap.wrap(isolate, instance);
}

/// `giveNewWrapper` for a call that has more to do, and `wrapPlainly` for an indexed read, each out of line: the call that meets
/// an object that has its wrapper is the one to be small.
const out_of_line = struct {
    noinline fn give(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, instance: *runtime.Instance) bool {
        return giveNewWrapper(isolate, info, instance);
    }

    noinline fn wrap(isolate: *ffi.Isolate, instance: *runtime.Instance) bool {
        return wrapPlainly(isolate, instance) != null;
    }
};

/// Give `node`, which has no wrapper in the main world, the one its getter would, or say that the generic callback has to. A collection
/// may run in it, so a wrapper that nothing holds yet may go.
pub fn giveWrapper(isolate: *ffi.Isolate, node: *const NodeBase) bool {
    return out_of_line.wrap(isolate, node.registeredInstance() orelse return false);
}

/// Whether a direct member makes the object it answers, and is given no tag: its result is one it may write, and never null, of a
/// receiver it only reads. (One that writes its receiver answers with a node it was given.)
fn makes(comptime Read: type) bool {
    const function = @typeInfo(Read).@"fn";
    const Of = function.param_types[0].?;
    if (Of != *const NodeBase and Of != *const runtime.Instance) return false;
    return switch (@typeInfo(function.return_type.?)) {
        .error_union => |failable| failable.payload == *NodeBase or failable.payload == *runtime.Instance or isOfNumbers(failable.payload),
        else => false,
    };
}

/// Whether a maker's answer is the numbers that the object it makes is, and not the object (number_objects.zig; dom.NewRect).
fn isOfNumbers(comptime Answer: type) bool {
    // hasdecl: a type of src/dom's own, whose mark is pub (dom.client_rects.NewRect)
    return @typeInfo(Answer) == .@"struct" and @hasDecl(Answer, "object_of_numbers");
}

/// Answer the call `info` is, of an operation of `Interface` that makes an object, with `make`: from nothing, from a text, from a node
/// and a number that may be missing, from a text and a node (`madeFrom`).
///
/// The optional arguments are the generic callback's, whatever they are: their conversion can run script. So is an object of
/// another realm than the function's, and one of a realm that has ended or is detached. `make` runs no script and starts no
/// collection; the wrapper's own allocation may, with the object whole and nothing else of the call in use.
inline fn tryAnswerNew(comptime Interface: type, comptime checked: Receiver, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    const takes = @typeInfo(@TypeOf(make)).@"fn".param_types;
    // A mixin's member that is asked of a node, in the one interface of it that is none (XPathEvaluator).
    if (comptime takes[0].? == *const NodeBase and runtime.lifetime.countedOf(Interface.State) == null) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const given = layout.argumentCount(info);
    const needed = comptime required(takes);
    if (given < needed or given > takes.len - 1) return error.AskGeneric;
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const receiver = if (comptime takes[0].? == *const NodeBase)
        try nodeReceiver(Interface, checked, isolate, info)
    else
        partOf(takes[0].?, try objectReceiver(Interface, checked, isolate, info, checked != .own_global));
    const realm = (if (comptime takes[0].? == *const NodeBase) receiver.instance() else receiver).ctx;
    // (A realm that has ended, or is detached, has no open table.)
    if (!plain_node_wrap.isOpen(isolate, realm)) return error.AskGeneric;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const made = try switch (comptime takes.len) {
        1 => make(receiver),
        2 => make(receiver, try madeFrom(takes[1].?, isolate, info, 0)),
        3 => make(receiver, try madeFrom(takes[1].?, isolate, info, 0), try madeFrom(takes[2].?, isolate, info, 1)),
        4 => make(receiver, try madeFrom(takes[1].?, isolate, info, 0), try madeFrom(takes[2].?, isolate, info, 1), try madeFrom(takes[3].?, isolate, info, 2)),
        6 => make(receiver, try madeFrom(takes[1].?, isolate, info, 0), try madeFrom(takes[2].?, isolate, info, 1), try madeFrom(takes[3].?, isolate, info, 2), try madeFrom(takes[4].?, isolate, info, 3), try madeFrom(takes[5].?, isolate, info, 4)),
        else => @compileError("a maker takes none, one, two, three or five arguments"),
    };
    if (comptime isOfNumbers(@TypeOf(made))) {
        // The realm's first is the generic callback's, with an instance: it leaves what the next ones are copies of.
        if (!number_objects.give(@field(@import("interfaces"), @TypeOf(made).object_of_numbers), isolate, info, realm, &made.numbers())) return error.AskGeneric;
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return teardown.returnToScript();
    }
    const instance = if (comptime @TypeOf(made) == *NodeBase) made.instance() else made;
    // Its interface's first wrapper in this realm takes the long way, as the first of any object's does.
    if (copyOfPrepared(isolate, instance)) |wrapper| {
        invariant.assert(layout.returnNodeWrapper(info, wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, instance)) {
        if (comptime @TypeOf(made) == *NodeBase) dom.node_creation.destroyUninserted(instance) else instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(instance));
        return error.AskGeneric;
    }
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

/// Whether a direct member of `Interface` makes a node that has no name, for nothing or from a text: a document's text, comment or
/// fragment.
fn makesNameless(comptime Interface: type, comptime Read: type) bool {
    if (!std.mem.eql(u8, Interface.Meta.name, "Document") or !makes(Read)) return false;
    const function = @typeInfo(Read).@"fn";
    if (@typeInfo(function.return_type.?).error_union.payload != *NodeBase) return false;
    return function.param_types.len == 1 or function.param_types.len == 2 and function.param_types[1].? == *dom.CallText;
}

/// `tryAnswerNew` for such a node: what the frame of the call says of the document, its realm and that one's table is found as it is for
/// an element (`tryAnswerMade`), beside which a page makes most of its texts. Its maker counts it as one that is as young as its wrapper (GitHub
/// #837), as an element's does.
inline fn tryAnswerNameless(comptime Interface: type, comptime checked: Receiver, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    const takes = @typeInfo(@TypeOf(make)).@"fn".param_types;
    const isolate = layout.isolateOf(info);
    if (layout.argumentCount(info) != takes.len - 1) return error.AskGeneric;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return error.AskGeneric;
    const teardown = storage.deferred_teardown orelse return error.AskGeneric;
    const last = storage.last_call orelse firstCall(isolate, storage) orelse return error.AskGeneric;
    const made = &last.made;
    if (made.receiver != layout.receiverAddress(info) or made.context != layout.contextAddress(info)) {
        if (!learnMaker(Interface, checked, isolate, info, made)) return error.AskGeneric;
    } else if (comptime checks) auditMaker(Interface, checked, isolate, info, made);
    // Both stand for the call, whatever a String that is read makes `made` forget.
    const receiver = makerOf(made);
    const table = tableOf(made);
    // [ruling lean1-5], as `nodeOfSlot` asks it.
    if (!receiver.ownerIsAddress()) return error.AskGeneric;
    const node = try if (comptime takes.len == 1) make(receiver) else make(receiver, try madeFrom(takes[1].?, isolate, info, 0));
    const instance = node.instance();
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(table, isolate, node, instance, .in_a_callback) != null) {
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, instance)) {
        dom.node_creation.destroyUninserted(instance);
        return error.AskGeneric;
    }
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

/// Answer the call `info` is, of a static operation whose argument is a sequence of objects that implement `Item`, with `make`
/// (AbortSignal.direct_static_any): the object it makes of a few of them, given each with its State, in the realm the call runs in. The argument is an Array that
/// iterates by default and holds main-world wrappers: nothing runs in reading it, no handle is made, and it keeps each of them for the
/// length of the call - it is the calling frame's, and `make` runs no script. False, with nothing made, for any other.
pub inline fn answerOfList(comptime Item: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryOfList(Item, make, info) catch return false;
    return true;
}

fn tryOfList(comptime Item: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // A test gives every such call to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const realm = &(context_manager.callRealm(info) orelse return error.AskGeneric).runtime_ctx;
    // (A realm that has ended, or is detached, has no open table; an isolated world's has none.)
    if (!plain_node_wrap.isOpen(isolate, realm)) return error.AskGeneric;
    var items: [dom.call_lists.most]layout.Tagged = undefined;
    const count = ffi.v8_FunctionCallbackInfo_ArgumentItems(info, 0, &items, items.len);
    if (count < 0) return error.AskGeneric;
    var objects: [dom.call_lists.most]dom.WithState(Item.State) = undefined;
    for (items[0..@intCast(count)], objects[0..@intCast(count)]) |item, *object| switch (layout.wrappedValue(isolate, item)) {
        .object => |link| {
            const linked = try mainWorldsObject(Item, link);
            object.* = .{ .instance = linked.instance, .state = linked.state };
        },
        .node, .none => return error.AskGeneric,
    };
    const made = try make(realm, objects[0..@intCast(count)]);
    // Its interface's first wrapper in this realm takes the long way, as the first of any object's does.
    if (copyOfPrepared(isolate, made)) |wrapper| {
        invariant.assert(layout.returnNodeWrapper(info, wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, made)) {
        made.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(made));
        return error.AskGeneric;
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "sequence_array_fast_reads");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

/// How many arguments a maker's call has to have.
fn required(comptime takes: []const ?type) c_int {
    comptime {
        var count: c_int = 0;
        for (takes[1..]) |Takes| if (Takes.? == *dom.CallText or Takes.? == *NodeBase or Takes.? == dom.element_name.Namespace) {
            count += 1;
        };
        return count;
    }
}

/// Argument `index` of a maker's call as its parameter takes it. One that script would have to convert, or that the member does not
/// take, is the generic callback's.
inline fn madeFrom(comptime Takes: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!Takes {
    if (comptime Takes == dom.element_name.Namespace) return namespaceArgument(isolate, info, index);
    // (dom.NumberOr)
    if (comptime @typeInfo(Takes) == .@"enum" and Takes != dom.Omitted) return if (try optionalNumber(isolate, info, index)) |given| @fromBackingInt(given) else .given_none;
    return switch (Takes) {
        *dom.CallText => string_caches.textArgument(isolate, info, index) orelse error.AskGeneric,
        *NodeBase => nodeToWrite(isolate, info, index),
        // Left out, or null or undefined in its place.
        dom.Omitted => if (layout.nullishArgument(isolate, info, index) == .other) error.AskGeneric else .omitted,
        else => @compileError("a maker takes no " ++ @typeName(Takes)),
    };
}

/// Argument `index` of the call `info` is, a `DOMString?` that names a namespace, by which it is: null, which undefined is for such a type, and
/// the empty string (DOM 1.4 "validate and extract" step 1) are none. One of a page's own is the generic callback's. Nothing is kept of its
/// text, so the text that is read next may stand in its place.
inline fn namespaceArgument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!dom.element_name.Namespace {
    if (layout.nullishArgument(isolate, info, index) != .other) return .none;
    const text = string_caches.textArgument(isolate, info, index) orelse return error.AskGeneric;
    if (text.len == 0) return .none;
    const namespace = dom.element_name.namespaceOf(text.bytes());
    return if (namespace == .other) error.AskGeneric else namespace;
}

/// Whether a direct member makes the node it answers: it is given a tag, or the place of a name in its namespace.
pub fn makesElement(comptime Read: type) bool {
    const function = @typeInfo(Read).@"fn";
    return function.param_types.len == 2 and (function.param_types[1].? == dom.CallText.HtmlTag or function.param_types[1].? == dom.CallText.ElementPlace);
}

/// Whether a direct member makes the node it answers after another: one that `makes`, given a boolean last, whether what is
/// below the node goes with it.
fn makesNode(comptime Read: type) bool {
    const takes = @typeInfo(Read).@"fn".param_types;
    return makes(Read) and takes[takes.len - 1].? == bool;
}

/// Answer the call `info` is, of an operation of `Interface` that makes a node after another, its object or its argument, with
/// `make`.
///
/// Another argument than a node and a boolean is the generic callback's, whatever it is: its conversion can run script. So is a
/// node of another realm than the function's, and one of a realm that has ended or is detached (its table is closed). None of
/// that is made any different by `make`, which runs no script and starts no collection; the wrapper's own allocation may, with
/// the node whole and held. What is owed at the agent's safe point the call pays when its answer is set.
inline fn tryAnswerAfter(comptime Interface: type, comptime checked: Receiver, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    const isolate = layout.isolateOf(info);
    // A test gives every copy to the generic callback, to compare with what that makes.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const receiver = try nodeReceiver(Interface, checked, isolate, info);
    const realm = receiver.instance().ctx;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const table = plain_node_wrap.openTable(isolate, realm) orelse return error.AskGeneric;
    const copies_receiver = comptime @typeInfo(@TypeOf(make)).@"fn".param_types.len == 2;
    // A copy is of its document's realm. A node that was moved into the document of a frame is of the realm that made it, and its
    // copy is not: the generic callback makes that a wrapper in the frame's realm, as it does for each node below it.
    if (comptime copies_receiver) {
        if (!receiver.documentIsLive()) return error.AskGeneric;
        if ((receiver.documentInstance() orelse return error.AskGeneric).ctx != realm) return error.AskGeneric;
    }
    const node = try if (comptime copies_receiver)
        make(receiver, try optionalBoolean(isolate, info, 0) orelse false)
    else
        make(receiver, try nodeToWrite(isolate, info, 0), try optionalBoolean(isolate, info, 1) orelse false);
    if (comptime checks) invariant.assert(node.instance().ctx == realm, @src());
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(table, isolate, node, node.instance(), .in_a_callback) != null) {
        // A copy is counted when it is made as one that may live long; this one is as young as its wrapper (GitHub #837, plain_node_wrap.wrap).
        dom.instance_bridge.youngFromHere(node.instance());
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, node.instance())) {
        dom.node_creation.destroyUninserted(node.instance());
        return error.AskGeneric;
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_makes");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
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
inline fn tryAnswerMade(comptime Interface: type, comptime checked: Receiver, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    comptime std.debug.assert(std.mem.eql(u8, Interface.Meta.name, "Document"));
    const Name = @typeInfo(@TypeOf(make)).@"fn".param_types[1].?;
    const isolate = layout.isolateOf(info);
    const given = layout.argumentCount(info);
    if (comptime Name == dom.CallText.HtmlTag) {
        if (given != 1) return error.AskGeneric;
        // The options that are not there are often passed: `createElementNS(space, name, is ? { is } : undefined)`.
    } else if (given != 2 and (given != 3 or layout.nullishArgument(isolate, info, 2) != .undefined)) return error.AskGeneric;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return error.AskGeneric;
    const teardown = storage.deferred_teardown orelse return error.AskGeneric;
    const last = storage.last_call orelse firstCall(isolate, storage) orelse return error.AskGeneric;
    const made = &last.made;
    if (made.receiver != layout.receiverAddress(info) or made.context != layout.contextAddress(info)) {
        if (!learnMaker(Interface, checked, isolate, info, made)) return error.AskGeneric;
    } else if (comptime checks) auditMaker(Interface, checked, isolate, info, made);
    if (comptime Name == dom.CallText.HtmlTag) {
        if (made.name != layout.argumentAddress(info, 0)) {
            if (!learnTag(isolate, info, made)) return tryConstructElement(isolate, info, made, teardown);
        } else if (comptime checks) invariant.assert(made.tag == @backingInt(dom.prepared_elements.tagOf(string_caches.textArgument(isolate, info, 0).?).?), @src());
    } else if (last.named.name != layout.argumentAddress(info, 1) or last.named.space != layout.argumentAddress(info, 0)) {
        if (!learnPlace(isolate, info, last)) return error.AskGeneric;
    } else if (comptime checks) invariant.assert(last.named.place == @backingInt(placeOfArguments(isolate, info).?), @src());
    const receiver = makerOf(made);
    // [ruling lean1-5], as `nodeOfSlot` asks it.
    if (!receiver.ownerIsAddress()) return error.AskGeneric;
    const node = try if (comptime Name == dom.CallText.HtmlTag) make(receiver, @fromBackingInt(@as(u8, @truncate(made.tag)))) else make(receiver, @fromBackingInt(@as(u16, @truncate(last.named.place))));
    return answerNewNode(isolate, info, made, teardown, node);
}

/// Answer the call with `node`, a new one of `made`'s receiver that has no wrapper yet.
inline fn answerNewNode(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *const Made, teardown: *runtime.gc.DeferredTeardown, node: *NodeBase) AskGeneric!void {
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

/// `document.createElement(name)` for the name of a custom element that the document has made one of (GitHub #951): a class that a
/// script wrote runs, and what it made is the call's. Out of line: `tryAnswerMade` is every element's. And for a name of the page's own that
/// nobody has defined (GitHub #1104), whose element is made as any other's is.
///
/// Once the class has run nothing is the generic callback's to do again, so all that can say no is asked before. The class's
/// call is a DOM algorithm's on the agent's stack, and a [CEReactions] member's, whose reactions run before the element is
/// answered (HTML 4.13.6). Its wrapper is a local of this callback's own handle scope, V8's, from the class's return on.
noinline fn tryConstructElement(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *const Made, teardown: *runtime.gc.DeferredTeardown) AskGeneric!void {
    const name = string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric;
    // Forgotten when that read a String for the first time and it collected (`learnTag`).
    if (made.receiver == 0) return error.AskGeneric;
    const document = makerOf(made);
    // [ruling lean1-5], as `nodeOfSlot` asks it.
    if (!document.ownerIsAddress()) return error.AskGeneric;
    if (dom.prepared_elements.makeNamed(document, name)) |node| return answerNewNode(isolate, info, made, teardown, node);
    const definition = dom.prepared_elements.definitionNamed(document, name) orelse return error.AskGeneric;
    const instance = document.instance();
    const context: *ffi.Context = @ptrCast(@alignCast(instance.ctx.engine_ctx orelse return error.AskGeneric));

    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    const constructed = constructed: {
        const scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(scope);
        break :constructed dom.custom_elements.construct(@constCast(document), definition);
    };
    const element = constructed catch |err| return failed(isolate, context, err);
    const node = dom.node_base.ofState(element.state);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_makes");
    if (layout.returnNodeWrapper(info, &node.wrapper)) return;
    // The element that a class that failed leaves, which nobody has seen.
    if (binding_plumbing.returnNewWrapper(info, element)) return;
    dom.node_creation.destroyUninserted(element);
    failed(isolate, context, error.OutOfMemory);
}

/// The exception of a `document.createElement()` that failed with `err`, in the function's realm, as the generic callback throws it.
fn failed(isolate: *ffi.Isolate, context: *ffi.Context, err: anyerror) void {
    interface.throwMemberErrorFor(isolate, context, err, .{ .kind = .operation, .interface_name = "Document", .member_name = "createElement" });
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
noinline fn learnMaker(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *Made) bool {
    protocol_agents.countReadPath(isolate, "maker_lookups");
    made.receiver = 0;
    const node = nodeReceiver(Interface, checked, isolate, info) catch return false;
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
    made.name = ffi.LastCall.no_object;
    const text = string_caches.textArgument(isolate, info, 0) orelse return false;
    const tag = dom.prepared_elements.tagOf(text) orelse return false;
    sayAgain(info, made, receiver);
    made.tag = @backingInt(tag);
    made.name = layout.argumentAddress(info, 0);
    return true;
}

/// What `made` said of the call's receiver and context before a String of it was read, `before`, if that made it forget.
inline fn sayAgain(info: *const ffi.FunctionCallbackInfo, made: *Made, before: Made) void {
    if (made.receiver != 0) return;
    made.node = before.node;
    made.table = before.table;
    made.context = layout.contextAddress(info);
    made.receiver = layout.receiverAddress(info);
}

/// `last` says from here which name the namespace and the name the call `info` passes are, as `learnTag`; false for one that is none.
noinline fn learnPlace(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, last: *ffi.LastCall) bool {
    protocol_agents.countReadPath(isolate, "maker_lookups");
    const before = last.made;
    last.named = .{};
    const place = placeOfArguments(isolate, info) orelse return false;
    sayAgain(info, &last.made, before);
    last.named = .{ .space = layout.argumentAddress(info, 0), .name = layout.argumentAddress(info, 1), .place = @backingInt(place) };
    return true;
}

fn placeOfArguments(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) ?dom.prepared_elements.Place {
    const space = string_caches.textArgument(isolate, info, 0) orelse return null;
    // Two texts that are read, and not found, would stand in one place: the namespace's is copied by what it is.
    const namespace = dom.prepared_elements.namespaceOf(space) orelse return null;
    return dom.prepared_elements.placeOf(namespace, string_caches.textArgument(isolate, info, 1) orelse return null);
}

/// Debug builds: what `made` says of the call `info` is what asking says.
fn auditMaker(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, made: *const Made) void {
    const node = nodeReceiver(Interface, checked, isolate, info) catch invariant.fail(@src(), "a maker's receiver is no node any more");
    invariant.assert(node == makerOf(made) and plain_node_wrap.openTable(isolate, node.instance().ctx) == tableOf(made), @src());
    invariant.assert(layout.runsInContext(info, @ptrCast(@alignCast(node.instance().ctx.engine_ctx.?))), @src());
}

/// Answer the construct call `info` is, of `Interface`'s constructor, with `make`, its impl's `direct_constructor`. False
/// with nothing done when it cannot.
pub inline fn construct(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryConstruct(Interface, make, info) catch return false;
    return true;
}

/// One string argument, or an options object beside it, a construct call, and an object of the map a realm's prepared
/// object has: then the realm is that one, the call is the main world's, and NewTarget is the interface object itself -
/// nothing the constructor's steps ask can be different (plain_object_wrap.zig `Constructor`). What makes nothing different
/// is asked last: with something owed at a binding's return the generic callback answers, and pays it.
///
/// Or one callback function, a callable, which is lent from the call's frame as a listener is (`answerListener`): the object
/// makes the one hold it keeps. Or two optional strings, of which the call has none, the first or both (`new DOMException('m',
/// 'AbortError')`; GitHub #928).
inline fn tryConstruct(comptime Interface: type, comptime make: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const takes = comptime @typeInfo(@TypeOf(make)).@"fn".param_types;
    const takes_callback = comptime takes[1].? == runtime.BorrowedCallbackFunction;
    const takes_texts = comptime takes[1].? == ?*const dom.CallText;
    const takes_options = comptime takes.len == 3 and !takes_texts;
    const isolate = layout.isolateOf(info);
    const given = layout.argumentCount(info);
    if (comptime takes_texts) {
        if (given > 2) return error.AskGeneric;
    } else if (given != 1 and !(takes_options and given == 2)) return error.AskGeneric;
    const object = layout.constructed(info) orelse return error.AskGeneric;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return error.AskGeneric;
    const known = storage.constructors.find(&Interface.vtable, object) orelse return error.AskGeneric;
    // A node's pays what is owed at its own return (`giveConstructedNode`).
    const is_node = comptime Interface.vtable.counted != null;
    if (comptime !is_node) if (dom_algorithm.owesAtReturn(isolate)) return error.AskGeneric;
    const instance = if (comptime takes_callback)
        try makeCalling(make, info, known.realm)
    else if (comptime takes_texts)
        try makeOfTexts(make, isolate, info, known.realm)
    else if (comptime !takes_options)
        try make(known.realm, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric)
    else if (given == 1)
        try make(known.realm, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric, null)
    else
        try makeWith(make, isolate, info, known.realm);
    if (comptime is_node) return if (giveConstructedNode(info, known, instance)) {} else error.AskGeneric;
    plain_object_wrap.takeReceiver(isolate, info, known, instance) catch {
        runtime.gc.releaseFailedConstruction(instance);
        return error.AskGeneric;
    };
    if (comptime interface.instancesHaveAStack(Interface)) @import("exception_stacks.zig").keep(info, instance);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// `make` with the texts of the call's two arguments, null for one that is not given or undefined, which is an optional argument's not
/// given (WebIDL 3.6, "convert ECMAScript arguments").
inline fn makeOfTexts(comptime make: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context) AskGeneric!*runtime.Instance {
    const first = try optionalText(isolate, info, 0);
    const second = try optionalText(isolate, info, 1);
    // (One took the other's place in the table: `ask`.)
    if (first != null and first == second and layout.heapObjectArgument(info, 0).? != layout.heapObjectArgument(info, 1).?) return error.AskGeneric;
    return make(realm, first, second);
}

inline fn optionalText(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!?*const dom.CallText {
    switch (layout.nullishArgument(isolate, info, index)) {
        .missing, .undefined => return null,
        .null, .other => return string_caches.textArgument(isolate, info, index) orelse error.AskGeneric,
    }
}

/// `make` with the callback function that is the call's first argument.
inline fn makeCalling(comptime make: anytype, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context) AskGeneric!*runtime.Instance {
    if (!ffi.v8_FunctionCallbackInfo_ArgumentIsCallable(info, 0)) return error.AskGeneric;
    var word: usize = undefined;
    // Past the call the word names nothing (interface.endBorrowedCallback).
    defer if (comptime checks) {
        word = 0;
    };
    return make(realm, .{ .function = .{ .handle = .{ .ptr = @ptrCast(layout.argumentHandle(info, 0, &word)) } }, .owner = .frame });
}

/// `make` with the options object that is the call's second argument: one whose members are known, all data, and convert for
/// certain with nothing of the page's run. Nobody can tell that it was read before the first argument, whose text lies in
/// a table that a collection empties: the read may collect.
noinline fn makeWith(comptime make: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context) AskGeneric!*runtime.Instance {
    const Init = @typeInfo(@typeInfo(@typeInfo(@TypeOf(make)).@"fn".param_types[2].?).optional.child).pointer.child;
    // What `init` lends is here.
    var reads: conversions.PlainReads(Init) = undefined;
    const init = conversions.plainDictionaryArgument(Init, info, 1, &reads) orelse return error.AskGeneric;
    return make(realm, string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric, &init);
}

/// Answer the call `info` is, of a member of the kept object of `node` that `this` is (held_objects.zig), with `read`, the direct
/// member its interface's view has. False with nothing done when the generic steps are to answer.
pub inline fn answerOfKept(comptime read: anytype, node: *const NodeBase, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const left = answerWith(read, node, isolate, info) catch return false;
    if (left == .nothing) return true;
    if (!out_of_line.give(isolate, info, @ptrFromInt(@backingInt(left)))) return false;
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// `write` for a member of the kept object of `node`, whose view `Interface` is.
pub inline fn writeOfKept(comptime Interface: type, comptime change: anytype, comptime arguments: Arguments, node: *const NodeBase, info: *const ffi.FunctionCallbackInfo) bool {
    if (!dom.node_steps.directWritesNow()) return false;
    if (comptime arguments == .any_number) if (layout.argumentCount(info) > dom.call_lists.most) return false;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return false;
    writeWith(Interface, change, arguments, @constCast(node), isolate, teardown, info) catch return false;
    return true;
}

/// Answer the construct call `info` is with `Interface`'s own `call_constructor`, when each argument it gives is a string where
/// a `DOMString` is taken, or one of ASCII where a `USVString` is among other things, a plain array of those where a sequence of them is, an integer where a
/// number is, or an options object that is plain data where a dictionary is (conversions.plainDictionaryArgument). The constructor's steps are ones codegen's list answers for
/// (src/webidl/codegen/direct_members.zig `plain_constructors`): they make the object and write it, so there is nothing here
/// that the bracket would have to end. False with nothing done for any other call, and where a step failed: the generic
/// callback runs them again, and throws.
pub inline fn constructPlainly(comptime Interface: type, info: *const ffi.FunctionCallbackInfo) bool {
    const is_node = comptime Interface.vtable.counted != null;
    const known = constructorCalled(is_node, &Interface.vtable, info) orelse return false;
    const Parameters = std.meta.ArgsTuple(@TypeOf(Interface.call_constructor));
    var arguments: Parameters = undefined;
    // What an options object lends is here.
    var reads: PlainArgumentReads(Parameters) = undefined;
    arguments[0] = known.realm;
    if (!plainArguments(Parameters, info, &arguments, &reads)) return false;
    const instance = @call(.auto, Interface.call_constructor, arguments) catch return false;
    if (comptime is_node) return giveConstructedNode(info, known, instance);
    // An edge to an object that is no node waits for the wrapper: the generic callback draws it, on an object of its own.
    if (known.cache.constructedWaits(instance)) {
        runtime.gc.releaseFailedConstruction(instance);
        return false;
    }
    return giveConstructed(info, known, instance);
}

/// The dictionary the parameter type `Argument` is, or null.
fn dictionaryParameter(comptime Argument: type) ?type {
    if (!conversions.argumentIsDictionary(Argument)) return null;
    return if (isOptional(Argument)) @FieldType(Argument, "value") else Argument;
}

fn isOptional(comptime Argument: type) bool {
    return @typeInfo(Argument) == .@"struct" and @hasField(Argument, "was_passed") and @hasField(Argument, "value");
}

/// Whether the parameter type `Value` is a union that has a `USVString` (argument_unions.zig names its members), or a nullable one, or one with such a union among
/// its members, as the body of a Response is.
fn takesText(comptime Value: type) bool {
    return switch (@typeInfo(Value)) {
        .optional => |nullable| takesText(nullable.child),
        .@"union" => |members| for (members.field_names, members.field_types) |name, Member| {
            if (std.mem.eql(u8, name, "usvstring") and Member == runtime.USVString or @typeInfo(Member) == .@"union" and takesText(Member)) break true;
        } else false,
        else => false,
    };
}

/// What `text` is as the parameter type `Value`, which `takesText`: of a String a union's member is the one of the strings (WebIDL 3.2.25 step 14).
fn ofText(comptime Value: type, text: []const u8) Value {
    if (comptime @typeInfo(Value) == .optional) return ofText(@typeInfo(Value).optional.child, text);
    const members = @typeInfo(Value).@"union";
    inline for (members.field_names, members.field_types) |name, Member| {
        if (comptime std.mem.eql(u8, name, "usvstring") and Member == runtime.USVString) return @unionInit(Value, name, text);
        if (comptime @typeInfo(Member) == .@"union" and takesText(Member)) return @unionInit(Value, name, ofText(Member, text));
    }
    comptime unreachable;
}

/// Room for what a constructor's dictionary parameters read: `Parameters` are its `call_constructor`'s.
fn PlainArgumentReads(comptime Parameters: type) type {
    var rooms: []const type = &.{};
    for (@typeInfo(Parameters).@"struct".field_types) |Argument| rooms = rooms ++ [_]type{if (dictionaryParameter(Argument)) |Init| conversions.PlainReads(Init) else void};
    return @Tuple(rooms);
}

/// The call's arguments, converted into `arguments` from its second on, each when it is plain. The dictionaries first: reading
/// one may collect, and a text lies in a table that a collection empties. Nobody can tell in which order plain data converts.
inline fn plainArguments(comptime Parameters: type, info: *const ffi.FunctionCallbackInfo, arguments: *Parameters, reads: *PlainArgumentReads(Parameters)) bool {
    const isolate = layout.isolateOf(info);
    const given = layout.argumentCount(info);
    // One more than it takes: ignored (WebIDL 3.7.1 step 1.6), but by the generic callback.
    if (given >= arguments.len) return false;
    inline for (.{ true, false }) |dictionaries| inline for (1..arguments.len) |at| {
        const Argument = @TypeOf(arguments[at]);
        const Init = comptime dictionaryParameter(Argument);
        if (comptime (Init != null) != dictionaries) continue;
        const optional = comptime isOptional(Argument);
        if (at > given or (comptime optional) and layout.nullishArgument(isolate, info, at - 1) == .undefined) {
            if (comptime !optional) return false;
            if (comptime optional) arguments[at] = Argument.notPassed();
        } else if (comptime Init) |Dictionary| {
            const init = conversions.plainDictionaryArgument(Dictionary, info, at - 1, &reads[at]) orelse return false;
            arguments[at] = if (comptime optional) .passed(init) else init;
        } else {
            const Value = if (optional) @FieldType(Argument, "value") else Argument;
            const value: Value = if (comptime Value == f64)
                @floatFromInt(layout.smiArgument(info, at - 1) orelse return false)
            else if (comptime Value == runtime.DOMString)
                .initInterned((string_caches.textArgument(isolate, info, at - 1) orelse return false).bytes())
            else if (comptime takesText(Value) or conversions.takesPairs(Value)) member: {
                // ASCII needs no conversion.
                if (comptime takesText(Value)) if (string_caches.textArgument(isolate, info, at - 1)) |text| break :member if (text.isAscii()) ofText(Value, text.bytes()) else return false;
                // Of an Object it is the one of the sequences, or the record (step 11), read in one go. The only argument: the pairs are lent
                // until the next such read, and reading them may collect, as a dictionary's read may.
                if (comptime !conversions.takesPairs(Value)) return false;
                comptime std.debug.assert(arguments.len == 2);
                break :member conversions.pairsArgument(Value, info, at - 1) orelse return false;
            } else if (comptime conversions.takesTexts(Value)) member: {
                // Lent as the pairs are, and read as they are: what else the constructor takes is in dictionaries, whose texts are in `reads`.
                comptime for (1..arguments.len) |other| if (other != at) std.debug.assert(dictionaryParameter(@TypeOf(arguments[other])) != null);
                break :member conversions.textsArgument(Value, info, at - 1) orelse return false;
            } else return false;
            arguments[at] = if (comptime optional) .passed(value) else value;
        }
    };
    return true;
}

/// The realm's constructor the construct call `info` is of, by the map of the object V8 made for it. Null for the generic
/// callback's: another NewTarget, an isolated world's object, no construct call, a realm's first - and, asked last, a call
/// whose return owes something, which that pays; one that makes a node pays it itself (`giveConstructedNode`).
noinline fn constructorCalled(comptime makes_node: bool, vtable: *const runtime.VTable, info: *const ffi.FunctionCallbackInfo) ?*const plain_object_wrap.Constructor {
    const isolate = layout.isolateOf(info);
    const object = layout.constructed(info) orelse return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const known = storage.constructors.find(vtable, object) orelse return null;
    if (comptime !makes_node) if (dom_algorithm.owesAtReturn(isolate)) return null;
    return known;
}

/// The object V8 made for the call is the wrapper of `instance`, which `known`'s realm just made: the last thing the call does.
/// False, and `instance` is gone, without memory for that.
noinline fn giveConstructed(info: *const ffi.FunctionCallbackInfo, known: *const plain_object_wrap.Constructor, instance: *runtime.Instance) bool {
    const isolate = layout.isolateOf(info);
    // A step that wrapped its object did more than write it.
    if (comptime checks) invariant.assert(instance.engineWord().* == null, @src());
    plain_object_wrap.takeReceiver(isolate, info, known, instance) catch {
        runtime.gc.releaseFailedConstruction(instance);
        return false;
    };
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// `giveConstructed` for a node: its wrapper's reference is its creator's, taken over. The binding's exit follows, as at the end
/// of any member that makes one (`tryAnswerMade`).
noinline fn giveConstructedNode(info: *const ffi.FunctionCallbackInfo, known: *const plain_object_wrap.Constructor, instance: *runtime.Instance) bool {
    const isolate = layout.isolateOf(info);
    if (!plain_node_wrap.takeReceiver(&known.cache.plain, isolate, info, dom.node_base.ofState(instance.state), instance)) {
        dom.node_creation.destroyUninserted(instance);
        return false;
    }
    // V8 frees it with the wrapper in its next young collection if script drops it (plain_node_wrap.wrap).
    dom.instance_bridge.youngFromHere(instance);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    if (teardownQueue(isolate)) |teardown| teardown.returnToScript();
    return true;
}

fn tryAnswer(comptime Interface: type, comptime checked: Receiver, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) Unanswered!Left {
    const isolate = layout.isolateOf(info);
    const function = @typeInfo(@TypeOf(read)).@"fn";
    const Of = function.param_types[0].?;
    // A node's wrapper names no object's record: given the State, the member would ask for the generic callback at every call.
    if (comptime (Interface.vtable.counted != null) != (Of == *const NodeBase)) @compileError("a direct member of " ++ Interface.Meta.name ++ ", or of a mixin of it, takes " ++ (if (Interface.vtable.counted != null) "the node" else "the State or the object") ++ ", not " ++ @typeName(Of));
    const receiver = if (comptime Of == *const NodeBase)
        try nodeReceiver(Interface, checked, isolate, info)
    else object: {
        const object = try objectReceiver(Interface, checked, isolate, info, returnsWrapper(function.return_type.?));
        // A value a script gave the object is an object of that script's world, and each world has its own of it.
        if (comptime isScripts(Payload(read))) if (protocol_worlds.realmMayHaveWorlds(object.instance.ctx)) return error.AskGeneric;
        break :object partOf(Of, object);
    };
    return answerWith(read, receiver, isolate, info);
}

/// The answer of `read`, whose object `receiver` is, to the call `info`.
fn answerWith(comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) AskGeneric!Left {
    const function = @typeInfo(@TypeOf(read)).@"fn";
    if (comptime writesTexts(read)) {
        try answerTexts(read, receiver, info);
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .nothing;
    }
    if (comptime takesBytes(read)) {
        try answerBytes(read, receiver, isolate, info);
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .nothing;
    }
    if (comptime writesUtf8(read)) {
        try answerUtf8(read, info);
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .nothing;
    }
    if (comptime takesCharacters(read)) {
        try answerCharacters(read, receiver, isolate, info);
        if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .nothing;
    }
    const result: Answered(read) = if (comptime function.param_types.len == 2 and function.param_types[1].? == ?*const NodeBase)
        @call(page_call, read, .{ receiver, try nodeArgument(isolate, info, 0) })
    else
        ask(page_call, read, receiver, isolate, info);
    const left = try setResult(isolate, info, try result);
    if (comptime checks) if (left == .nothing) protocol_agents.countReadPath(isolate, "direct_member_calls");
    return left;
}

/// Whether `member`, a direct member of `Interface`, is a writer: it is given its object to write.
pub fn isWriter(comptime Interface: type, comptime member: anytype) bool {
    const Of = @typeInfo(@TypeOf(member)).@"fn".param_types[0].?;
    return Of == *NodeBase or Of == *Interface.State or Of == dom.ToWrite(Interface.State);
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
/// when it cannot, as in an isolated world.
pub fn write(comptime Interface: type, comptime checked: Receiver, comptime change: anytype, comptime arguments: Arguments, info: *const ffi.FunctionCallbackInfo) callconv(hot) bool {
    const with_options = comptime OptionsOf(@TypeOf(change)) != null;
    const after_a_node = comptime @typeInfo(@TypeOf(change)).@"fn".param_types.len == 3;
    (if (comptime with_options and after_a_node)
        tryWriteNodeWith(Interface, checked, change, info)
    else if (comptime with_options or makesOfNumber(@TypeOf(change)))
        tryWriteWith(Interface, checked, change, info)
    else
        tryWrite(Interface, checked, change, arguments, info)) catch return false;
    return true;
}

/// The dictionary a writer is given its last argument as, for one that takes an options object, alone or after a node; null for
/// any other.
fn OptionsOf(comptime Change: type) ?type {
    const takes = @typeInfo(Change).@"fn".param_types;
    if (takes.len != 2 and (takes.len != 3 or takes[1].? != *NodeBase)) return null;
    const given = @typeInfo(takes[takes.len - 1].?);
    if (given != .pointer or given.pointer.size != .one) return null;
    return if (@import("interface.zig").isDictionaryType(given.pointer.child)) given.pointer.child else null;
}

/// Whether a writer is given a number and answers with the node that its change made (`splitText`).
fn makesOfNumber(comptime Change: type) bool {
    const function = @typeInfo(Change).@"fn";
    if (function.param_types.len != 2 or function.param_types[1].? != u32) return false;
    return switch (@typeInfo(function.return_type.?)) {
        .error_union => |failable| failable.payload == *NodeBase,
        else => false,
    };
}

/// `tryWrite` with an options object: one whose members are known, all data, and convert for certain with nothing of the page's
/// run (conversions.plainDictionaryArgument). The answer is a node the member made for its object, which has it from then on
/// (`attachShadow`), so everything that can say no is asked before the member is. And with a number, whose answer is a node that the
/// change made (`makesOfNumber`).
inline fn tryWriteWith(comptime Interface: type, comptime checked: Receiver, comptime change: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const object = @constCast(try nodeReceiver(Interface, checked, isolate, info));
    const realm = object.instance().ctx;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const Options = OptionsOf(@TypeOf(change)) orelse void;
    // What `options` lends is here. The read may collect, and so it comes before anything the collector may move or end.
    var reads: if (Options == void) void else conversions.PlainReads(Options) = undefined;
    const given = if (comptime Options == void)
        // WebIDL 3.2.4.6: an `unsigned long` is an integer modulo 2^32.
        @as(u32, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric))
    else
        conversions.plainDictionaryArgument(Options, info, 0, &reads) orelse return error.AskGeneric;
    const table = plain_node_wrap.openTable(isolate, realm) orelse return error.AskGeneric;
    const node = try change(object, if (comptime Options == void) given else &given);
    if (comptime checks) invariant.assert(node.instance().ctx == realm, @src());
    // Its interface's first wrapper in this realm takes the long way, as the first of any node's does.
    if (plain_node_wrap.wrapIn(table, isolate, node, node.instance(), .in_a_callback) != null) {
        // (A text that was split off is its tree's.)
        if (comptime Options != void) dom.instance_bridge.youngFromHere(node.instance()) else if (node.parent_node == null) dom.instance_bridge.youngFromHere(node.instance());
        invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    } else if (!binding_plumbing.returnNewWrapper(info, node.instance())) {
        // The change is made: with no memory for the wrapper the call throws, as the generic callback's does.
        conversions.throwError(isolate, "OutOfMemory");
    }
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_writes");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
}

/// `tryWrite` for an object that is no node, a node, and an options object of the same kind as `tryWriteWith`'s, or none:
/// `observer.observe(target, options)`.
inline fn tryWriteNodeWith(comptime Interface: type, comptime checked: Receiver, comptime change: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const Options = OptionsOf(@TypeOf(change)).?;
    // What `options` lends is here. Its read may collect, and so it comes first.
    var reads: conversions.PlainReads(Options) = undefined;
    const options: Options = if (layout.argumentCount(info) < 2) .{} else conversions.plainDictionaryArgument(Options, info, 1, &reads) orelse return error.AskGeneric;
    const object = try objectReceiver(Interface, checked, isolate, info, false);
    const queued = if (comptime checks) teardown.queued_total else {};
    try change(.{ .instance = @constCast(object.instance), .state = @constCast(object.state) }, try nodeToWrite(isolate, info, 0), &options);
    if (comptime checks) invariant.assert(teardown.queued_total == queued, @src());
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    leaveWriter(isolate, teardown);
}

fn tryWrite(comptime Interface: type, comptime checked: Receiver, comptime change: anytype, comptime arguments: Arguments, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) Unanswered!void {
    // A test gives every write to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const takes = @typeInfo(@TypeOf(change)).@"fn".param_types;
    // The commonest no of a member that takes a list, before anything is read of the object.
    if (comptime arguments == .any_number) if (layout.argumentCount(info) > dom.call_lists.most) return error.AskGeneric;
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const object = if (comptime takes[0].? == *NodeBase)
        @constCast(try nodeReceiver(Interface, checked, isolate, info))
    else object: {
        const linked = try objectReceiver(Interface, checked, isolate, info, returnsWrapper(@typeInfo(@TypeOf(change)).@"fn".return_type.?));
        break :object if (comptime takes[0].? == *Interface.State) @constCast(linked.state) else dom.ToWrite(Interface.State){ .instance = @constCast(linked.instance), .state = @constCast(linked.state) };
    };
    return writeWith(Interface, change, arguments, object, isolate, teardown, info);
}

/// The change that `change`, a member of `Interface`, makes to `object` for the call `info`, and its result.
fn writeWith(comptime Interface: type, comptime change: anytype, comptime arguments: Arguments, object: anytype, isolate: *ffi.Isolate, teardown: *runtime.gc.DeferredTeardown, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) AskGeneric!void {
    const takes = @typeInfo(@TypeOf(change)).@"fn".param_types;
    const takes_nodes = comptime takes.len == 2 and takes[1].? == *const dom.CallNodes;
    const takes_texts = comptime takes.len == 2 and takes[1].? == *const dom.CallTexts;
    if (comptime (takes_nodes or takes_texts) != (arguments == .any_number)) @compileError("a direct member of an operation that takes any number of arguments is given a list of them, and no other is");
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
    else if (comptime takes.len == 2 and takes[1].? == ?bool)
        change(object, try optionalBoolean(isolate, info, 0))
    else if (comptime takes.len == 2 and takes[1].? == bool)
        change(object, layout.booleanArgument(isolate, info, 0) orelse return error.AskGeneric)
    else if (comptime takes.len == 2 and (takes[1].? == i32 or takes[1].? == u32))
        // WebIDL 3.2.4.5 and 3.2.4.6: an integer modulo 2^32, as either type has it.
        change(object, @bitCast(layout.smiArgument(info, 0) orelse return error.AskGeneric))
    else if (comptime takes.len == 2)
        change(object, try textToWrite(isolate, info, 0, 0))
    else if (comptime takes.len == 4)
        change(object, try textToWrite(isolate, info, 0, 0), try optionalBoolean(isolate, info, 1), try optionalBoolean(isolate, info, 2))
    else if (comptime hands_back_second)
        change(object, try nodeToWrite(isolate, info, 0), try nodeToWrite(isolate, info, 1))
    else if (comptime takes[1].? == *NodeBase and takes[2].? == u32)
        change(object, try nodeToWrite(isolate, info, 0), @bitCast(layout.smiArgument(info, 1) orelse return error.AskGeneric))
    else if (comptime takes[1].? == *NodeBase and takes[2].? == dom.Omitted)
        change(object, try nodeToWrite(isolate, info, 0), try madeFrom(dom.Omitted, isolate, info, 1))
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
    // An object that is no node changed no tree. Asked before the answer is made: one that has no wrapper yet gets it in a
    // bracket of its own when something is owed (binding_plumbing.returnNewWrapper), and that bracket's end is a return to
    // script, which queues the trees of what a collection found dead before (GitHub #923).
    if (comptime checks and takes[0].? != *NodeBase) invariant.assert(teardown.queued_total == queued, @src());
    if (comptime @TypeOf(value) == *NodeBase) {
        // The node an argument is, by the value that was passed.
        const passed = comptime @intFromBool(hands_back_second);
        if (comptime checks) invariant.assert(value == nodeToWrite(isolate, info, passed) catch null and !value.rc_flags.garbage, @src());
        layout.returnArgument(info, passed);
    } else {
        // A node it went to that has no wrapper yet (`walker.nextNode()`). With no memory for one the generic callback would go a step
        // further, as after any answer it cannot give: it throws there too.
        const left = try setResult(isolate, info, value);
        if (comptime returnsWrapper(@TypeOf(value))) {
            if (left != .nothing and !out_of_line.give(isolate, info, @ptrFromInt(@backingInt(left)))) return error.AskGeneric;
        } else if (comptime checks) invariant.assert(left == .nothing, @src());
    }
    // Nothing it was given is freed below: the trees it may have queued for their teardown are ones that nobody held
    // (dom.mutation `Going`), and its node is held by the wrapper it is.
    if (comptime checks and takes[0].? == *NodeBase) invariant.assert(!object.rc_flags.garbage, @src());
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    // A walker, an iterator or a range that moved changed no tree.
    const moves = comptime takes[0].? != *NodeBase and (takes.len == 1 or std.mem.eql(u8, Interface.Meta.name, "Range"));
    if (comptime checks and !moves) protocol_agents.countReadPath(isolate, "direct_writes");
    leaveWriter(isolate, teardown);
}

/// A direct write returns to script, with its result set and nothing of the call in use: the exit of any binding
/// (dom_algorithm.leaveToScript).
pub fn leaveWriter(isolate: *ffi.Isolate, teardown: *runtime.gc.DeferredTeardown) callconv(hot) void {
    if (teardown.owed.any() and !teardown.letsPass()) leaveOwing(isolate, teardown);
}

/// The exit of a direct write with something owed. A change of an attribute that a custom element observes, or of its place in
/// the tree, owes the element's reaction ([CEReactions] step 3, "pop the queue, and invoke"), whatever else is owed and however
/// deep in script the call is: it runs in the bracket the generic callback would have run it in, whose exit pays the rest.
noinline fn leaveOwing(isolate: *ffi.Isolate, teardown: *runtime.gc.DeferredTeardown) void {
    const owing = teardown.takeReaction() orelse return teardown.returnToScript();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    switch (owing) {
        .change => |stack| runtime.CEReactions.settle(stack),
        .scope => |scope| runtime.CEReactions.end(scope),
    }
}

/// The agent's teardown queue; null for an isolate that is no agent's.
pub fn teardownQueue(isolate: *ffi.Isolate) callconv(hot) ?*runtime.gc.DeferredTeardown {
    return (isolate_templates.getTemplateStorage(isolate) orelse return null).deferred_teardown;
}

/// What a direct member is given of its object, which is no node: its State, itself, or both (dom.WithState).
pub fn partOf(comptime Of: type, object: anytype) callconv(hot) Of {
    if (comptime Of == *const runtime.Instance) return object.instance;
    return if (comptime @typeInfo(Of) == .@"struct") .{ .instance = object.instance, .state = object.state } else object.state;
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

/// Whether `read` answers with platform objects, as an Array of them.
pub fn answersObjects(comptime read: anytype) bool {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    return parameters.len == 2 and parameters[1].? == *dom.CallObjects;
}

/// Answer the call `info` is with the objects `read` says: a new Array, of the function's realm (WebIDL 3.2.27), of the main world's
/// wrapper of each. Such a call may give one its wrapper, and may let go of what its receiver kept them in, so it ends as a writer's
/// does.
///
/// An object whose wrapper is not made here (`support.wrapperIn`: one of another realm, or with no memory for it) has the generic
/// callback answer. The receiver has given nothing away then (dom.CallObjects `taken`), and the wrappers that were made for those
/// before it are this callback's until it returns: an object that only the receiver kept, and that a collection finds without its
/// wrapper, would be freed while the receiver names it.
inline fn tryAnswerObjects(comptime Interface: type, comptime checked: Receiver, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    // A test gives every list to the generic callback, to compare with what that answers.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const object = try objectReceiver(Interface, checked, isolate, info, true);
    try answerObjects(read, partOf(@typeInfo(@TypeOf(read)).@"fn".param_types[0].?, object), isolate, info);
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    leaveWriter(isolate, teardown);
}

noinline fn answerObjects(comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // The room, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var room: [dom.CallObjects.capacity]*runtime.Instance = undefined;
    return answerObjectsIn(&room, read, receiver, isolate, info);
}

fn answerObjectsIn(room: *[dom.CallObjects.capacity]*runtime.Instance, comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    var list: dom.CallObjects = .{ .room = room };
    try read(receiver, &list);
    var wrapped: Wrapped = .{ .isolate = isolate, .objects = list.items };
    if (!ffi.v8_FunctionCallbackInfo_SetReturnObjects(info, @intCast(list.items.len), &Wrapped.at, &wrapped)) return error.AskGeneric;
    if (list.taken) |taken| taken(list.owner);
}

/// The wrappers of an answer's objects, for the engine to ask for in turn.
const Wrapped = struct {
    isolate: *ffi.Isolate,
    objects: []const *runtime.Instance,

    fn at(data: ?*anyopaque, index: i32) callconv(.c) ?*ffi.Value {
        const self: *const Wrapped = @ptrCast(@alignCast(data.?));
        const instance = self.objects[@intCast(index)];
        return support.wrapperIn(self.isolate, instance.ctx, instance);
    }
};

/// Whether `read` reads the bytes of its argument.
pub fn takesBytes(comptime read: anytype) bool {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    return parameters.len >= 2 and parameters[1].? == dom.CallBytes;
}

/// The text `read` says of the bytes of the call's one argument, as its result.
pub noinline fn answerBytes(comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // The buffer, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var room: [ffi.argument_bytes_room]u8 = undefined;
    return answerBytesIn(&room, read, receiver, isolate, info);
}

fn answerBytesIn(room: *[ffi.argument_bytes_room]u8, comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    comptime std.debug.assert(@typeInfo(@TypeOf(read)).@"fn".param_types[2].? == dom.Omitted);
    if (layout.argumentCount(info) != 1) return error.AskGeneric;
    var length: usize = 0;
    const bytes = ffi.v8_FunctionCallbackInfo_ArgumentBytes(info, 0, room, &length) orelse return error.AskGeneric;
    // What V8 has no String for is the generic callback's to say.
    if (length > 1 << 28) return error.AskGeneric;
    const text: []const u8 = try read(receiver, .{ .bytes = bytes[0..length] }, .omitted);
    binding_plumbing.returnText(isolate, info, text);
}

/// Whether the engine writes the String that is the call's argument (dom.CallString), as `read`'s result says.
pub fn writesUtf8(comptime read: anytype) bool {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    return parameters.len >= 2 and parameters[1].? == dom.CallString;
}

/// The call's result, made of its String by the engine.
pub inline fn answerUtf8(comptime read: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const read_and_written = struct {
        const shape: ffi.DictionaryShape = .of(&.{ "read", "written" });
    };
    const done = switch (@typeInfo(@TypeOf(read)).@"fn".return_type.?) {
        dom.Utf8 => answerShortUtf8(info) or ffi.v8_FunctionCallbackInfo_SetReturnUtf8(info, 0),
        dom.Utf8Into => ffi.v8_FunctionCallbackInfo_SetReturnUtf8Into(info, &read_and_written.shape),
        else => comptime unreachable,
    };
    if (!done) return error.AskGeneric;
}

/// `v8_FunctionCallbackInfo_SetReturnUtf8` of a String of a few characters, all ASCII, that V8 has in one piece: nearly every text that a page
/// encodes is one, and is read where it stands. To look into a String through V8 is a fifth of what such a call costs.
inline fn answerShortUtf8(info: *const ffi.FunctionCallbackInfo) bool {
    const characters = layout.oneByteArgument(info, 0) orelse return false;
    var room: [ffi.most_few_bytes]u8 = undefined;
    if (characters.len > room.len or !string_caches.copyAscii(&room, characters)) return false;
    return ffi.v8_FunctionCallbackInfo_SetReturnFewBytes(info, &room, characters.len);
}

/// Whether `read` reads the characters of its argument (dom.CallCharacters).
pub fn takesCharacters(comptime read: anytype) bool {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    return parameters.len == 2 and parameters[1].? == dom.CallCharacters;
}

/// Answer the call `info` is with `read`, the direct member of an operation that has no object, a namespace's (codegen direct_members.zig
/// `of_namespaces`), and end it. What it says is every world's and every realm's: it is made of texts.
pub inline fn answerWithNoObject(comptime read: anytype, info: *const ffi.FunctionCallbackInfo, comptime rest: Rest) void {
    tryAnswerWithNoObject(read, info) catch return rest(info);
}

inline fn tryAnswerWithNoObject(comptime read: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const isolate = layout.isolateOf(info);
    const takes = @typeInfo(@TypeOf(read)).@"fn".param_types;
    if (layout.argumentCount(info) != takes.len) return error.AskGeneric;
    if (comptime takes[0].? == dom.CallCharacters) {
        try answerCharacters(read, null, isolate, info);
    } else if (comptime takes.len == 1) {
        comptime std.debug.assert(takes[0].? == *dom.CallText);
        const text = string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric;
        const left = try setResult(isolate, info, try read(text));
        if (comptime checks) invariant.assert(left == .nothing, @src());
    } else {
        comptime std.debug.assert(takes.len == 2 and takes[0].? == *dom.CallText and takes[1].? == *dom.CallText);
        const text = string_caches.textArgument(isolate, info, 0) orelse return error.AskGeneric;
        const second = string_caches.textArgument(isolate, info, 1) orelse return error.AskGeneric;
        // (One took the other's place in the table: `ask`.)
        if (text == second and layout.heapObjectArgument(info, 0).? != layout.heapObjectArgument(info, 1).?) return error.AskGeneric;
        const left = try setResult(isolate, info, try read(text, second));
        if (comptime checks) invariant.assert(left == .nothing, @src());
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// What `read` makes of the characters of the call's argument, as its result: written in the call's frame or, where it is longer than
/// that, in a block of `object`'s realm; null for a member that has no object, whose longer results are the generic callback's.
pub noinline fn answerCharacters(comptime read: anytype, object: ?*const runtime.Instance, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // The buffer, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var room: [longest_joined]u8 = undefined;
    return answerCharactersIn(&room, read, object, isolate, info);
}

fn answerCharactersIn(room: *[longest_joined]u8, comptime read: anytype, object: ?*const runtime.Instance, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    const characters = layout.oneByteArgument(info, 0) orelse of_any: {
        var length: usize = 0;
        const start = ffi.v8_FunctionCallbackInfo_ArgumentCharacters(info, 0, &length) orelse return error.AskGeneric;
        break :of_any start[0..length];
    };
    const result = if (comptime @typeInfo(@TypeOf(read)).@"fn".param_types.len == 1) try read(.{ .characters = characters }) else try read(object.?, .{ .characters = characters });
    const most = result.most();
    // What V8 has no String for is the generic callback's to say.
    if (most > 1 << 28 or (most > room.len and object == null)) return error.AskGeneric;
    const allocator = if (object) |given| given.ctx.allocator else undefined;
    const buffer: []u8 = if (most <= room.len) room else allocator.alloc(u8, most) catch return error.AskGeneric;
    defer if (most > room.len) allocator.free(buffer);
    binding_plumbing.returnCharacters(isolate, info, result.write(buffer) orelse return error.AskGeneric);
}

/// What `read` says of `receiver` with the call's arguments, for a member whose arguments, if it has any, are no objects: a
/// text or a number is every world's.
pub fn ask(comptime how: std.builtin.CallModifier, comptime read: anytype, receiver: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) Answered(read) {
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

/// The fast call of `Interface`'s direct member `declaration` (v8_wrapper.cpp fastCallOf says what one is, and the rule for it), or
/// null for a member that can have none: one with an argument, one that can ask for the generic callback - which a fast call
/// has not - one that writes, and one that answers with anything but a number or a boolean. Of an interface that has objects with no
/// instance too (held_objects.zig), only a member that each view of theirs answers as it does.
pub fn fastOf(comptime Interface: type, comptime declaration: []const u8) ?FastCall {
    const read = @field(Interface, declaration);
    const function = @typeInfo(@TypeOf(read)).@"fn";
    if (function.param_types.len != 1 or isWriter(Interface, read)) return null;
    const answers: ffi.FastAnswer = switch (function.return_type.?) {
        bool => .boolean,
        u8, u16, i16, i32 => .int32,
        u32 => .uint32,
        f32, f64 => .number,
        else => return null,
    };
    // hasdecl: codegen writes both, pub, into the interfaces of its held_results.zig alone, and into each view its interface's direct
    // members, a function of the node or nothing.
    if (@hasDecl(Interface, "held")) return null;
    if (@hasDecl(Interface, "kept_views")) inline for (Interface.kept_views) |View| {
        const of_view = @field(View, declaration);
        if (@typeInfo(@TypeOf(of_view)) != .@"fn") return null;
        const function_of_view = @typeInfo(@TypeOf(of_view)).@"fn";
        if (function_of_view.param_types.len != 1 or function_of_view.param_types[0].? != *const NodeBase or function_of_view.return_type.? != function.return_type.?) return null;
    };
    return .{ .function = @ptrCast(&Fast(Interface, declaration).call), .answer = answers };
}

fn Fast(comptime Interface: type, comptime declaration: []const u8) type {
    const read = @field(Interface, declaration);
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
            // One whose numbers are its own.
            if (comptime number_objects.kindOf(Interface) != 0) if (number_objects.fast(Interface, declaration["direct_".len..], read, object)) |number| {
                protocol_agents.countReadPath(isolate, "direct_member_calls");
                protocol_agents.countReadPath(isolate, "fast_member_calls");
                return number;
            };
            // hasdecl: `fastOf` has the same.
            if (comptime @hasDecl(Interface, "kept_views")) if (layout.signedHeldOf(isolate, object)) |held| return ofKept(isolate, held);
            const of = if (comptime function.param_types[0].? == *const NodeBase) node: {
                const slot = layout.signedNodeSlot(isolate, object);
                const node = (if (slot) |main| nodeOfSlot(main) catch null else elsewhere(layout.signedPlatformLink(isolate, object))) orelse return gone;
                if (comptime checks) invariant.assert(node.instance().implements(Interface.State), @src());
                break :node node;
            } else partOf(function.param_types[0].?, stateOfLink(Interface, layout.signedPlatformLink(isolate, object)) catch
                // hasdecl: as above.
                return if (comptime @hasDecl(Interface, "kept_views")) ofWorldsKept(isolate, object) else gone);
            protocol_agents.countReadPath(isolate, "direct_member_calls");
            protocol_agents.countReadPath(isolate, "fast_member_calls");
            return @call(page_call, read, .{of});
        }

        const gone: Answer = if (Answer == bool) false else 0;

        /// Of an object of the interface that its node keeps with no instance: what its view says of the node.
        inline fn ofKept(isolate: *ffi.Isolate, held: layout.Held) Answer {
            return ofNode(isolate, held.kind, nodeOfSlot(held.slot) catch return gone);
        }

        /// Of one that its node keeps for an isolated world. Out of line: no page has one.
        noinline fn ofWorldsKept(isolate: *ffi.Isolate, object: layout.Tagged) Answer {
            const held = layout.heldInWorldOf(isolate, object) orelse return gone;
            return ofNode(isolate, held.kind, world_members.nodeOf(held.link) orelse return gone);
        }

        fn ofNode(isolate: *ffi.Isolate, kind: u8, node: *const NodeBase) callconv(hot) Answer {
            inline for (Interface.kept_views) |View| if (kind == View.kept_view) {
                protocol_agents.countReadPath(isolate, "direct_member_calls");
                protocol_agents.countReadPath(isolate, "fast_member_calls");
                return @call(page_call, @field(View, declaration), .{node});
            };
            return gone;
        }
    };
}

/// Answer the read of an event handler attribute of a node that has no event listener block: null, in every world, for a handler is a
/// listener of its target (HTML 8.1.8.1). One function for all of them, a hundred attributes of each interface. False with nothing done for
/// a node that has one, whose handlers are the generic callback's to look through.
pub noinline fn answerNoHandler(info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const node = nodeOfSlot(layout.signedReceiverNodeSlot(isolate, info) orelse return false) catch return false;
    if (node.hasEventListenerBlock()) return false;
    layout.returnNull(isolate, info);
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// Set the event handler that `setter` is of the attribute of, of the object the call `info` is of, to the call's argument (HTML
/// 8.1.8.1). One function for all of them, a hundred attributes of each interface: `implements` says whether an object is of the
/// attribute's. False with nothing done for a receiver that is neither its main world's wrapper nor the global object of the realm the
/// call runs in, and for a handler that dom.event_handlers leaves to the generic callback.
///
/// The value's conversion runs no script: an object is the handler, and any other value is null ([LegacyTreatNonObjectAsNull]). The
/// function is lent from the call's frame, as a listener's is (`answerListener`).
pub noinline fn setHandler(info: *const ffi.FunctionCallbackInfo, setter: *const dom.event_handlers.DirectSetter, implements: *const fn (*const runtime.Instance) bool) bool {
    // A test gives every write to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return false;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return false;
    const target = eventTarget(isolate, info) catch return false;
    if (layout.argumentCount(info) == 0 or !implements(target)) return false;
    var word: usize = undefined;
    const handler: dom.event_handlers.HandlerValue = if (ffi.v8_FunctionCallbackInfo_ArgumentIsObject(info, 0))
        .{ .function = .{ .handle = .{ .ptr = @ptrCast(layout.argumentHandle(info, 0, &word)) } }, .owner = .frame }
    else
        null;
    // Past the call the word names nothing (interface.endBorrowedCallback).
    defer if (comptime checks) {
        word = 0;
    };
    setter.set(target, handler) catch return false;
    if (comptime checks) {
        protocol_agents.countReadPath(isolate, "callback_frame_reads");
        protocol_agents.countReadPath(isolate, "direct_member_calls");
    }
    leaveWriter(isolate, teardown);
    return true;
}

/// The object `this` is, of any interface: a node or another object by its main-world wrapper, or the global object of the realm the
/// call runs in, where no isolated world has a global of its own for it.
fn eventTarget(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!*runtime.Instance {
    switch (layout.receiverWrapped(isolate, info)) {
        .node => |slot| return @constCast((try nodeOfSlot(slot orelse return error.AskGeneric)).instance()),
        .object => |link| {
            const instance = try instanceOfLink(link);
            return if (isMainWorlds(link, instance)) @constCast(instance) else error.AskGeneric;
        },
        .none => {
            const instance = context_manager.currentGlobalObject(info) orelse return error.AskGeneric;
            return if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) error.AskGeneric else instance;
        },
    }
}

/// The node an isolated world's wrapper names, for a fast call, which has no callback to leave with a jump to. Out of line.
noinline fn elsewhere(link: layout.PlatformLink) ?*const NodeBase {
    return world_members.nodeOf(link);
}

/// Answer the call `info` is, of addEventListener or removeEventListener, with `change`, the direct member that changes a
/// node's listeners (EventTarget.direct_addEventListener). False with nothing done for any other receiver, for a callback
/// that is no object - null adds nothing, and the rest throw - and for an `options` that the page's script may run for, or
/// that may be refused: a dictionary is read here of a plain object alone (conversions.plainDictionaryArgument). That read may
/// collect, so it comes before the type's text, which lies in a table a collection empties, and before the callback's word.
///
/// The callback is lent from the call's frame (HandleOwner.frame), as the generic conversion lends it: the list makes the
/// one hold it keeps. The conversions run no script here, whatever order they are asked in: a String is its text, an
/// object is an object, a boolean is itself.
pub inline fn answerListener(comptime Target: type, comptime change: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const slot = layout.receiverNodeSlot(isolate, info) orelse return answerObjectsListener(Target, change, isolate, info);
    return changeListener(change, @constCast(nodeOfSlot(slot) catch return false), isolate, info);
}

/// `answerListener` for a receiver that is no node's wrapper: an EventTarget of the page's own, a signal, a request, by its
/// main-world wrapper, or the global object of the realm the call runs in. An isolated world's script has a global of its own
/// for the same Window, and its listeners are its own: with such a world anywhere, the generic callback finds the global.
noinline fn answerObjectsListener(comptime Target: type, comptime change: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) bool {
    const target: dom.WithState(Target.State) = switch (layout.receiverWrapped(isolate, info)) {
        .node => return false,
        .object => |link| object: {
            const object = mainWorldsObject(Target, link) catch return false;
            break :object .{ .instance = object.instance, .state = object.state };
        },
        .none => global: {
            const instance = context_manager.currentGlobalObject(info) orelse return false;
            if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) return false;
            break :global .{ .instance = instance, .state = instance.stateAs(Target.State) orelse return false };
        },
    };
    return changeListener(change, target, isolate, info);
}

inline fn changeListener(comptime change: anytype, target: anytype, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) bool {
    const given = layout.argumentCount(info);
    if (given < 2) return false;
    const Options = @typeInfo(@typeInfo(@TypeOf(change)).@"fn".param_types[3].?).pointer.child;
    const options: Options = if (given < 3)
        listenerOptions(Options, false)
    else if (layout.booleanArgument(isolate, info, 2)) |capture|
        listenerOptions(Options, capture)
    else switch (layout.nullishArgument(isolate, info, 2)) {
        // Null is the dictionary, as undefined (WebIDL 3.2.25 step 3), and it has no member.
        .undefined, .null => listenerOptions(Options, false),
        .missing, .other => plainListenerOptions(Options, info) orelse return false,
    };
    if (!ffi.v8_FunctionCallbackInfo_ArgumentIsObject(info, 1)) return false;
    const text = string_caches.textArgument(isolate, info, 0) orelse return false;
    var word: usize = undefined;
    const callback: runtime.BorrowedCallbackInterface = .{ .object = .{ .handle = .{ .ptr = @ptrCast(layout.argumentHandle(info, 1, &word)) } }, .owner = .frame };
    // Past the call the word names nothing (interface.endBorrowedCallback).
    defer if (comptime checks) {
        word = 0;
    };
    change(target, text, callback, &options) catch return false;
    protocol_agents.countReadPath(isolate, "callback_frame_reads");
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// Argument 2 of the call as the listener's options, or null for the generic callback's to read. They lend nothing: a boolean is
/// itself, and the signal's wrapper is held by the object that is the argument.
noinline fn plainListenerOptions(comptime Options: type, info: *const ffi.FunctionCallbackInfo) ?Options {
    // A test gives a listener with an options object to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return null;
    var reads: conversions.PlainReads(Options) = undefined;
    return conversions.plainDictionaryArgument(Options, info, 2, &reads);
}

/// addEventListener's options dictionary, or removeEventListener's, which it inherits, with `capture` alone.
inline fn listenerOptions(comptime Options: type, capture: bool) Options {
    return if (comptime @hasField(Options, "base")) .{ .base = .{ .capture = capture } } else .{ .capture = capture };
}

/// Answer the call `info` is, of dispatchEvent, with `dispatch` (EventTarget.direct_dispatchEvent). The one member here that
/// runs script, so it is given the bracket the generic callback would have run it in (`Bracket`), to open when somebody may hear
/// the event. What it saves is what comes before that - its target and its event are the instances two wrappers name, and their
/// States are at hand - and the questions these two answer: script passed the event's main-world wrapper, on the target's, so
/// both are in the calling frame until it returns.
///
/// False, with no listener called, for a receiver that is no such wrapper nor the global object of the realm the call runs in,
/// for an argument that is no Event's, and for an event that cannot be dispatched now: the generic callback throws.
pub inline fn answerDispatch(comptime Target: type, comptime Event: type, comptime dispatch: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryDispatch(Target, Event, dispatch, info) catch return false;
    return true;
}

inline fn tryDispatch(comptime Target: type, comptime Event: type, comptime dispatch: anytype, info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
    // A test gives every dispatch to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    if (layout.argumentCount(info) == 0) return error.AskGeneric;
    const event = switch (layout.wrappedArgument(isolate, info, 0)) {
        .object => |link| try mainWorldsObject(Event, link),
        .node, .none => return error.AskGeneric,
    };
    var own: ?*const Target.State = null;
    const target = switch (layout.receiverWrapped(isolate, info)) {
        .node => |slot| @constCast((try nodeOfSlot(slot orelse return error.AskGeneric)).instance()),
        .object => |link| object: {
            const object = try mainWorldsObject(Target, link);
            own = object.state;
            break :object @constCast(object.instance);
        },
        // A WindowProxy wraps nothing: its Window is the current realm's, or the generic callback's to find.
        .none => context_manager.currentGlobalObject(info) orelse return error.AskGeneric,
    };
    layout.returnBool(isolate, info, try dispatch(target, own, .{ .instance = event.instance, .state = event.state }, Bracket{ .isolate = isolate }));
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// Answer the call `info` is, of `Interface`'s operation with no argument that runs script, `element.click()`, with `steps`
/// (HTMLElement.direct_click), which is given its element and the bracket the generic callback would have run it in. The
/// element is in the calling frame until the call returns. False, and nothing done, for any other receiver.
pub inline fn answerActivation(comptime Interface: type, comptime checked: Receiver, comptime steps: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryActivation(Interface, checked, steps, info) catch return false;
    return true;
}

inline fn tryActivation(comptime Interface: type, comptime checked: Receiver, comptime steps: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    // A test gives every such call to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const node = try nodeReceiver(Interface, checked, isolate, info);
    if (comptime checks) protocol_agents.countReadPath(isolate, "direct_member_calls");
    try steps(@constCast(node), Bracket{ .isolate = isolate });
}

/// Whether `direct`, a direct member, is an operation's that has no argument and runs script (`answerActivation`).
pub fn activates(comptime direct: anytype) bool {
    const takes = @typeInfo(@TypeOf(direct)).@"fn".param_types;
    return takes.len == 2 and takes[0] != null and takes[0].? == *NodeBase and takes[1] == null;
}

/// Answer the call `info` is, of `Interface`'s operation with one optional argument, any value, that runs script -
/// `controller.abort(reason)` - with `steps` (AbortController.direct_abort), which is given its object, the value where the call has it
/// (`Given`), and the bracket the generic callback would have run it in. Script passed the object's main-world wrapper, which is in the
/// calling frame until the call returns. False, and nothing done, for any other receiver.
pub inline fn answerGiven(comptime Interface: type, comptime checked: Receiver, comptime steps: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    tryGiven(Interface, checked, steps, info) catch return false;
    return true;
}

inline fn tryGiven(comptime Interface: type, comptime checked: Receiver, comptime steps: anytype, info: *const ffi.FunctionCallbackInfo) Unanswered!void {
    // A test gives every such call to the generic callback, to compare with what that does.
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const isolate = layout.isolateOf(info);
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const object = try objectReceiver(Interface, checked, isolate, info, true);
    // A value that a script gives the object is an object of that script's world (`tryAnswer`).
    if (protocol_worlds.realmMayHaveWorlds(object.instance.ctx)) return error.AskGeneric;
    try steps(dom.ToWrite(Interface.State){ .instance = @constCast(object.instance), .state = @constCast(object.state) }, Given{ .isolate = isolate, .info = info }, Bracket{ .isolate = isolate });
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    leaveWriter(isolate, teardown);
}

/// Whether `direct`, a direct member, is an operation's that is given any value and runs script (`answerGiven`).
pub fn takesAnyValue(comptime direct: anytype) bool {
    const takes = @typeInfo(@TypeOf(direct)).@"fn".param_types;
    return takes.len == 3 and takes[0] != null and takes[1] == null and takes[2] == null;
}

/// The call's one argument, any value, where the calling frame has it, for a direct member that keeps it or hands it on: no handle is
/// made of it.
const Given = struct {
    isolate: *ffi.Isolate,
    info: *const ffi.FunctionCallbackInfo,

    /// Whether the call has it: an optional argument that is undefined is not given.
    pub inline fn isGiven(self: Given) bool {
        return switch (layout.nullishArgument(self.isolate, self.info, 0)) {
            .missing, .undefined => false,
            .null, .other => true,
        };
    }

    /// The value, LENT for as long as both the call and `word`, which is its handle; undefined when it is not given.
    pub inline fn value(self: Given, word: *usize) runtime.JSValue {
        switch (layout.nullishArgument(self.isolate, self.info, 0)) {
            .missing, .undefined => return .undefined,
            .null => return .null,
            .other => {},
        }
        if (layout.smiArgument(self.info, 0)) |integer| return .fromNumber(@floatFromInt(integer));
        if (layout.booleanArgument(self.isolate, self.info, 0)) |boolean| return .fromBoolean(boolean);
        return .{ .handle = .{ .ptr = @ptrCast(layout.argumentHandle(self.info, 0, word)) } };
    }

    /// The object's wrapper, the call's receiver, keeps the value, which is given, in its place `place` (engine.TracedSlot.field), whence
    /// engine.valueInPlace takes it.
    pub inline fn keepIn(self: Given, comptime place: u8) void {
        ffi.v8_FunctionCallbackInfo_KeepArgument(self.info, place, 0);
    }

    /// The same of the wrapper of `object`, which has one.
    pub inline fn keepObjectIn(self: Given, comptime place: u8, object: *runtime.Instance) void {
        const record = wrapper_cache.mainRecordOf(object) orelse invariant.fail(@src(), "the object a member keeps has its wrapper");
        ffi.v8_FunctionCallbackInfo_KeepInFields(self.info, place, record.handle(), -1);
    }
};

/// The bracket of a DOM algorithm that a direct member opens itself, for what runs script (dom_algorithm.zig).
const Bracket = struct {
    isolate: *ffi.Isolate,

    pub inline fn enter(self: Bracket) dom_algorithm.Frame {
        return dom_algorithm.enter(self.isolate);
    }

    pub inline fn leave(_: Bracket, frame: dom_algorithm.Frame) void {
        dom_algorithm.leaveToScript(frame);
    }
};

/// The object whose main-world wrapper `link` is of, one that implements `Interface`, and its State.
inline fn mainWorldsObject(comptime Interface: type, link: layout.PlatformLink) AskGeneric!Linked(Interface) {
    const object = try stateOfLink(Interface, link);
    return if (isMainWorlds(link, object.instance)) object else error.AskGeneric;
}

/// Whether `direct`, a direct member, dispatches an event (`answerDispatch`): it is given a bracket to open.
pub fn dispatches(comptime direct: anytype) bool {
    const takes = @typeInfo(@TypeOf(direct)).@"fn".param_types;
    return takes.len == 4 and takes[3] == null;
}

/// Whether `direct`, a direct member, changes a target's listeners (`answerListener`): its target is of either kind.
pub fn changesListeners(comptime direct: anytype) bool {
    const takes = @typeInfo(@TypeOf(direct)).@"fn".param_types;
    return takes.len == 4 and takes[0] == null;
}

/// Answer the call `info` is, of `Interface`'s [SameObject] attribute, with the child its object keeps - `kept`, codegen's
/// `kept_<attribute>` of the node or of the State - and end it. With none yet, `first` makes it, where codegen or the impl says how
/// (`answerFirst`); void where neither does. `rest` is what there is to do otherwise, and when the child's main-world wrapper is not tied to
/// this owner: the generic getter makes the one, and draws the other's edges (binding_plumbing.linkSameObject).
pub fn answerKept(comptime Interface: type, comptime checked: Receiver, comptime node_interface: bool, comptime kept: anytype, comptime first: type, info: *const ffi.FunctionCallbackInfo, comptime rest: Rest) callconv(hot) void {
    tryAnswerKept(Interface, checked, node_interface, kept, first, info) catch |why| switch (why) {
        error.AskGeneric => return rest(info),
        error.Elsewhere => return if (comptime checked == .signed) world_members.Kept(Interface, node_interface, kept, rest).call(info) else rest(info),
    };
}

/// Whether `first`, `firstOf` an attribute, can say that the first read put the object's wrapper into the owner's (`inOwner`).
fn inReceiver(comptime first: type) bool {
    // hasdecl: codegen writes no such part, and the impls that have it (AbortController's `first_signal`, MessageChannel's ports) declare it pub
    return first != void and @hasDecl(first, "inOwner");
}

/// How the first read of `Interface`'s [SameObject] attribute `attribute` makes its object: codegen's `first_<attribute>`, or void.
pub fn firstOf(comptime Interface: type, comptime attribute: []const u8) type {
    const name = "first_" ++ attribute;
    return if (@hasDecl(Interface, name)) @field(Interface, name) else void;
}

fn tryAnswerKept(comptime Interface: type, comptime checked: Receiver, comptime node_interface: bool, comptime kept: anytype, comptime first: type, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) Unanswered!void {
    const isolate = layout.isolateOf(info);
    const Reads = @typeInfo(@TypeOf(kept)).@"fn".param_types[0].?;
    var owner: *const runtime.Instance = undefined;
    const child = child: {
        if (comptime node_interface) {
            const node = try nodeReceiver(Interface, checked, isolate, info);
            owner = node.instance();
            break :child if (comptime Reads == *const NodeBase) kept(node) else kept(owner.stateAs(Interface.State) orelse return error.AskGeneric);
        }
        const object = try objectReceiver(Interface, checked, isolate, info, true);
        owner = object.instance;
        // An owner that says that `answerFirst` put the child's wrapper into a field of its own, the receiver's: nothing of the child is
        // read. (The field of a wrapper that came after that one is empty.)
        if (comptime inReceiver(first)) if (first.inOwner(object.state) and layout.returnFullReceiverField(isolate, info, first.owner_field)) {
            if (comptime checks) {
                const record = wrapper_cache.mainRecordOf(kept(object.state) orelse invariant.fail(@src(), "the owner has the child")) orelse invariant.fail(@src(), "the field names a wrapper that lives");
                invariant.assert(layout.objectOfHandle(record.handle()) == layout.receiverField(info, first.owner_field), @src());
            }
            return protocol_agents.countReadPath(isolate, "direct_member_calls");
        };
        break :child kept(object.state);
    } orelse return if (comptime first != void) answerFirst(first, isolate, info, @constCast(owner)) else error.AskGeneric;
    const record = wrapper_cache.mainRecordOf(child) orelse return error.AskGeneric;
    // Both edges between the two wrappers are in place (Cell.same_object_owner; only a wrapper the cache holds by its anchor is
    // ever tied, so the record is not a boxed one).
    if (record.same_object_owner != owner) return error.AskGeneric;
    if (comptime checks) invariant.assert(!record.bits.boxed and ffi.v8_Value_SameObjectLinkedTo(isolate, @ptrCast(record.handle()), owner), @src());
    if (!layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
}

/// The first read of a [SameObject] attribute of `owner`, whose main-world wrapper the call `info` has for its receiver, where a field of
/// that wrapper keeps the object's (GitHub #950): `first` makes the object, it gets its wrapper as any new object does (`tryAnswerNew`), the
/// two are tied, and only then does the owner name it (dom.same_object_cache, "The edge is drawn FIRST"). A page reads such an attribute
/// once, of an object that it just made - `new AbortController().signal`, `response.headers` - and the generic getter asked each of the two
/// for its record, its cache and its realm three times over.
///
/// The generic getter does what is more than that: an object of a realm that has ended, is detached or is not the function's, the first
/// wrapper of an interface in a realm, and an object that something waits for since before script saw it.
///
/// A function of its own, called once for an object: in line, its registers and the frame that the compiler guards were every later
/// read's too, 18 of the 65 instructions that `controller.signal` had in its getter.
noinline fn answerFirst(comptime first: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, owner: *runtime.Instance) Unanswered!void {
    const teardown = teardownQueue(isolate) orelse return error.AskGeneric;
    const realm = owner.ctx;
    // (A realm that has ended, or is detached, has no open table.)
    if (!plain_node_wrap.isOpen(isolate, realm)) return error.AskGeneric;
    if (!layout.runsInContext(info, @ptrCast(@alignCast(realm.engine_ctx orelse return error.AskGeneric)))) return error.AskGeneric;
    const object = first.make(owner) catch return error.AskGeneric;
    // (One that is not made anew here may have a wrapper, though this owner did not hand it out.)
    const has_none = (comptime first.how == .per_miss) or wrapper_cache.mainRecordOf(object) == null;
    const record = (if (has_none) plain_object_wrap.firstRecord(isolate, object) else null) orelse {
        // One that is made anew for each read that finds none is this call's to free; the owner has the other already.
        if (comptime first.how == .per_miss) runtime.gc.releaseFreshResult(object);
        return error.AskGeneric;
    };
    const wrapper = record.handle();
    if (comptime checks) {
        invariant.assert(owner.vtable.traced_fields > first.owner_field, @src());
        if (first.object_field) |field| invariant.assert(object.vtable.traced_fields > field, @src());
    }
    // hasdecl: codegen writes no such part, and the one impl that has it (AbortController's `first_signal`) declares it pub
    if (comptime @hasDecl(first, "passed_on")) if (first.hasSomethingOf(owner)) {
        if (comptime checks) invariant.assert(object.vtable.traced_fields > first.passed_on, @src());
        ffi.v8_FunctionCallbackInfo_PassOn(info, first.owner_field, wrapper, first.passed_on);
    };
    ffi.v8_FunctionCallbackInfo_KeepInFields(info, first.owner_field, wrapper, if (first.object_field) |field| field else -1);
    if (comptime checks) invariant.assert(!young_objects.isYoung(record) and wrapper_cache.mainRecordOf(object) == record, @src());
    record.same_object_owner = owner;
    first.name(owner, object);
    invariant.assert(layout.returnNodeWrapper(info, wrapper), @src());
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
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

/// Whose template an interceptor is on, and so what its holder is: an interface's own, whose holder is the wrapper of an object of it,
/// or the one of the objects that nodes keep and that have no instance (held_objects.zig), whose direct members are functions of
/// the node.
pub const Holder = enum {
    wrapper,
    kept,

    /// What a direct member of `Interface` is given of the holder.
    pub fn Of(comptime self: Holder, comptime Interface: type) type {
        return if (self == .kept) *const NodeBase else *const Interface.State;
    }
};

/// What a direct member of `Definer`'s is given of `state`, which `holderState` answered for an interface that is `Definer` or an
/// heir of it: of a State the definer's part, which nests its parent's (runtime.FlattenedState); of a kept object its node.
pub inline fn stateOfDefiner(comptime Definer: type, state: anytype) if (@TypeOf(state) == *const NodeBase) *const NodeBase else *const Definer.State {
    if (comptime @TypeOf(state) == *const NodeBase or @TypeOf(state) == *const Definer.State) return state;
    return stateOfDefiner(Definer, &state.base);
}

/// What `read`, `Definer`'s direct member of an indexed getter, says of `index` in the object that `state` is of (`stateOfDefiner`): it
/// takes the object's node, or the definer's part of the State.
pub inline fn askIndexed(comptime how: std.builtin.CallModifier, comptime Definer: type, comptime read: anytype, state: anytype, index: u32) Answered(read) {
    const takes_node = comptime @typeInfo(@TypeOf(read)).@"fn".param_types[0].? == *const NodeBase;
    if (comptime takes_node and @TypeOf(state) != *const NodeBase) return @call(how, read, .{ dom.node_base.ofState(state), index });
    return @call(how, read, .{ stateOfDefiner(Definer, state), index });
}

/// Whether `read`, a direct member, answers with a text, or with null.
pub fn givesText(comptime read: anytype) bool {
    return Payload(read) == ?[]const u8;
}

/// Whether it answers with an object that is no node, or with null.
pub fn givesObject(comptime read: anytype) bool {
    return Payload(read) == ?*const runtime.Instance;
}

/// Answer the indexed interceptor's read `info` is - WebIDL 3.9.1 [[GetOwnProperty]], for an index - with `Definer`'s direct
/// member of the operation that is `Interface`'s indexed getter (`item`; `definerOf`): the item's own wrapper or its text, or no such
/// index. `list[i]` is the read `list.item(i)` is but for its null, so the one function answers both.
pub inline fn answerIndexed(comptime Interface: type, comptime holder: Holder, comptime Definer: type, comptime read: anytype, index: u32, info: *const ffi.PropertyCallbackInfo) Indexed {
    const isolate = layout.isolateOfProperty(info);
    // A text is every world's; a wrapper is one world's.
    const is_text = comptime givesText(read);
    const list = holderState(Interface, holder, isolate, info, !is_text) catch |why| switch (why) {
        error.AskGeneric => return .ask_generic,
        error.Elsewhere => return if (comptime is_text) .ask_generic else world_members.indexed(Interface, holder, Definer, read, index, info),
    };
    const item = (askIndexed(page_call, Definer, read, list, index) catch return .ask_generic) orelse return .no_such_index;
    if (comptime is_text) {
        binding_plumbing.returnPropertyText(isolate, info, item);
        protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .answered;
    }
    // An object that is no node, by its main-world record: a style sheet's rule.
    if (comptime givesObject(read)) {
        const record = wrapper_cache.mainRecordOf(item) orelse made: {
            if (!out_of_line.wrap(isolate, @constCast(item))) return .ask_generic;
            break :made wrapper_cache.mainRecordOf(item) orelse invariant.fail(@src(), "the object was given its wrapper above");
        };
        if (!layout.returnPropertyWrapper(info, @ptrCast(&record.wrapper))) return .ask_generic;
        protocol_agents.countReadPath(isolate, "direct_member_calls");
        return .answered;
    }
    // A node, by its own slot.
    comptime std.debug.assert(@TypeOf(item) == *const NodeBase);
    if (!layout.returnPropertyWrapper(info, &item.wrapper)) {
        if (!giveWrapper(isolate, item)) return .ask_generic;
        invariant.assert(layout.returnPropertyWrapper(info, &item.wrapper), @src());
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// `Interface`'s State of the object an interceptor's holder - a list, a form; for `heir[i]` too - is the own wrapper of; with
/// `main_world`, only when the wrapper is the main world's, which a node's always is here (the module's comment). Of a `kept`
/// one, the node that keeps it, for the page or for an isolated world.
pub inline fn holderState(comptime Interface: type, comptime holder: Holder, isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo, comptime main_world: bool) Unanswered!holder.Of(Interface) {
    if (comptime holder == .kept) {
        if (layout.holderKeptSlot(isolate, info)) |slot| return nodeOfSlot(slot);
        return if (comptime main_world) error.Elsewhere else world_members.nodeOfKept(isolate, info) orelse error.AskGeneric;
    }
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
fn nodeReceiver(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) callconv(hot_union) Unanswered!*const NodeBase {
    if (comptime checked == .signed) {
        // A wrapper is made from the template of its node's own interface: an heir of `Interface`, V8 says.
        const signed = try nodeOfSlot(layout.signedReceiverNodeSlot(isolate, info) orelse return error.Elsewhere);
        if (comptime checks) invariant.assert(signed.instance().implements(Interface.State), @src());
        return signed;
    }
    protocol_agents.countReadPath(isolate, "receiver_type_checks");
    const node = try nodeOfSlot(layout.receiverNodeSlot(isolate, info) orelse return error.AskGeneric);
    return if (nodeImplements(Interface, node)) node else error.AskGeneric;
}

/// Whether `node` implements `Interface`: by its node type, where that says it, or else by its ancestry.
fn nodeImplements(comptime Interface: type, node: *const NodeBase) callconv(hot) bool {
    const implements = if (comptime NodeBase.typesImplementing(Interface.Meta.name)) |types|
        types == NodeBase.every_type or types & (@as(u16, 1) << @intCast(node.node_type)) != 0
    else
        node.instance().implements(Interface.State);
    if (comptime checks) invariant.assert(implements == node.instance().implements(Interface.State), @src());
    return implements;
}

/// The object `this` is, and its `Interface` State, when it is a non-node platform object's own wrapper and the object
/// implements `Interface`; with `main_world`, only when the wrapper is the main world's.
fn objectReceiver(comptime Interface: type, comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime main_world: bool) callconv(hot_union) Unanswered!Linked(Interface) {
    if (comptime checked.isGlobal()) {
        const global = context_manager.currentGlobalObject(info) orelse return error.AskGeneric;
        if (comptime checked == .own_unwatched_global) if (protocol_realms.windowAccessMonitored(global)) return error.AskGeneric;
        // An isolated world has a context of its own for the realm, and its own wrapper of each object.
        if (comptime main_world) if (protocol_worlds.realmMayHaveWorlds(global.ctx)) return error.AskGeneric;
        return .{ .instance = global, .state = global.stateAs(Interface.State) orelse return error.AskGeneric };
    }
    const link = platformLinkOfReceiver(checked, isolate, info);
    // An object that is V8's alone: its realm's instance stands for it.
    if (comptime stateless_objects.numberOf(Interface) != 0) if (link.instance() == null) {
        const instance = stateless_objects.receiver(Interface, isolate, info) orelse return error.AskGeneric;
        return .{ .instance = instance, .state = instance.stateAs(Interface.State) orelse return error.AskGeneric };
    };
    const object = try stateOfLink(Interface, link);
    if (comptime main_world) if (!isMainWorlds(link, object.instance)) return error.Elsewhere;
    return object;
}

/// What a wrapper that is no node's names.
fn Linked(comptime Interface: type) type {
    return struct { instance: *const runtime.Instance, state: *const Interface.State };
}

pub fn platformLinkOfReceiver(comptime checked: Receiver, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) callconv(hot) layout.PlatformLink {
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
pub fn stateOfLink(comptime Interface: type, link: layout.PlatformLink) callconv(hot_union) AskGeneric!Linked(Interface) {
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
fn hasVtable(instance: *const runtime.Instance) callconv(hot) bool {
    return @intFromPtr(instance.vtable) -% 1 < (1 << 48) - 1;
}

/// The object the value in the slot at `slot` is the main world's wrapper of, when it implements `Interface`: a place of the
/// call's HandleScope that a read lent (ffi.MemberRead `.lent`). Null for anything else.
pub fn lentObject(comptime Interface: type, isolate: *ffi.Isolate, slot: usize) ?*runtime.Instance {
    switch (layout.lentWrapped(isolate, slot)) {
        .none => return null,
        .node => |node_slot| {
            const node = nodeOfSlot(node_slot orelse return null) catch return null;
            return if (nodeImplements(Interface, node)) @constCast(node.instance()) else null;
        },
        .object => |link| {
            const object = stateOfLink(Interface, link) catch return null;
            return if (isMainWorlds(link, object.instance)) @constCast(object.instance) else null;
        },
    }
}

/// The node whose wrapper slot `slot` is; not one that is not registered.
///
/// [ruling lean1-5], [ruling bind621-2]: in every build, the one word a use after free would show in - the node's owner
/// - is read and tested before anything else of the node is (NodeBase.ownerIsAddress). An anchor is severed before its
/// node is freed, so it never fails; it is the net for the day that stops being the rule. Six instructions.
pub fn nodeOfSlot(slot: *layout.NodeSlot) callconv(hot_union) AskGeneric!*const NodeBase {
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
fn textToWrite(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, index: c_int, place: u1) callconv(hot_union) AskGeneric!*dom.CallText {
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

/// Argument `index`, an optional `unsigned long`: null where the call has none, or undefined. (WebIDL 3.2.4.6: modulo 2^32.)
inline fn optionalNumber(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) AskGeneric!?u32 {
    if (layout.argumentCount(info) <= index) return null;
    if (layout.smiArgument(info, index)) |given| return @bitCast(given);
    return if (layout.nullishArgument(isolate, info, index) == .undefined) null else try largeNumber(info, index);
}

/// ... a number that is no small integer: `NodeFilter.SHOW_ALL`, 2^32 - 1, is one.
noinline fn largeNumber(info: *const ffi.FunctionCallbackInfo, index: c_int) AskGeneric!u32 {
    var read: ffi.ArgumentRead = undefined;
    var none: [1]u8 = undefined;
    ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &none, none.len);
    // Any other is the generic callback's to convert.
    if (read.kind != .number or !(read.number >= 0 and read.number <= std.math.maxInt(u32)) or @trunc(read.number) != read.number) return error.AskGeneric;
    return @intFromFloat(read.number);
}

/// What `read` answers with where it can.
pub fn Payload(comptime read: anytype) type {
    const Result = @typeInfo(@TypeOf(read)).@"fn".return_type.?;
    return if (@typeInfo(Result) == .error_union) @typeInfo(Result).error_union.payload else Result;
}

/// Whether a direct member's result `T` is one world's script's own, which no other world is answered with: a value that the
/// script gave, or an observable array.
fn isScripts(comptime T: type) bool {
    return T == runtime.JSValue or T == engine.KeptValue or T == *engine.ObservableArray;
}

/// Whether a direct member's result is one world's: a platform object, by its wrapper, or a value of script's.
pub fn returnsWrapper(comptime Result: type) bool {
    if (isScripts(Result)) return true;
    return switch (@typeInfo(Result)) {
        .error_union => |failable| returnsWrapper(failable.payload),
        .optional => |nullable| returnsWrapper(nullable.child),
        .pointer => |pointer| pointer.size == .one,
        else => false,
    };
}

/// The result `instance`, an object of any kind: a node by its own slot, another by its main-world record, a Window by the global it is
/// bound to.
inline fn setObject(info: *const ffi.FunctionCallbackInfo, instance: *const runtime.Instance) AskGeneric!Left {
    if (instance.vtable.counted != null) {
        const slot = node_wrappers.slotOfInstance(@constCast(instance)) orelse return error.AskGeneric;
        return if (layout.returnNodeWrapper(info, @ptrCast(slot))) .nothing else .wrapperOf(@constCast(instance));
    }
    const record = wrapper_cache.mainRecordOf(instance) orelse return .wrapperOf(@constCast(instance));
    if (record.bits.boxed) try returnGlobal(info, instance) else if (!layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
    return .nothing;
}

/// The result `window`, a realm's Window, whose one wrapper is that realm's global (conversions.zig windowProxyOrNull). One whose realm
/// ended has none, and a global of another kind is no Window: the generic conversion's.
inline fn returnGlobal(info: *const ffi.FunctionCallbackInfo, window: *const runtime.Instance) AskGeneric!void {
    if (!window.ctx.hasEngine()) return error.AskGeneric;
    const global = dom.window_globals.boundGlobal(@constCast(window)) orelse return error.AskGeneric;
    if (!layout.returnHandle(info, @ptrCast(@alignCast(global)))) return error.AskGeneric;
}

/// The result `text`, put together for the call: a text in two parts (dom.JoinedText), or all that is in a range
/// (dom.range_contents.Joined). A longer one than `longest_joined` is the generic callback's.
noinline fn returnJoined(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, text: anytype) AskGeneric!Left {
    // The buffer, with ReleaseSafe's 0xAA fill off for its declaration only (interface.zig `keyBufferNote`).
    @setRuntimeSafety(false);
    var buffer: [longest_joined]u8 = undefined;
    return returnJoinedIn(&buffer, isolate, info, text);
}

fn returnJoinedIn(buffer: *[longest_joined]u8, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, text: anytype) AskGeneric!Left {
    if (text.len() > buffer.len) return error.AskGeneric;
    binding_plumbing.returnText(isolate, info, text.copy(buffer));
    return .nothing;
}

const longest_joined = 1024;

/// The result `value`, one that a script gave the object, or that stands for none: BORROWED.
inline fn setValue(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, value: runtime.JSValue) AskGeneric!Left {
    switch (value) {
        .undefined => {},
        .null => layout.returnNull(isolate, info),
        .boolean => |given| layout.returnBool(isolate, info, given),
        .number => |number| layout.returnNumber(info, number),
        .string => |text| binding_plumbing.returnText(isolate, info, text.data),
        .handle => |held| if (!layout.returnHandle(info, @ptrCast(@alignCast(held.ptr)))) return error.AskGeneric,
        .instance => |instance| return setObject(info, instance),
    }
    return .nothing;
}

/// The result as the call's return value, and what is left to do: nothing, or the wrapper of an object that has none.
pub fn setResult(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, value: anytype) callconv(hot_union) AskGeneric!Left {
    switch (@TypeOf(value)) {
        // V8 starts the return slot at undefined (builtins, Generate_CallApiCallbackImpl).
        void => {},
        bool => layout.returnBool(isolate, info, value),
        u8, u16, i16, i32, u32 => layout.returnInteger(info, value),
        f32, f64 => layout.returnNumber(info, value),
        ?*const NodeBase, ?*NodeBase => if (value) |node| {
            if (!layout.returnNodeWrapper(info, &node.wrapper)) return .wrapperOf(node.registeredInstance() orelse return error.AskGeneric);
        } else layout.returnNull(isolate, info),
        ?*const runtime.Instance, ?*runtime.Instance => if (value) |instance| return setObject(info, instance) else layout.returnNull(isolate, info),
        runtime.JSValue => return setValue(isolate, info, value),
        // The same, or the place of the receiver's that has it.
        engine.KeptValue => switch (value) {
            .value => |given| return setValue(isolate, info, given),
            .in_place => |place| switch (place) {
                inline 0...3 => |field| layout.returnReceiverField(info, field),
                else => return error.AskGeneric,
            },
        },
        // An observable array that the object has made (WebIDL 3.10), by the engine's name of it: its Proxy.
        *engine.ObservableArray => if (!observable_array.returnTo(info, value)) return error.AskGeneric,
        []const u8 => binding_plumbing.returnText(isolate, info, value),
        ?[]const u8 => if (value) |text| binding_plumbing.returnText(isolate, info, text) else layout.returnNull(isolate, info),
        dom.JoinedText => {
            if (value.second.len == 0) {
                binding_plumbing.returnText(isolate, info, value.first);
                return .nothing;
            }
            return returnJoined(isolate, info, value);
        },
        dom.range_contents.Joined => return returnJoined(isolate, info, &value),
        // WebIDL 3.2.18: an enumeration's value is its string.
        else => |T| if (comptime @typeInfo(T) == .@"enum") binding_plumbing.returnText(isolate, info, T.idl_values[@backingInt(value)]) else @compileError("a direct member cannot return " ++ @typeName(T)),
    }
    return .nothing;
}
