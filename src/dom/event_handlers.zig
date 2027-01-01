//! HTML event handlers (8.1.8.1): the event handler IDL attributes' getter
//! and setter steps, and the event handler map they act on, which is
//! EventTarget's.
//!
//! Every attribute of type EventHandler, OnErrorEventHandler or
//! OnBeforeUnloadEventHandler has the same getter and setter steps, so its
//! generated accessor runs them here (`value`, `setValue`) unless the impl
//! implements it (src/webidl/codegen/writer.zig, `isEventHandlerAttribute`).
//! WebKit's generator does the same: CodeGeneratorJS.pm's IsEventHandlerType
//! branch emits `eventHandlerAttribute(...)`, and its implementation classes
//! declare nothing per attribute.
//!
//! The map itself is EventTarget's state, reached through the steps it
//! installs once, at process start (its installHooks). A node's is a field
//! of its rare block, which Node's teardown frees: `releaseNodeListeners`
//! is the step Node's impl runs first.
//!
//! An event handler content attribute makes an "internal raw uncompiled
//! handler" (`setRaw`), which "getting the current value of the event
//! handler" compiles on first use (`compileRaw`). Element owns attributes and the
//! compiling, so it installs that step (`installRawCompiler`).
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-idl-attributes
//!
//! lint-impls: hook for EventTarget, Element
const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const Hook = @import("hook.zig").Hook;
const Known = @import("hook.zig").Known;
const event_listener_list = @import("event_listener_list.zig");
const EventTypeKey = event_listener_list.Key;

/// An event handler IDL attribute's value (EventHandler, OnErrorEventHandler,
/// OnBeforeUnloadEventHandler: nullable callback function types), as the
/// binding converts it and as the getter returns it - BORROWED: a value the
/// setter is given is the binding's for the call (EventTarget keeps a hold of
/// its own), and one the getter returns is the map's own hold.
pub const HandlerValue = ?runtime.BorrowedCallbackFunction;

pub const Implementation = struct {
    get: *const fn (*runtime.Instance, []const u8) HandlerValue,
    set: *const fn (*runtime.Instance, []const u8, HandlerValue) anyerror!void,
    /// `set` for a direct member (`DirectSetter`), or error.AskGeneric with nothing done.
    set_directly: ?*const fn (*runtime.Instance, EventTypeKey, HandlerValue) error{AskGeneric}!void = null,
    /// Make the handler for the event type an internal raw uncompiled
    /// handler, and activate it.
    set_raw: ?*const fn (*runtime.Instance, []const u8, RawSource) anyerror!void = null,
    /// The event handler content attribute was removed: deactivate the
    /// handler it set - the main world's (`deactivateForContentAttribute`).
    deactivate_content_attribute: ?*const fn (*runtime.Instance, []const u8) void = null,
    erase: *const fn (*runtime.Instance) void,
    /// Whether the target's event listener list holds a listener that is not
    /// removed - an activated event handler's included.
    has_listeners: *const fn (*runtime.Instance) bool,
    /// A node's teardown: release its event listener list - what each
    /// listener owns, then the list's block - while its NodeBase and its
    /// rare block still stand (`releaseNodeListeners`).
    release_node_listeners: ?*const fn (*runtime.Instance) void = null,
    /// `listen` and `unlisten`.
    listen: ?*const fn (*runtime.Instance, []const u8, *const event_listener_list.Native) anyerror!event_listener_list.Id = null,
    unlisten: ?*const fn (*runtime.Instance, event_listener_list.Id) void = null,
};

// process-wide: hook table written once at process start by EventTarget.installHooks (B0); comptime in B9
var implementation: Known(Implementation) = .init(null);

/// What compiling a raw uncompiled handler came to.
pub const RawCompile = union(enum) {
    /// Scripting is disabled for the element's document (it still has no
    /// browsing context): the handler stays raw, and its value is null.
    scripting_disabled,
    /// Compilation failed or was blocked. An error reporter may have set a
    /// replacement; otherwise the handler remains null and activated.
    settled,
    /// The function and its document callback context, OWNED by the caller.
    compiled: engine.CallbackFunction,
};

/// Element's "getting the current value of the event handler" step 3 for a
/// raw uncompiled handler of `target` for an event type: compile the body (the
/// content attribute) in the element's document and return its owned value.
pub const RawCompiler = *const fn (target: *runtime.Instance, event_type: []const u8, source: RawSource) RawCompile;

/// HTML's internal raw uncompiled handler body and source location. Borrowed
/// at the hook boundary; EventTarget clones it into the handler map. The
/// stored body cannot be reconstructed from the current attribute: CSP may
/// reject a replacement, and a body/frameset's Window handler outlives that
/// element. Like WebKit's JSLazyEventListener, it keeps no origin-element ptr.
pub const RawSource = struct {
    body: []const u8,
    url: []const u8,
    lineno: u32 = 0,

    pub fn clone(self: RawSource, allocator: std.mem.Allocator) !RawSource {
        const body = try allocator.dupe(u8, self.body);
        errdefer allocator.free(body);
        return .{ .body = body, .url = try allocator.dupe(u8, self.url), .lineno = self.lineno };
    }

    /// Only a clone owns its slices.
    pub fn deinit(self: RawSource, allocator: std.mem.Allocator) void {
        allocator.free(self.body);
        allocator.free(self.url);
    }
};

// process-wide: a function pointer Element's installHooks writes once at process start, the same for every Browser
var raw_compiler: Hook(?RawCompiler) = .init(null);

/// Install the owner's steps before any Browser exists.
pub fn install(comptime steps: Implementation) void {
    implementation.install(steps);
}

/// Install Element's raw-handler compiling step before any Browser exists.
pub fn installRawCompiler(compiler: RawCompiler) void {
    raw_compiler.install(compiler);
}

/// A node is being torn down - its own deinit, or its Browser's final sweep:
/// EventTarget's part of that for a node, whose event listener list is a
/// field of its rare block (dom.node_rare_data's `event_listeners`; lane
/// nm3) and so must go BEFORE Node's teardown frees that block. Each
/// listener's callback or event handler value is released, with its type's
/// copy, then the list's block; the field reads empty after. Node's impl
/// calls this only for a node that has a list (`NodeBase.hasEventListenerBlock`):
/// nearly none has. A non-node EventTarget's list is in its own State, and
/// goes with EventTarget's own teardown.
pub fn releaseNodeListeners(node: *runtime.Instance) void {
    const steps = implementation.get() orelse return;
    const release = steps.release_node_listeners orelse return;
    release(node);
}

/// The event handler content attribute change steps 5.2-5.6 for an element
/// given `target`: its handler for
/// `event_type` becomes an internal raw uncompiled handler, activated.
pub fn setRaw(target: *runtime.Instance, event_type: []const u8, source: RawSource) !void {
    const steps = implementation.get() orelse return error.NotSupported;
    const set_raw = steps.set_raw orelse return error.NotSupported;
    return set_raw(target, event_type, source);
}

/// The event handler content attribute change steps' "If value is null,
/// deactivate an event handler given eventTarget and name", for an element
/// whose attribute `event_type`'s content attribute was removed: the main
/// world's handler - the one the content attribute sets - whatever world's
/// script removed it (engine section 4.2a; EventTarget keeps a handler per
/// isolated world).
pub fn deactivateForContentAttribute(target: *runtime.Instance, event_type: []const u8) void {
    const steps = implementation.get() orelse return;
    const deactivate = steps.deactivate_content_attribute orelse return;
    deactivate(target, event_type);
}

/// Compile `target`'s raw uncompiled handler for `event_type`
/// (EventTarget's "getting the current value"). With no compiler installed
/// the handler stays raw: nothing can compile it.
pub fn compileRaw(target: *runtime.Instance, event_type: []const u8, source: RawSource) RawCompile {
    const compiler = raw_compiler.get() orelse return .scripting_disabled;
    return compiler(target, event_type, source);
}

/// The event handler event type for the event handler content attribute
/// `name` ("onclick" -> "click"): HTML 8.1.8.2's table, whose four legacy
/// WebKit-prefixed attributes have mixed-case event types. BORROWED from
/// `name`, or static.
pub fn eventTypeOf(name: []const u8) []const u8 {
    invariant.assert(name.len > 2, @src());
    inline for (.{ "onwebkitanimationend", "onwebkitanimationiteration", "onwebkitanimationstart", "onwebkittransitionend" }) |legacy| {
        if (std.mem.eql(u8, name, legacy)) return comptime eventType(legacy);
    }
    return name[2..];
}

/// The event handler IDL attribute getter steps, for the attribute `name`
/// ("onload") read on `this`: the handler's value (BORROWED from the map), or
/// null.
pub fn value(comptime Handler: type, this: *runtime.Instance, comptime name: []const u8) callconv(hot) Handler {
    // 1. Let eventTarget be the result of determining the target of an event
    //    handler given this object and name.
    // 2. If eventTarget is null, then return null.
    const target = targetOf(this, name) orelse return null;
    // 3. Return the result of getting the current value of the event handler
    //    given eventTarget and name. The map is keyed by the event handler
    //    event type (including the legacy mixed-case event types).
    return get(Handler, target, eventType(name));
}

/// The event handler IDL attribute setter steps, for the attribute `name` set
/// on `this` to `handler` (BORROWED for the call).
pub fn setValue(comptime Handler: type, this: *runtime.Instance, comptime name: []const u8, handler: Handler) callconv(hot) !void {
    // 1. Let eventTarget be the result of determining the target of an event
    //    handler given this object and name.
    // 2. If eventTarget is null, then return.
    const target = targetOf(this, name) orelse return;
    // 3. If the given value is null, then deactivate an event handler given
    //    eventTarget and name.
    // 4. Otherwise: set eventHandler's value to the given value, then
    //    activate an event handler given eventTarget and name.
    try set(Handler, target, eventType(name), handler);
}

/// An event handler IDL attribute's setter as a direct member (codegen writer.zig writeHandlerSetters): `setValue`'s steps are the same
/// for every attribute but for these two facts of its name, so the binding has one function for all of them (engines/v8
/// direct_members.zig setHandler).
pub const DirectSetter = struct {
    event_type: EventTypeKey,
    window_reflecting: bool,

    /// `setValue` on `this`, or error.AskGeneric with nothing done: a body's handler that is its Window's is the generic setter's.
    pub fn set(self: *const DirectSetter, this: *runtime.Instance, handler: HandlerValue) error{AskGeneric}!void {
        if (self.window_reflecting and isBodyOrFrameset(this)) return error.AskGeneric;
        const steps = implementation.get() orelse return error.AskGeneric;
        const set_directly = steps.set_directly orelse return error.AskGeneric;
        return set_directly(this, self.event_type, handler);
    }
};

/// The `DirectSetter` of the attribute `name`; none where the impl has a setter of its `own`.
pub fn directSetter(comptime name: []const u8, comptime own: bool) if (own) void else DirectSetter {
    return if (own) {} else comptime .{ .event_type = .of(eventType(name)), .window_reflecting = isWindowReflecting(name) };
}

/// The event type from HTML 8.1.8.2's event handler table. The four legacy
/// WebKit-prefixed attributes use lowercase names but mixed-case event types.
fn eventType(comptime name: []const u8) []const u8 {
    comptime std.debug.assert(name.len > 2 and std.mem.startsWith(u8, name, "on"));
    if (comptime std.mem.eql(u8, name, "onwebkitanimationend")) return "webkitAnimationEnd";
    if (comptime std.mem.eql(u8, name, "onwebkitanimationiteration")) return "webkitAnimationIteration";
    if (comptime std.mem.eql(u8, name, "onwebkitanimationstart")) return "webkitAnimationStart";
    if (comptime std.mem.eql(u8, name, "onwebkittransitionend")) return "webkitTransitionEnd";
    return name[2..];
}

/// "Determining the target of an event handler" for a `name` known at
/// compile time. Step 2 first - it, like step 1, returns eventTarget, so the
/// order is not observable - and it is decided at compile time: a handler
/// that is neither a WindowEventHandlers member nor in the Window-reflecting
/// set is always its own object's, for any receiver.
fn targetOf(this: *runtime.Instance, comptime name: []const u8) callconv(hot) ?*runtime.Instance {
    if (comptime !isWindowReflecting(name)) return this;
    return determineTarget(this, name);
}

/// What codegen keeps of `Interface` for the pages of a tab that emulates touch or a phone (`emulated_properties`; GitHub #145), as rows of
/// `Meta.properties`; none while every page has them. A handler among them is one as a content attribute on every page all the same, so a list of
/// those attributes takes these beside `Meta.properties`: Trusted Types and the Sanitizer read markup by the names, and what is safe on a computer may
/// be shown on a phone. On a computer Chrome 160 and Safari 27.3 run `ontouchend="..."` for the event of a script, Firefox 162 does not.
pub fn emulatedRows(comptime Interface: type) EmulatedRows(Interface) {
    return if (comptime hasEmulatedRows(Interface)) Interface.emulated_properties else .{};
}

/// Whether a page of `realm` has the legacy touch event APIs (Touch Events, "expose legacy touch event APIs").
pub fn touchIsExposed(realm: runtime.Context) bool {
    return realm.emulates.touch or !comptime hasEmulatedRows(interfaces.Document);
}

fn EmulatedRows(comptime Interface: type) type {
    return if (hasEmulatedRows(Interface)) @TypeOf(Interface.emulated_properties) else @TypeOf(.{});
}

fn hasEmulatedRows(comptime Interface: type) bool {
    // hasdecl: codegen writes `emulated_properties` pub into the interfaces and mixins that have such a handler, while its family is off the objects (unshipped_members.zig).
    return @hasDecl(Interface, "emulated_properties");
}

/// The "Window-reflecting body element event handler set", and the attribute
/// members of WindowEventHandlers: the handlers a body or frameset element
/// exposes but whose target is its Window.
pub const window_reflecting = [_][]const u8{
    // Window-reflecting body element event handler set
    "onblur",              "onerror",              "onfocus",
    "onload",              "onresize",             "onscroll",
    // WindowEventHandlers
    "onafterprint",        "onbeforeprint",        "onbeforeunload",
    "onhashchange",        "onlanguagechange",     "onmessage",
    "onmessageerror",      "onoffline",            "ononline",
    "onpagehide",          "onpagereveal",         "onpageshow",
    "onpageswap",          "onpopstate",           "onrejectionhandled",
    "onstorage",           "onunhandledrejection", "onunload",
    // Compat partial HTMLBodyElement. Browser deviation from the Compat
    // text, which leaves it on the body: Blink (html_body_element.h) and
    // Gecko (EventNameList.h, WINDOW_EVENT) forward it to the Window.
    "onorientationchange",
};

/// Whether a body or frameset element's handler `name` is its Window's. One
/// that codegen keeps off the body's object (GitHub #145) is no handler.
pub fn isWindowReflecting(name: []const u8) bool {
    inline for (window_reflecting) |reflecting| {
        if (std.mem.eql(u8, reflecting, name)) return comptime isImplementedOf(interfaces.HTMLBodyElement, reflecting);
    }
    return false;
}

/// Whether the handler `name` of `Interface` is on its objects, on those of some page at least; true for one that is an ancestor's.
fn isImplementedOf(comptime Interface: type, comptime name: []const u8) bool {
    const getter = "get_" ++ name;
    if (!@hasField(@TypeOf(Interface.implemented), getter)) return true;
    for (emulatedRows(Interface)) |row| if (std.mem.eql(u8, row[0], name)) return true;
    return @field(Interface.implemented, getter);
}

/// HTML "determining the target of an event handler": the target of the
/// event handler `name` exposed on `this`, or null when there is none.
/// https://html.spec.whatwg.org/multipage/webappapis.html#determining-the-target-of-an-event-handler
pub fn determineTarget(this: *runtime.Instance, name: []const u8) ?*runtime.Instance {
    // Step 1: "If eventTarget is not a body element or a frameset element,
    // then return eventTarget."
    if (!isBodyOrFrameset(this)) return this;

    // Step 2: "If name is not the name of an attribute member of the
    // WindowEventHandlers interface mixin and the Window-reflecting body
    // element event handler set does not contain name, then return
    // eventTarget."
    if (!isWindowReflecting(name)) return this;

    // Step 3: "If eventTarget's node document is not an active document, then
    // return null." A document is active when it is its window's document.
    const document = (interfaces.Node.get_ownerDocument(this) catch null) orelse return null;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    const shown = interfaces.Window.get_document(window) catch return null;
    if (shown != document) return null;

    // Step 4: "Return eventTarget's node document's relevant global object."
    return window;
}

fn isBodyOrFrameset(this: *runtime.Instance) bool {
    return this.stateAs(interfaces.HTMLBodyElement.State) != null or this.stateAs(interfaces.HTMLFrameSetElement.State) != null;
}

/// Borrow the handler: the map's own hold, or null.
pub fn get(comptime Handler: type, target: *runtime.Instance, event_type: []const u8) callconv(hot) Handler {
    comptime std.debug.assert(Handler == HandlerValue);
    return (implementation.get() orelse return null).get(target, event_type);
}

/// Give the binding's handler value to EventTarget, which keeps a hold of
/// its own, or deactivate it.
pub fn set(comptime Handler: type, target: *runtime.Instance, event_type: []const u8, handler: Handler) callconv(hot) !void {
    comptime std.debug.assert(Handler == HandlerValue);
    const steps = implementation.get() orelse return error.NotSupported;
    return steps.set(target, event_type, handler);
}

/// Whether `target` has an event listener registered: one in its event
/// listener list whose removed is false, an activated event handler's
/// included (XHR send() step 5, "one or more event listeners are registered
/// on this's upload object").
pub fn hasListeners(target: *runtime.Instance) bool {
    const steps = implementation.get() orelse return false;
    return steps.has_listeners(target);
}

/// `native`, a listener of the platform's own, hears the events of the type
/// `event_type` at `target` from now on, where a page's listener would that was
/// added now and does not capture. BORROWED: it stays where it is until
/// `unlisten`, which takes what this gives, or until `target` has ended.
pub fn listen(target: *runtime.Instance, event_type: []const u8, native: *const event_listener_list.Native) !event_listener_list.Id {
    const steps = implementation.get() orelse return error.NotSupported;
    return (steps.listen orelse return error.NotSupported)(target, event_type, native);
}

/// `target`'s listener of the platform's own that `listen` gave `id` for hears
/// nothing any more. Nothing to do where the target has let go of it already
/// (`eraseAll`).
pub fn unlisten(target: *runtime.Instance, id: event_listener_list.Id) void {
    const steps = implementation.get() orelse return;
    (steps.unlisten orelse return)(target, id);
}

/// HTML "erase all event listeners and handlers", including activated IDL
/// event handlers. document.open applies this to its shadow-including tree.
pub fn eraseAll(target: *runtime.Instance) void {
    const steps = implementation.get() orelse return;
    steps.erase(target);
}

test "the window-reflecting set is WindowEventHandlers plus six, and orientationchange" {
    try std.testing.expect(isWindowReflecting("onload"));
    try std.testing.expect(isWindowReflecting("onhashchange"));
    try std.testing.expect(isWindowReflecting("onbeforeunload"));
    // Blink html_body_element.h and Gecko EventNameList.h (WINDOW_EVENT)
    // forward body.onorientationchange to the Window.
    try std.testing.expectEqual(comptime isImplementedOf(interfaces.HTMLBodyElement, "onorientationchange"), isWindowReflecting("onorientationchange"));
    try std.testing.expect(!isWindowReflecting("onclick"));
    try std.testing.expect(!isWindowReflecting("load"));
    // Decided at compile time for a generated accessor's name.
    try std.testing.expect(comptime !isWindowReflecting("onreadystatechange"));
}

test "a content attribute's event type matches its IDL attribute's" {
    try std.testing.expectEqualStrings("click", eventTypeOf("onclick"));
    try std.testing.expectEqualStrings("beforeunload", eventTypeOf("onbeforeunload"));
    try std.testing.expectEqualStrings("webkitAnimationEnd", eventTypeOf("onwebkitanimationend"));
    try std.testing.expectEqualStrings("webkitTransitionEnd", eventTypeOf("onwebkittransitionend"));
}

test "without a compiler a raw handler stays raw" {
    const override = raw_compiler.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: nothing is installed to read it.
    var target: runtime.Instance = undefined;
    try std.testing.expectEqual(RawCompile.scripting_disabled, compileRaw(&target, "click", .{ .body = "", .url = "" }));
}

test "an event handler's event type is its name without on" {
    try std.testing.expectEqualStrings("load", eventType("onload"));
    try std.testing.expectEqualStrings("beforeunload", eventType("onbeforeunload"));
}

test "legacy WebKit handler attributes use mixed-case event types" {
    try std.testing.expectEqualStrings("webkitAnimationEnd", eventType("onwebkitanimationend"));
    try std.testing.expectEqualStrings("webkitAnimationIteration", eventType("onwebkitanimationiteration"));
    try std.testing.expectEqualStrings("webkitAnimationStart", eventType("onwebkitanimationstart"));
    try std.testing.expectEqualStrings("webkitTransitionEnd", eventType("onwebkittransitionend"));
}

test "a handler attribute's direct setter has its type's key, and is none where the impl sets it" {
    const click = directSetter("onclick", false);
    try std.testing.expectEqualStrings("click", click.event_type.bytes);
    try std.testing.expectEqual(EventTypeKey.of("click").static_bits, click.event_type.static_bits);
    try std.testing.expect(!click.window_reflecting);
    const load = directSetter("onload", false);
    try std.testing.expect(load.window_reflecting);
    try std.testing.expectEqualStrings("webkitAnimationEnd", directSetter("onwebkitanimationend", false).event_type.bytes);
    try std.testing.expect(@TypeOf(directSetter("onmessage", true)) == void);
}

test "without an installed implementation a handler reads null and cannot be set" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: nothing is installed to read it.
    var target: runtime.Instance = undefined;
    try std.testing.expect(get(HandlerValue, &target, "click") == null);
    try std.testing.expectError(error.NotSupported, set(HandlerValue, &target, "click", null));
    try std.testing.expectError(error.AskGeneric, directSetter("onclick", false).set(&target, null));
}
