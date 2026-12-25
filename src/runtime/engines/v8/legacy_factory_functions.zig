//! WebIDL [LegacyFactoryFunction]: `Image()`, `Audio()` and `Option()`.
//!
//! Each is its own function object (WebIDL 3.7.2 "legacy factory
//! functions"), not an alias of the interface object. The interface objects
//! are [HTMLConstructor]s, so `new HTMLImageElement()` throws - and while
//! `Image` was registered as that same function, so did `new Image()`, which
//! turned every page that builds one at top level into a harness ERROR
//! ("Illegal invocation").
//!
//! The function object F: its steps throw a TypeError when NewTarget is
//! undefined, convert the arguments, and run the factory's steps in F's realm
//! (a built-in function runs in its own realm, so "the current global object"
//! is F's global); `length` is the number of required arguments (0 for all
//! three), `name` is the identifier, and `prototype` is the interface
//! prototype object, {writable: false, enumerable: false, configurable:
//! false}. F is a property of the global, {writable: true, enumerable:
//! false, configurable: true}.
//!
//! The factories' steps are HTML's (4.8.4.1 Image, 4.8.11.1 Audio, 4.10.10
//! Option) and reach the DOM only through interfaces.
//!
//! WebIDL's steps make the object by "internally create a new object
//! implementing the interface" with NewTarget: its prototype is
//! NewTarget.prototype - or, when that is not an object, the interface
//! prototype object of GetFunctionRealm(NewTarget) - so `class CustomImage
//! extends Image {}` constructs a CustomImage (`applyNewTargetPrototype`;
//! webidl/ecmascript-binding/legacy-factor-function-subclass.window.js,
//! Chrome 157, Firefox 160 and Safari 27.2 pass 1/1). HTML's steps create the
//! element with "create an element", which gives it the interface prototype;
//! the binding then gives its wrapper NewTarget's.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("ffi.zig");
const conv = @import("conversions.zig");
const interface = @import("interface.zig");
const binding_plumbing = @import("binding_plumbing.zig");
const context_manager = @import("context_manager.zig");
const isolate_templates = @import("isolate_templates.zig");
const layout = @import("v8_layout.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const protocol_agents = @import("protocol_agents.zig");

const Kind = enum { image, audio, option };

const Factory = struct {
    name: []const u8,
    interface: []const u8,
    kind: Kind,
};

const factories = [_]Factory{
    .{ .name = "Image", .interface = "HTMLImageElement", .kind = .image },
    .{ .name = "Audio", .interface = "HTMLAudioElement", .kind = .audio },
    .{ .name = "Option", .interface = "HTMLOptionElement", .kind = .option },
};

/// Every callback a snapshot may hold must be an external reference.
pub fn registerExternalReferences() void {
    const ext_refs = @import("external_references.zig");
    inline for (factories) |factory| {
        ext_refs.registerPointer(@intFromPtr(&Callback(factory).callback));
    }
}

/// Define each factory on `context`'s global, eagerly - in a realm that
/// exposes its interface (a worker's global has no HTMLImageElement, so no
/// Image). A Window realm has them as lazy constructs instead
/// (interface_bindings.constructs, `make`).
pub fn install(isolate: *v8.Isolate, context: *v8.Context) void {
    // realm-global: the realm is being made: its WindowProxy is its own
    const global = v8.v8_Context_Global(context) orelse return;
    defer v8.v8_Object_Dispose(global);

    inline for (factories) |factory| installOne(isolate, context, global, factory);
}

fn installOne(isolate: *v8.Isolate, context: *v8.Context, global: *v8.Object, comptime factory: Factory) void {
    const iface_key = v8.v8_String_NewFromUtf8(isolate, factory.interface.ptr, @intCast(factory.interface.len)) orelse return;
    defer v8.v8_String_Dispose(iface_key);
    const iface_value = v8.v8_Object_Get(global, context, @ptrCast(iface_key)) orelse return;
    defer v8.v8_Value_Dispose(iface_value);
    if (!v8.v8_Value_IsObject(iface_value)) return;
    const function = make(factory.name, isolate, context, @ptrCast(iface_value)) orelse return;
    defer v8.v8_Function_Dispose(function);
    const name = v8.v8_String_NewFromUtf8(isolate, factory.name.ptr, @intCast(factory.name.len)) orelse return;
    defer v8.v8_String_Dispose(name);
    _ = v8.v8_Object_DefineProperty(global, context, @ptrCast(name), @ptrCast(function), true, false, true);
}

/// The [LegacyFactoryFunction] `name` (Image, Audio or Option) made in
/// `context`, whose `prototype` is `interface_object`'s - its interface's
/// interface prototype object (WebIDL 3.7.2: the legacy factory function's
/// "prototype" property, { [[Writable]]: false, [[Enumerable]]: false,
/// [[Configurable]]: false }). OWNED, or null for another name or when it
/// could not be made. The interface object is BORROWED.
pub fn make(comptime name: []const u8, isolate: *v8.Isolate, context: *v8.Context, interface_object: *v8.Function) ?*v8.Function {
    const factory = comptime for (factories) |f| {
        if (std.mem.eql(u8, f.name, name)) break f;
    } else @compileError("no legacy factory function " ++ name);
    const proto_key = v8.v8_String_NewFromUtf8(isolate, "prototype", 9) orelse return null;
    defer v8.v8_String_Dispose(proto_key);
    const proto = v8.v8_Object_Get(@ptrCast(interface_object), context, @ptrCast(proto_key)) orelse return null;
    defer v8.v8_Value_Dispose(proto);

    const function = v8.v8_Context_MemberFunction(context, v8.MemberFunction.of(.{
        .kind = .constructor,
        .name = factory.name,
        .callback = Callback(factory).callback,
    })) orelse return null;
    _ = v8.v8_Object_DefineProperty(@ptrCast(function), context, @ptrCast(proto_key), proto, false, false, false);
    return function;
}

fn Callback(comptime factory: Factory) type {
    const kind = factory.kind;
    return struct {
        fn callback(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
            if (comptime kind == .image) if (answerImage(info)) return;
            const isolate = info.getIsolate();
            const context = info.getFunctionCreationContext() orelse return;
            defer v8.v8_Context_Dispose(context);

            // WebIDL: "If NewTarget is undefined, then throw a TypeError."
            if (!info.isConstructCall()) {
                binding_plumbing.refuseConstruction(isolate, context, factory.name, binding_plumbing.without_new);
                return;
            }

            // "Let document be the current global object's associated Document."
            const document = documentOf(context) orelse {
                conv.throwTypeErrorFromContext(isolate, context, "Illegal constructor");
                return;
            };

            const element = construct(kind, isolate, context, info, document) catch |err| {
                if (err != error.ExceptionPending) conv.throwWebIDLErrorFromContext(isolate, context, @errorName(err));
                return;
            };
            // The element's wrapper as the wrap answers it is BORROWED: the
            // node's wrapper slot, a droppable reference (v8_NodeWrapper_Attach)
            // that nothing else holds yet - the wrapper is new, unmodified and
            // reached by nothing. NewTarget's steps below allocate on the V8
            // heap (the "prototype" key, the Get, a getter's script), and a
            // young-generation collection there reclaims the wrapper and
            // empties that very slot (NodeWrapperRootsHandler::ResetRoot):
            // v8_Object_GetPrototypeV2 then read an empty handle - the
            // production runner's trap on 20,000 `new Image()` in
            // crane/fx1-responsive-create-amplified-cost.html (lane crashfx1).
            // So it is held at once, by a handle of our own, until V8 has the
            // return value - as adoptExistingWrapperIn holds a cached wrapper,
            // and as Blink's generated constructors, legacy factory functions
            // included, hold the new wrapper in a v8::Local from
            // AssociateWithWrapper to V8SetReturnValue
            // (third_party/blink/renderer/bindings/scripts/bind_gen/interface.py
            // make_constructor_function_def, chromium main read 2026-11-29;
            // docs/lessons/architecture-a-borrowed-wrapper-is-droppable-read-it-before-the-next-allocation.md).
            // A wrap that failed - its agent's node wrappers ended - is the
            // construction's error, thrown, never a construct call that
            // answers nothing (lane traceerr1, ruling traceerr1-4); the
            // element is still ours alone. No test makes it fail: a node's
            // wrap uses no wrapper cache, and it fails only after
            // engine.releaseNodeWrappers, when the agent runs no more script.
            const borrowed = conv.instanceToV8Checked(isolate, element) catch |err| {
                element.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(element));
                conv.throwWebIDLErrorFromContext(isolate, context, @errorName(err));
                return;
            };
            if (v8.v8_Value_IsUndefined(borrowed)) {
                // The element could not be wrapped: the undefined is the
                // conversion's own, and the element is still ours alone.
                v8.v8_Value_Dispose(borrowed);
                element.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(element));
                return;
            }
            const wrapper = v8.v8_Global_Clone(borrowed) orelse return;
            defer v8.v8_Global_Dispose(wrapper);
            switch (applyNewTargetPrototype(info, wrapper, isolate, context, factory.interface)) {
                // NewTarget's realm could not be told (a revoked Proxy): that
                // exception.
                .threw => return,
                .has_it => if (comptime kind == .image) learnImage(info, isolate, context, element),
                .given => {},
            }
            info.setReturnValue(wrapper);
        }
    };
}

/// WebIDL 3.8 "internally create a new object implementing the interface"
/// with NewTarget, steps 3.2-3.3, for the object a factory made: the prototype
/// of the receiver V8 made for the call (interface.settleReceiverPrototype).
/// `new Image()` (NewTarget the factory, whose prototype IS the interface
/// prototype object) changes nothing: `has_it`. `threw`: an exception is
/// pending.
fn applyNewTargetPrototype(
    info: *const v8.FunctionCallbackInfo,
    wrapper: *v8.Value,
    isolate: *v8.Isolate,
    context: *v8.Context,
    comptime interface_name: []const u8,
) enum { has_it, given, threw } {
    if (!v8.v8_Value_IsObject(wrapper)) return .given;
    const receiver = info.getThis();
    defer v8.v8_Object_Dispose(receiver);
    if (!interface.settleReceiverPrototype(info, receiver, isolate, context, interface_name)) return .threw;
    const prototype = v8.v8_Object_GetPrototypeV2(receiver) orelse return .given;
    defer v8.v8_Value_Dispose(prototype);
    if (v8.v8_Object_GetPrototypeV2(@ptrCast(wrapper))) |current| {
        defer v8.v8_Value_Dispose(current);
        if (v8.v8_Value_StrictEquals(current, prototype)) return .has_it;
    }
    _ = v8.v8_Object_SetPrototypeV2(@ptrCast(wrapper), context, prototype);
    return .given;
}

/// The steps of `new Image()` as the realm's last one had them (`learnImage`): the element is a copy of what "create an
/// element" gives in the Window's document for `img` (dom.prepared_elements), and its wrapper one of the realm's prepared
/// object of the interface (plain_node_wrap.zig). The sizes, when the call has any, are integers; every other argument's
/// conversion is the callback's. False, with nothing done, for any other call.
///
/// The object V8 made for the call says of which factory it is and that nothing is special about NewTarget: its map is the
/// one those of `new Image()` have in this realm, and in no other. A subclass's has its own, another NewTarget's too, an
/// isolated world's. The document is asked of the Window each time: the one a frame starts with is replaced under it.
fn answerImage(info: *const v8.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const object = layout.constructed(info) orelse return false;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    const last = storage.last_call orelse return false;
    if (last.image.map != layout.mapOf(object)) return false;
    const teardown = storage.deferred_teardown orelse return false;
    var sizes: [image_sizes.len]?u32 = @splat(null);
    const given = layout.argumentCount(info);
    if (given > sizes.len) return false;
    for (sizes[0..@intCast(given)], 0..) |*size, at| {
        const index: c_int = @intCast(at);
        // An `unsigned long` of a small integer is its value modulo 2^32.
        if (layout.smiArgument(info, index)) |integer| size.* = @bitCast(integer) else if (layout.nullishArgument(isolate, info, index) != .undefined) return false;
    }
    const window: *runtime.Instance = @ptrCast(@alignCast(last.image.window.?));
    const table: *plain_node_wrap.Table = @ptrCast(@alignCast(last.image.table.?));
    if (comptime builtin.mode == .debug) auditImage(info, window);
    const document = interfaces.Window.get_document(window) catch return false;
    const node = dom.prepared_elements.make(dom.node_base.ofState(document.state), image_place) orelse return false;
    const element = node.instanceOfNew();
    inline for (image_sizes, sizes) |name, size| if (size) |number| setNumberAttribute(element.ctx.allocator, element, name, number) catch {
        dom.node_creation.destroyUninserted(element);
        return false;
    };
    if (plain_node_wrap.wrapIn(table, isolate, node, element, .in_a_callback) == null) {
        dom.node_creation.destroyUninserted(element);
        return false;
    }
    invariant.assert(layout.returnNodeWrapper(info, &node.wrapper), @src());
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    // The binding's exit, with the result set and nothing of the call in use (dom_algorithm.leaveToScript).
    teardown.returnToScript();
    return true;
}

/// Debug builds: the call is of the realm that `window` is of.
fn auditImage(info: *const v8.FunctionCallbackInfo, window: *const runtime.Instance) void {
    const context = info.getFunctionCreationContext() orelse invariant.fail(@src(), "the factory of a realm that ended was known");
    defer v8.v8_Context_Dispose(context);
    invariant.assert(context_manager.getWindowForContext(context) == window, @src());
}

/// The callback answered `new Image()`, the call `info` is, with `element`, and nothing was special about it: the next one
/// of its realm may be answered by `answerImage`. `context` is the factory's own.
fn learnImage(info: *const v8.FunctionCallbackInfo, isolate: *v8.Isolate, context: *v8.Context, element: *runtime.Instance) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const object = layout.constructed(info) orelse return;
    // Not an isolated world's factory, whose elements have their wrappers in that world.
    if (!layout.runsInContext(info, @ptrCast(@alignCast(element.ctx.engine_ctx orelse return)))) return;
    const window = context_manager.getWindowForContext(context) orelse return;
    const table = plain_node_wrap.openTable(isolate, element.ctx) orelse return;
    if (storage.last_call == null) storage.last_call = v8.v8_Isolate_LastCall(isolate);
    const last = storage.last_call orelse return;
    last.image = .{ .map = layout.mapOf(object), .window = window, .table = table };
}

/// The attributes that the arguments of `new Image(width, height)` are the values of.
const image_sizes = [_][]const u8{ "width", "height" };

/// What `img` is among the names of the elements that a document prepares.
const image_place = blk: {
    @setEvalBranchQuota(100_000);
    break :blk @backingInt(dom.prepared_elements.placeIn(.html, "img").?);
};

/// The associated Document of `context`'s realm's own Window, as the realm's creator recorded it; null for a realm that has
/// ended or has none. Not the Window that the context's global object leads to: that object is the browsing context's
/// WindowProxy, which stands for the window of the document that is active now.
fn documentOf(context: *v8.Context) ?*runtime.Instance {
    const window = context_manager.getWindowForContext(context) orelse return null;
    return interfaces.Window.get_document(window) catch null;
}

/// Argument `index`, or null when it was not passed or is undefined - both
/// mean "not given" for an optional argument (WebIDL 3.7.x overload
/// resolution treats a trailing undefined as missing).
fn argument(info: *const v8.FunctionCallbackInfo, index: c_int) ?*v8.Value {
    if (index >= info.length()) return null;
    const value = info.get(index);
    if (v8.v8_Value_IsUndefined(value)) {
        v8.v8_Value_Dispose(value);
        return null;
    }
    return value;
}

fn construct(comptime kind: Kind, isolate: *v8.Isolate, context: *v8.Context, info: *const v8.FunctionCallbackInfo, document: *runtime.Instance) !*runtime.Instance {
    const allocator = document.ctx.allocator;
    return switch (kind) {
        .image => {
            // Image(optional unsigned long width, optional unsigned long height):
            // the arguments are converted before the steps run.
            const width = try optionalUnsignedLong(context, argument(info, 0));
            const height = try optionalUnsignedLong(context, argument(info, 1));

            // Step 2: create an element given document, "img", and the HTML namespace.
            const img = try createElement(document, "img");
            errdefer img.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(img));
            // Steps 3-4: set an attribute value for width and for height.
            if (width) |w| try setNumberAttribute(allocator, img, "width", w);
            if (height) |h| try setNumberAttribute(allocator, img, "height", h);
            return img;
        },
        .audio => {
            // Audio(optional DOMString src)
            var src = try optionalString(allocator, isolate, context, argument(info, 0));
            defer if (src) |*s| s.deinit(allocator);

            const audio = try createElement(document, "audio");
            errdefer audio.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(audio));
            // Step 3: set an attribute value using "preload" and "auto".
            try interfaces.Element.call_setAttribute(audio, runtime.DOMString.initInterned("preload"), .{ .domstring = runtime.DOMString.initInterned("auto") });
            // Step 4: if src is given, set an attribute value using "src".
            if (src) |s| try interfaces.Element.call_setAttribute(audio, runtime.DOMString.initInterned("src"), .{ .domstring = s });
            return audio;
        },
        .option => {
            // Option(optional DOMString text = "", optional DOMString value,
            //        optional boolean defaultSelected = false,
            //        optional boolean selected = false)
            var text = try optionalString(allocator, isolate, context, argument(info, 0));
            defer if (text) |*s| s.deinit(allocator);
            var value = try optionalString(allocator, isolate, context, argument(info, 1));
            defer if (value) |*s| s.deinit(allocator);
            const default_selected = optionalBoolean(isolate, argument(info, 2));
            const selected = optionalBoolean(isolate, argument(info, 3));

            const option = try createElement(document, "option");
            errdefer option.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(option));
            // Step 3: if text is not the empty string, append a new Text node
            // whose data is text.
            if (text) |t| {
                if (t.asSlice().len > 0) {
                    const node = try interfaces.Document.call_createTextNode(document, t);
                    _ = try interfaces.Node.call_appendChild(option, node);
                }
            }
            // Step 4: if value is given, set an attribute value using "value".
            if (value) |v| try interfaces.Element.call_setAttribute(option, runtime.DOMString.initInterned("value"), .{ .domstring = v });
            // Step 5: if defaultSelected is true, set an attribute value using
            // "selected" and the empty string.
            if (default_selected) try interfaces.Element.call_setAttribute(option, runtime.DOMString.initInterned("selected"), .{ .domstring = runtime.DOMString.initEmpty() });
            // Step 6: set selectedness to `selected` - "even if defaultSelected
            // is true" - and nothing else: the option stays clean, so a later
            // change of its `selected` content attribute still reaches its
            // selectedness (the `selected` IDL setter would make it dirty).
            // No IDL member does this alone: the hook HTMLOptionElement
            // installs in dom.form_controls.
            try dom.form_controls.setOptionSelectedness(option, selected);
            return option;
        },
    };
}

/// "Creating an element given document, `local_name`, and the HTML namespace", which `document.createElement()` is not in a
/// document that is no HTML: an SVG page's `new Image()` is an HTML element.
fn createElement(document: *runtime.Instance, comptime local_name: []const u8) !*runtime.Instance {
    const Options = @typeInfo(@TypeOf(interfaces.Document.call_createElementNS)).@"fn".param_types[3].?;
    return interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned(@import("infra").namespaces.HTML_NAMESPACE), runtime.DOMString.initInterned(local_name), Options.notPassed());
}

/// "Set an attribute value" with a number: its decimal representation.
fn setNumberAttribute(allocator: std.mem.Allocator, element: *runtime.Instance, comptime name: []const u8, number: u32) !void {
    var buffer: [10]u8 = undefined;
    const digits = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch |err| invariant.unexpected(err, @src());
    var value = try runtime.DOMString.initDupe(allocator, digits);
    defer value.deinit(allocator);
    try interfaces.Element.call_setAttribute(element, runtime.DOMString.initInterned(name), .{ .domstring = value });
}

fn optionalUnsignedLong(context: *v8.Context, value: ?*v8.Value) !?u32 {
    const v = value orelse return null;
    defer v8.v8_Value_Dispose(v);
    return try conv.fromV8UnsignedLong(context, v);
}

fn optionalString(allocator: std.mem.Allocator, isolate: *v8.Isolate, context: *v8.Context, value: ?*v8.Value) !?runtime.DOMString {
    const v = value orelse return null;
    defer v8.v8_Value_Dispose(v);
    return try conv.fromV8Value(runtime.DOMString, allocator, isolate, context, v);
}

fn optionalBoolean(isolate: *v8.Isolate, value: ?*v8.Value) bool {
    const v = value orelse return false;
    defer v8.v8_Value_Dispose(v);
    return conv.fromV8Boolean(isolate, v);
}
