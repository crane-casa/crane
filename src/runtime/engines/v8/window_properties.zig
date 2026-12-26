//! WindowProperties Exotic Object
//!
//! Per WebIDL §3.7.4, the WindowProperties object is a special "named properties object"
//! inserted into the prototype chain:
//!
//! Window instance → Window.prototype → WindowProperties → EventTarget.prototype → Object.prototype
//!
//! This object has special exotic behavior:
//! - [[SetPrototypeOf]]: Always returns false for any value except current prototype
//! - [[PreventExtensions]]: Always returns false
//! - [[DefineOwnProperty]]: Always returns false
//! - [[Set]]: ordinary, so false where the receiver is the object itself (it ends in [[DefineOwnProperty]])
//! - [[Delete]]: Always returns false
//! - [[GetOwnProperty]]: Returns named elements (elements with id/name attributes)
//! - [[Get]]: Returns named elements through [[GetOwnProperty]]
//! - [[HasProperty]]: Returns true if named element exists
//! - [[OwnPropertyKeys]]: Returns supported property names + Symbol.toStringTag
//!
//! The WindowProperties object also has @@toStringTag = "WindowProperties" so that
//! Object.prototype.toString.call(windowProperties) returns "[object WindowProperties]".
//!
//! ## Where it comes from
//!
//! It is the prototype object of a function template of its own (`templateFor`),
//! from which Window's inherits and which inherits from EventTarget's, so that V8
//! makes the whole chain, each object with the next one behind it. An object made
//! apart had to be put in between when the realm was there already, and
//! Window.prototype had to let that happen: V8 makes an object refuse another
//! prototype only as it makes it of a template (ObjectTemplate::SetImmutableProto).
//! So a page could do the same to the prototype object of its Window, which is one
//! of the chain that Web IDL makes immutable (3.7.3; GitHub #1099).
//!
//! Native property interceptors, not a Proxy, answer for it: HTML 7.3.3 and 7.3.4
//! from any realm.
//!
//! ## Named Property Lookup (HTML §7.4.3.3)
//!
//! Window's named getter and supported property names are IDL (`getter
//! object (DOMString name)`): the interceptors ask Window's generated
//! interface, `interfaces.Window.call_getter` and `isSupportedPropertyName`,
//! as any caller reaches a type (src/webidl/AGENTS.md, the impls boundary).

const std = @import("std");
const invariant = @import("invariant");
const v8 = @import("ffi.zig");
const helpers = @import("helpers.zig");
const runtime = @import("runtime");
const Window = @import("interfaces").Window;
const context_manager = @import("context_manager.zig");
const conv = @import("conversions.zig");
const external_references = @import("external_references.zig");

/// The name that the template is registered by: no interface's.
pub const template_name = "WindowProperties";

/// `isolate`'s template whose prototype object is a realm's named properties object
/// (template_registry.zig, as an interface's): made with Window's, of which it is
/// the parent, or taken back from the snapshot with that
/// (interface_bindings.snapshot_templates). `event_target` is the template it
/// inherits from.
pub fn templateFor(isolate: *v8.Isolate, event_target: *v8.FunctionTemplate) *v8.FunctionTemplate {
    const template_registry = @import("template_registry.zig");
    if (template_registry.getTemplateForIsolate(template_name, isolate)) |made| return made;
    const made = makeTemplate(isolate, event_target);
    template_registry.register(template_name, made, isolate);
    return made;
}

fn makeTemplate(isolate: *v8.Isolate, event_target: *v8.FunctionTemplate) *v8.FunctionTemplate {
    const tpl = v8.v8_FunctionTemplate_New(isolate, null, null).?;
    // The template keeps its class name; the handle is ours.
    const name = v8.v8_String_NewFromUtf8(isolate, template_name, template_name.len).?;
    defer v8.v8_String_Dispose(name);
    v8.v8_FunctionTemplate_SetClassName(tpl, name);

    // WebIDL 3.7.4 "create a named properties object", step 2: "Let proto be
    // ... the interface prototype object for the inherited interface" -
    // EventTarget.prototype.
    v8.v8_FunctionTemplate_Inherit(tpl, event_target);

    const object_tpl = v8.v8_FunctionTemplate_PrototypeTemplate(tpl);
    defer v8.v8_ObjectTemplate_Dispose(object_tpl);

    // No internal field: the object is wrapped with its realm's GlobalAnchor
    // (`attach`), which names its Window - Blink's
    // SetupWindowPrototypeChain gives WindowProperties the window's native
    // info the same way (local_window_proxy.cc 434-437). Every API object
    // carries the CppHeap pointer Object::Wrap sets (V8 js-objects.tq,
    // JSAPIObjectWithEmbedderSlots / JSSpecialObject `cpp_heap_wrappable`), so
    // the named lookups find the right Window whichever realm asks
    // (`iframe.contentWindow.someName`), and the realm's end severs it with
    // the anchor's one clear().

    // Register native property interceptors with definer callback
    // Using SetNamedPropertyHandlerWithDefiner to intercept Object.defineProperty
    // IMPORTANT: Use kNonMasking so named properties don't shadow built-in Window properties
    // This matches Chromium's WindowProperties configuration
    v8.v8_ObjectTemplate_SetNamedPropertyHandlerWithDefiner(
        object_tpl,
        namedPropertyGetter,
        namedPropertySetter,
        namedPropertyQuery,
        namedPropertyDeleter,
        namedPropertyEnumerator,
        namedPropertyDefiner,
        namedPropertyDescriptor,
        // Symbols too: one is refused as a string is, where the object or its
        // prototype chain has no property of it (`refuse`).
        .kNonMasking,
    );

    // Array-index property names reach the same named steps (the indexed
    // callbacks below). No enumerator: [[OwnPropertyKeys]] lists no named
    // property.
    v8.v8_ObjectTemplate_SetIndexedPropertyHandlerWithDefiner(
        object_tpl,
        indexedPropertyGetter,
        indexedPropertySetter,
        indexedPropertyQuery,
        indexedPropertyDeleter,
        null,
        indexedPropertyDefiner,
        indexedPropertyDescriptor,
    );

    // Its @@toStringTag, "WindowProperties": { [[Writable]]: false,
    // [[Enumerable]]: false, [[Configurable]]: true }. The template gives it:
    // an object that is there refuses one more (`refuse`).
    if (v8.v8_Symbol_GetToStringTag(isolate)) |tag| {
        defer v8.v8_Value_Dispose(@ptrCast(tag));
        v8.v8_ObjectTemplate_SetWithAttributes(object_tpl, @ptrCast(tag), @ptrCast(name), 1 | 2); // ReadOnly, DontEnum
    }

    // 3.7.4: its [[SetPrototypeOf]] is SetImmutablePrototype's.
    v8.v8_ObjectTemplate_SetImmutableProto(object_tpl);

    return tpl;
}

/// Give the named properties object of `context`, a Window's realm that is being
/// made, its Window: it is wrapped with the realm's GlobalAnchor, so the realm's
/// global must be attached first (realm_global.attach). The global has it on its
/// chain since it was made, of Window's instance template or of the snapshot's
/// context that was (protocol_realms.createWindowRealm, protocol_worlds.makeWorldRealm).
pub fn attach(isolate: *v8.Isolate, context: *v8.Context) void {
    // Every handle below is owned and released on the way out: each points into
    // `context`, and one leaked per context kept every page and frame alive.
    // realm-global: the realm is being made: its WindowProxy is its own
    const global = v8.v8_Context_Global(context) orelse return;
    defer v8.v8_Object_Dispose(global);
    // Reading `Window` builds its interface object, and with it what the
    // template does not carry of Window.prototype, which a script reaches
    // without reading `Window` (interface.zig materializeInterfaceObject).
    const window_key = v8.v8_String_NewFromUtf8(isolate, "Window", 6) orelse return;
    defer v8.v8_String_Dispose(window_key);
    const window_ctor_val = v8.v8_Object_Get(global, context, @ptrCast(window_key)) orelse return;
    defer v8.v8_Value_Dispose(window_ctor_val);
    const window_ctor: *v8.Object = helpers.asObject(window_ctor_val) orelse return;
    const proto_key = v8.v8_String_NewFromUtf8(isolate, "prototype", 9) orelse return;
    defer v8.v8_String_Dispose(proto_key);
    const window_proto_val = v8.v8_Object_Get(window_ctor, context, @ptrCast(proto_key)) orelse return;
    defer v8.v8_Value_Dispose(window_proto_val);
    const window_proto = helpers.asObject(window_proto_val) orelse return;
    const wp_val = v8.v8_Object_GetPrototypeV2(window_proto) orelse return;
    defer v8.v8_Value_Dispose(wp_val);
    const wp = helpers.asObject(wp_val) orelse return;

    // V8 gives the prototype object of every function template its `constructor`
    // (api-natives.cc CreateApiFunction). This one is no interface's, and has
    // @@toStringTag alone beside its names (WebIDL 3.7.4).
    const constructor_key = v8.v8_String_NewFromUtf8(isolate, "constructor", 11) orelse return;
    defer v8.v8_String_Dispose(constructor_key);
    _ = v8.v8_Object_Delete(wp, context, @ptrCast(constructor_key));

    // Its Window: the realm's anchor (Blink: SetNativeInfo on WindowProperties).
    if (context_manager.globalAnchorOf(context)) |anchor| v8.v8_GlobalAnchor_WrapObject(anchor, wp);
}

// ============================================================================
// Named Property Handler Callbacks
// ============================================================================

/// The Window whose named properties these are: the instance of the
/// GlobalAnchor the holder - this WindowProperties object, an interceptor's
/// holder is the object it is installed on - is wrapped with (`attach`).
/// Null once the realm's end cleared the anchor: answer nothing. Never the
/// CURRENT context's Window, which would answer `iframe.contentWindow.x`
/// from the parent's document - nor, for a realm whose WindowProxy went on,
/// the NEW Window: an old realm's named access reaches its own
/// WindowProperties, whose anchor is the old realm's.
fn getWindowInstanceFromHolder(info: *const v8.PropertyCallbackInfo) ?*runtime.Instance {
    const ptr = v8.v8_PropertyCallbackInfo_HolderGlobalAnchorInstance(info) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

/// Get the current context for WindowProperties operations
/// The current context, as an owned `Global<Context>`: the caller disposes
/// it. A leaked one keeps its page's whole native context alive.
fn getContextFromHolder(info: *const v8.PropertyCallbackInfo) ?*v8.Context {
    const isolate = info.getIsolate();
    return v8.v8_Isolate_GetCurrentContext(isolate);
}

/// Convert V8 Name to native string
fn nameToNative(_: *v8.Isolate, name: *v8.Name, buf: []u8) ?[]const u8 {
    return helpers.nameToUtf8(name, buf);
}

/// Named property getter - [[Get]] for WindowProperties
fn namedPropertyGetter(
    property: *v8.Name,
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var name_buf: [256]u8 = undefined;
    const name = nameToNative(info.getIsolate(), property, &name_buf) orelse return .kNo;
    return getNamed(info, name);
}

/// [[Get]] for the property name `name` (a string key, or an array index
/// written as its decimal string).
fn getNamed(info: *const v8.PropertyCallbackInfo, name: []const u8) v8.Intercepted {
    const isolate = info.getIsolate();
    const window = getWindowInstanceFromHolder(info) orelse return .kNo;

    // Undefined: no supported property name (Window.call_getter).
    const js_val = Window.call_getter(window, runtime.DOMString.initInterned(name)) catch return .kNo;
    if (js_val != .undefined) {
        // HTML 7.1.3.3's access report check for a name the named getter
        // answers (Chromium reports "named"; access-reporting/
        // property-named-getter: an iframe's name and an element's id, never
        // a global or a missing name).
        @import("protocol_realms.zig").reportWindowAccess(window, "named");
        // Acquired only on this path: every early return above would leak it.
        const context = getContextFromHolder(info) orelse return .kNo;
        defer v8.v8_Context_Dispose(context);
        // NOT released: for an element `toV8Value` hands back the wrapper
        // cache's own handle, not a copy - ownership is the conversion's, not
        // the type's - and releasing it freed the cache's entry under it.
        // A value the binding could not make - a wrapper its cache could not
        // record - is the [[Get]]'s error (lane traceerr1), never a name
        // answered as absent.
        const value = conv.toV8Value(runtime.JSValue, isolate, context, js_val) catch |err| {
            // Any other failure answers the name absent, as before.
            if (!conv.isValueNotMade(err)) return .kNo;
            conv.throwWebIDLError(isolate, @errorName(err));
            return .kYes;
        };
        info.setReturnValue(value);
        return .kYes;
    }

    return .kNo;
}

/// [[DefineOwnProperty]] and [[Delete]] "return false" (WebIDL 3.7.4.2 and
/// 3.7.4.3), for each key; and [[Set]], which is ordinary, does where the
/// receiver is the object itself, since it ends in [[DefineOwnProperty]] - the
/// one case V8 asks a setter for. V8 does what a false answer is to the
/// operation: Reflect's functions return it, sloppy code goes on, and strict
/// code and Object.defineProperty throw a TypeError. It checks that a refused
/// operation which throws has thrown (interface.zig refuseDefine), so that one
/// is thrown here.
///
/// The one key that is not refused is the object's own, @@toStringTag, which
/// is configurable: V8 asks no interceptor about a property that the object
/// has, unless the interceptor masks, and a masking one would run at each
/// lookup of a member that every window inherits. (The tag's definition and
/// deletion fail WPT webidl/ecmascript-binding/
/// window-named-properties-object.html's [[DefineOwnProperty]] and [[Delete]],
/// as in Chrome; Firefox and Safari have a proxy there.)
fn refuse(info: anytype, comptime message: [:0]const u8) v8.Intercepted {
    if (comptime @TypeOf(info) == *const v8.PropertyCallbackInfoBoolean) info.setFalse() else info.setReturnValueBool(false);
    if (info.shouldThrowOnError()) conv.throwTypeError(info.getIsolate(), message);
    return .kYes;
}

const refused_set = "Cannot set a property of a window's named properties object";
const refused_delete = "Cannot delete a property of a window's named properties object";
const refused_define = "Cannot define a property of a window's named properties object";

/// Named property setter - [[Set]] for WindowProperties
fn namedPropertySetter(
    _: *v8.Name,
    _: *v8.Value,
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_set);
}

/// Named property query - [[HasProperty]] for WindowProperties
fn namedPropertyQuery(
    property: *v8.Name,
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var name_buf: [256]u8 = undefined;
    const name = nameToNative(info.getIsolate(), property, &name_buf) orelse return .kNo;
    return queryNamed(info, name);
}

/// [[HasProperty]] for the property name `name` (see getNamed).
fn queryNamed(info: *const v8.PropertyCallbackInfo, name: []const u8) v8.Intercepted {
    const isolate = info.getIsolate();
    const window = getWindowInstanceFromHolder(info) orelse return .kNo;

    if (Window.isSupportedPropertyName(window, runtime.DOMString.initInterned(name)) catch false) {
        const attributes = v8.v8_Integer_New(isolate, 2); // DontEnum
        defer v8.v8_Value_Dispose(@ptrCast(attributes));
        info.setReturnValue(@ptrCast(attributes));
        return .kYes;
    }
    return .kNo;
}

/// Named property deleter - [[Delete]] for WindowProperties
fn namedPropertyDeleter(
    _: *v8.Name,
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_delete);
}

/// Named property definer - [[DefineOwnProperty]] for WindowProperties
fn namedPropertyDefiner(
    _: *v8.Name,
    _: *const v8.PropertyDescriptor,
    info: *const v8.PropertyCallbackInfoBoolean,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_define);
}

/// Named property enumerator - [[OwnPropertyKeys]] for WindowProperties
///
/// Per WebIDL §3.7.4, the named properties object (WindowProperties) has special
/// [[OwnPropertyKeys]] behavior that differs from regular legacy platform objects:
///
/// "The [[OwnPropertyKeys]] internal method of a named properties object O takes
/// no arguments and returns a normal completion containing a List of property keys.
/// It performs the following steps when called:
///   1. Return « @@toStringTag »."
///
/// This means WindowProperties should return ONLY Symbol.toStringTag as an own key.
/// Named properties are accessible via [[Get]] but are NOT enumerated as own properties.
/// This is why Object.getOwnPropertyNames(wp) returns [] and Reflect.ownKeys(wp)
/// returns only [Symbol.toStringTag].
fn namedPropertyEnumerator(
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) void {
    if (comptime external_references.names_only) external_references.called(@src());
    const isolate = info.getIsolate();

    // Per WebIDL §3.7.4: [[OwnPropertyKeys]] returns only « @@toStringTag »
    // We return an EMPTY array for string property names.
    // V8 will add Symbol.toStringTag separately since it was defined on the object.
    // The named properties are NOT own properties - they're accessed via interceptors
    // but don't appear in [[OwnPropertyKeys]].
    const arr = v8.v8_Array_New(isolate, 0);
    // Created in the current context: a leaked handle to it would keep the
    // whole page alive.
    defer v8.v8_Array_Dispose(arr);
    info.setReturnValue(@ptrCast(arr));
}

/// Named property descriptor callback
fn namedPropertyDescriptor(
    property: *v8.Name,
    info: *const v8.PropertyCallbackInfo,
) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var name_buf: [256]u8 = undefined;
    const name = nameToNative(info.getIsolate(), property, &name_buf) orelse return .kNo;
    return describeNamed(info, name);
}

/// [[GetOwnProperty]] for the property name `name` (see getNamed).
fn describeNamed(info: *const v8.PropertyCallbackInfo, name: []const u8) v8.Intercepted {
    const isolate = info.getIsolate();
    const window = getWindowInstanceFromHolder(info) orelse return .kNo;

    const js_val = Window.call_getter(window, runtime.DOMString.initInterned(name)) catch return .kNo;
    if (js_val != .undefined) {
        const context = getContextFromHolder(info) orelse return .kNo;
        defer v8.v8_Context_Dispose(context);
        // Not released - see namedPropertyGetter.
        // As getNamed (lane traceerr1).
        const borrowed_val = conv.toV8Value(runtime.JSValue, isolate, context, js_val) catch |err| {
            if (!conv.isValueNotMade(err)) return .kNo;
            conv.throwWebIDLError(isolate, @errorName(err));
            return .kYes;
        };
        // An element's wrapper is the wrapper cache's, held WEAKLY: hold it
        // before the descriptor and its keys allocate, which can collect it
        // (docs/lessons/architecture-a-weakly-held-wrapper-dies-at-the-next-allocation.md).
        const val = v8.v8_Global_Clone(borrowed_val) orelse return .kNo;
        defer v8.v8_Global_Dispose(val);
        const desc = v8.v8_Object_New(isolate) orelse return .kNo;
        defer v8.v8_Object_Dispose(desc);
        setDescriptorField(isolate, context, desc, "value", val);
        const yes: *v8.Value = @ptrCast(v8.v8_Boolean_New(isolate, true) orelse return .kNo);
        defer v8.v8_Value_Dispose(yes);
        const no: *v8.Value = @ptrCast(v8.v8_Boolean_New(isolate, false) orelse return .kNo);
        defer v8.v8_Value_Dispose(no);
        setDescriptorField(isolate, context, desc, "writable", yes);
        setDescriptorField(isolate, context, desc, "enumerable", no);
        setDescriptorField(isolate, context, desc, "configurable", yes);
        info.setReturnValue(@ptrCast(desc));
        return .kYes;
    }
    return .kNo;
}

// ============================================================================
// Indexed Property Handler Callbacks
// ============================================================================
//
// WebIDL 3.7.4's named properties object answers every PROPERTY NAME - a
// string - and an array index is one ("0".."4294967294"): `<div id=0>` and
// `<iframe name=3>` are named properties too. V8 sends integer keys to
// indexed interceptors only, so the named handler above never saw them, and
// `Object.getPrototypeOf(Window.prototype)[0]` read undefined while Chrome,
// Firefox and Safari answer the element (html/browsers/the-window-object/
// window-indexed-access-vs-named-access.html, 10/10 in all three). These
// run the same named steps with the index written as its decimal string.
// The global's own indexed interceptor (context_manager, the WindowProxy's
// child navigables) answers first: an index it has no child for reaches the
// prototype chain, and here.

/// `index` as its decimal string, in `buf`.
fn indexName(index: u32, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{index}) catch |err| invariant.unexpected(err, @src());
}

/// WebIDL's named property visibility algorithm (3.9.7) steps 2 and 4-5 for
/// the array-index name `name`: hidden when the named properties object has
/// a real own property of that name, or an object on its [[Prototype]] chain
/// does (`w.Object.prototype[0] = 20` makes wp[0] read 20:
/// window-named-properties-object.html's visibility subtests). The named
/// handler gets this from V8's non-masking flag, which indexed handlers do
/// not take.
fn indexHidden(info: *const v8.PropertyCallbackInfo, name: []const u8) bool {
    var units: [10]u16 = undefined;
    for (name, 0..) |c, i| units[i] = c;
    return v8.v8_LegacyPlatformObject_NamedPropertyState(@ptrCast(info), &units, @intCast(name.len)) != 0;
}

/// WebIDL's named property visibility algorithm (3.9.7) for the array-index
/// name `name`, in its order: step 1, "if P is not a supported property name
/// of O, then return false", first - the common case, every `window[i]` past
/// the child navigables, answered by Window's lookup alone - and the walk of
/// steps 2 and 4-5 (`indexHidden`) only for a name that exists (lane blk3's
/// focused cost window, 2026-11-18: walking it first cost each such miss
/// about 90 ns).
fn indexVisible(info: *const v8.PropertyCallbackInfo, name: []const u8) bool {
    const window = getWindowInstanceFromHolder(info) orelse return false;
    if (!(Window.isSupportedPropertyName(window, runtime.DOMString.initInterned(name)) catch false)) return false;
    return !indexHidden(info, name);
}

fn indexedPropertyGetter(index: u32, info: *const v8.PropertyCallbackInfo) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var buf: [10]u8 = undefined;
    const name = indexName(index, &buf);
    if (!indexVisible(info, name)) return .kNo;
    return getNamed(info, name);
}

fn indexedPropertyQuery(index: u32, info: *const v8.PropertyCallbackInfo) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var buf: [10]u8 = undefined;
    const name = indexName(index, &buf);
    if (!indexVisible(info, name)) return .kNo;
    return queryNamed(info, name);
}

fn indexedPropertyDescriptor(index: u32, info: *const v8.PropertyCallbackInfo) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    var buf: [10]u8 = undefined;
    const name = indexName(index, &buf);
    if (!indexVisible(info, name)) return .kNo;
    return describeNamed(info, name);
}

fn indexedPropertySetter(_: u32, _: *v8.Value, info: *const v8.PropertyCallbackInfo) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_set);
}

fn indexedPropertyDeleter(_: u32, info: *const v8.PropertyCallbackInfo) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_delete);
}

fn indexedPropertyDefiner(_: u32, _: *const v8.PropertyDescriptor, info: *const v8.PropertyCallbackInfoBoolean) callconv(.c) v8.Intercepted {
    if (comptime external_references.names_only) external_references.called(@src());
    return refuse(info, refused_define);
}

/// `desc[key] = value`, releasing the key handle it makes.
fn setDescriptorField(isolate: *v8.Isolate, context: *v8.Context, desc: *v8.Object, comptime key: []const u8, value: *v8.Value) void {
    const key_str = v8.v8_String_NewFromUtf8(isolate, key.ptr, key.len) orelse return;
    defer v8.v8_String_Dispose(key_str);
    _ = v8.v8_Object_Set(desc, context, @ptrCast(key_str), value);
}

/// The callbacks of the named properties object's template, by name, for the
/// table that V8 reads the snapshot by (external_references.zig).
pub fn registerExternalReferences() void {
    inline for (.{
        "namedPropertyGetter",
        "namedPropertySetter",
        "namedPropertyQuery",
        "namedPropertyDeleter",
        "namedPropertyEnumerator",
        "namedPropertyDefiner",
        "namedPropertyDescriptor",
        // And the indexed ones (array-index property names).
        "indexedPropertyGetter",
        "indexedPropertyQuery",
        "indexedPropertyDescriptor",
        "indexedPropertySetter",
        "indexedPropertyDeleter",
        "indexedPropertyDefiner",
    }) |name| external_references.register("window_properties." ++ name, @intFromPtr(&@field(@This(), name)));
}
