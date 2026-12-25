//! Implementation for HTMLScriptElement interface
//!
//! Spec: https://html.spec.whatwg.org/multipage/scripting.html#the-script-element
//! HTML Standard §4.12.1
//!
//! The script element allows authors to include dynamic script and data blocks
//! in their documents. This implementation handles the internal state required
//! for script preparation and execution per the HTML specification.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLScriptElement = interfaces.HTMLScriptElement;

const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;

pub const State = HTMLScriptElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
};

// The script element's processing-model state - its type and result, and the
// flags "prepare the script element" reads and sets - and the DOM's steps for
// script elements are those of an SVG script too: html.script_element_owner's,
// which keeps one state per element, from when it is needed to the element's
// end.
const Scripts = @import("html").script_element_owner.Owner(HTMLScriptElement, .html_script_element, .ofQuiet(Stepped, attributeChangeSteps, changesQuietly));

pub const InternalState = Scripts.InternalState;

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    Scripts.install(.html);
    @import("html").script_execution.installFetchHooks();
    // And a connected one whose src is set prepares itself again.
    dom_module.attribute_change_steps.install("script", InternalState.node_steps.attribute_changed.?);
}

/// HTMLScriptElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    Scripts.deinitOwn(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

// =============================================================================
// Content Attribute Reflection Helpers
// Spec: https://html.spec.whatwg.org/multipage/dom.html#reflecting-content-attributes-in-idl-attributes
// =============================================================================

// The element's attributes, read in place (dom.element_data, which Element
// installs) and written through Element's own algorithms
// (dom.element_attributes), where "handle attribute changes" runs.
const element_data = @import("dom").element_data;
const element_attributes = @import("dom").element_attributes;

/// Set content attribute `name` - DOM "set an attribute value", the setter
/// steps of a reflected attribute - so the change is observed like any other.
fn setContentAttribute(instance: *runtime.Instance, name: []const u8, value: runtime.DOMString) !void {
    try element_attributes.set(instance, name, value.asSlice(), .{});
}

/// Check if a boolean content attribute exists (presence = true)
fn hasBooleanAttribute(instance: *runtime.Instance, name: []const u8) bool {
    const data = element_data.of(instance) orelse return false;
    return element_data.hasAttribute(data, name);
}

/// Set or remove a boolean attribute (presence = true, absence = false)
fn setBooleanAttribute(instance: *runtime.Instance, name: []const u8, value: bool) !void {
    if (value) {
        // Set the attribute with empty value (presence means true)
        try setContentAttribute(instance, name, runtime.DOMString.initEmpty());
    } else {
        // HTML 2.6.1 "delete the content attribute": DOM "remove an attribute
        // by namespace and local name" given null and `name`.
        element_attributes.remove(instance, null, name);
    }
}

// =============================================================================
// IDL Attribute Implementations - Content Attribute Reflection
// =============================================================================

/// Getter for src
/// HTML 2.6.1 URL getter. The Trusted Types binding override calls this
/// accessor directly rather than emitting a ReflectURL fallback.
pub fn get_src(instance: *runtime.Instance) anyerror!runtime.USVString {
    return dom_module.reflection.get(runtime.USVString, instance, src_reflection);
}

const src_reflection: dom_module.reflection.Spec = .{ .name = "src", .url = true };

/// `src`, a direct member (codegen direct_members.zig), as a [ReflectURL] attribute is.
pub const direct_src = dom_module.reflection.Direct(runtime.USVString, src_reflection).read;

/// Getter for async
/// Spec: [CEReactions] attribute boolean async;
/// Special behavior: returns the "force async" flag OR the async attribute.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-async
pub fn get_async(instance: *runtime.Instance) anyerror!bool {
    // Per spec: The async IDL attribute controls whether the element will execute
    // asynchronously or not. If the element's "force async" flag is set, then,
    // on getting, the async IDL attribute must return true, and on setting,
    // the "force async" flag must first be unset...
    if (Scripts.forcesAsync(instance)) return true;
    return hasBooleanAttribute(instance, "async");
}

/// Getter for crossOrigin
/// Spec: [CEReactions] attribute DOMString? crossOrigin;
/// Reflects the crossorigin content attribute (limited to known values).
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return dom_module.reflection.getEnumerated(?runtime.DOMString, instance, .{
        .name = "crossorigin",
        .keywords = &.{ "anonymous", "use-credentials" },
        .missing = null,
        .invalid = "anonymous",
    });
}

/// Getter for referrerPolicy
/// Spec: [CEReactions] attribute DOMString referrerPolicy;
/// Reflects the referrerpolicy content attribute.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom_module.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "referrerpolicy",
        .keywords = dom_module.reflection.referrer_policy_keywords,
    });
}

/// Getter for fetchPriority
/// Spec: [CEReactions] attribute DOMString fetchPriority;
/// Reflects the fetchpriority content attribute.
pub fn get_fetchPriority(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom_module.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "fetchpriority",
        .keywords = &.{ "high", "low", "auto" },
        .missing = "auto",
        .invalid = "auto",
    });
}

/// Getter for text
/// Spec: [CEReactions] attribute DOMString text;
/// Returns the child text content (concatenation of all Text node descendants).
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-text
pub fn get_text(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // "On getting, it must return this element's child text content": the
    // data of its Text children, in tree order - not its descendants', and
    // not the source it was last prepared with, which the children may have
    // changed since (script-text.html's "Getter").
    //
    // Spec: https://dom.spec.whatwg.org/#concept-child-text-content
    // The binding frees the returned string with the context's allocator.
    const allocator = instance.ctx.allocator;
    var result = std.ArrayListUnmanaged(u8).empty;
    errdefer result.deinit(allocator);

    var child = interfaces.Node.get_firstChild(instance) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) {
        const node_type = interfaces.Node.get_nodeType(c) catch continue;
        // A CDATASection is a Text node.
        if (node_type != interfaces.Node.get_TEXT_NODE() and node_type != interfaces.Node.get_CDATA_SECTION_NODE()) continue;
        var data = try interfaces.CharacterData.get_data(c);
        defer data.deinit(allocator);
        try result.appendSlice(allocator, data.asSlice());
    }

    if (result.items.len == 0) return runtime.DOMString.initEmpty();
    return runtime.DOMString.initOwned(try result.toOwnedSlice(allocator));
}

/// Setter for src - Trusted Types 4.1.2.5:
/// [CEReactions] attribute (TrustedScriptURL or USVString) src;
pub fn set_src(instance: *runtime.Instance, value: typedefs.TrustedScriptURLOrUSVString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. "Let value be the result of calling get trusted type compliant
    // string with TrustedScriptURL, this's relevant global object, the given
    // value, HTMLScriptElement src, and script."
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script_url, instance, value, "HTMLScriptElement src");
    defer allocator.free(compliant);
    // 2. "Set this's src content attribute to value."
    try setContentAttribute(instance, "src", runtime.DOMString.initInterned(compliant));
}

/// Setter for async
/// Spec: [CEReactions] attribute boolean async;
/// Special behavior: first unsets the "force async" flag.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-async
pub fn set_async(instance: *runtime.Instance, value: bool) anyerror!void {
    // Per spec: On setting, the "force async" flag must first be unset...
    Scripts.clearForceAsync(instance);
    try setBooleanAttribute(instance, "async", value);
}

/// Setter for crossOrigin
/// Spec: [CEReactions] attribute DOMString? crossOrigin;
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |v| {
        try setContentAttribute(instance, "crossorigin", v);
    } else {
        // Setting to null removes the attribute
        element_attributes.remove(instance, null, "crossorigin");
    }
}

/// Setter for referrerPolicy
/// Spec: [CEReactions] attribute DOMString referrerPolicy;
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "referrerpolicy", value);
}

/// Setter for fetchPriority
/// Spec: [CEReactions] attribute DOMString fetchPriority;
pub fn set_fetchPriority(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "fetchpriority", value);
}

/// Setter for text - Trusted Types 4.1.2.4:
/// [CEReactions] attribute (TrustedScript or DOMString) text;
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-text
pub fn set_text(instance: *runtime.Instance, value: typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. "Let value be the result of calling get trusted type compliant
    // string with TrustedScript, this's relevant global object, the given
    // value, HTMLScriptElement text, and script."
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, value, "HTMLScriptElement text");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to the given value" - before the
    // children change, whose steps may prepare the script.
    try setScriptText(instance, compliant);
    // 3. "String replace all with the given value within this."
    //
    // Caching alone is not enough. "Prepare the script element" step 5 takes
    // its source from the element's CHILD TEXT CONTENT, and step 6 returns
    // early when that is empty and there is no src - so `s.text = "..."`
    // followed by an insert produced a script the preparation algorithm
    // considered blank and refused to run. "String replace all" is what puts a
    // Text child there, and `Node.set_textContent` is that algorithm.
    try interfaces.Node.set_textContent(instance, runtime.DOMString.initInterned(compliant));

    // Still cached, because `get_text` reads the cache and `runClassicScript`
    // takes its source from it rather than re-walking the children.
    if (Scripts.stateOf(instance)) |state| try state.cacheSourceText(compliant);
}

/// Trusted Types 4.1.2.1: set the script text slot to a copy of `text`.
fn setScriptText(instance: *runtime.Instance, text: []const u8) !void {
    const state = Scripts.stateOf(instance) orelse return;
    try state.script_text.set(instance.ctx.allocator, text);
}

/// Getter for innerText - Trusted Types 4.1.2.2: "Return the result of
/// running get the text steps with this" - HTMLElement's.
pub fn get_innerText(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return interfaces.HTMLElement.get_innerText(instance);
}

/// Setter for innerText - Trusted Types 4.1.2.2:
/// [CEReactions] attribute (TrustedScript or [LegacyNullToEmptyString] DOMString) innerText;
pub fn set_innerText(instance: *runtime.Instance, value: typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. Get trusted type compliant string with TrustedScript, this's
    // relevant global object, the given value, "HTMLScriptElement
    // innerText", and "script".
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, value, "HTMLScriptElement innerText");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to value."
    try setScriptText(instance, compliant);
    // 3. "Run set the inner text steps with this and value" - HTMLElement's.
    try interfaces.HTMLElement.set_innerText(instance, runtime.DOMString.initInterned(compliant));
}

/// Getter for textContent - Trusted Types 4.1.2.3: "Return the result of
/// running get text content with this" - Node's.
pub fn get_textContent(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return interfaces.Node.get_textContent(instance);
}

/// Setter for textContent - Trusted Types 4.1.2.3:
/// [CEReactions] attribute (TrustedScript or DOMString)? textContent;
pub fn set_textContent(instance: *runtime.Instance, value: ?typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // "If the given value is null, act as if it was the empty string."
    const given: typedefs.TrustedScriptOrDOMString = value orelse .{ .domstring = runtime.DOMString.initEmpty() };
    // 1. Get trusted type compliant string with TrustedScript, this's
    // relevant global object, the given value, "HTMLScriptElement
    // textContent", and "script".
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, given, "HTMLScriptElement textContent");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to value."
    try setScriptText(instance, compliant);
    // 3. "Run set text content with this and value" - Node's.
    try interfaces.Node.set_textContent(instance, runtime.DOMString.initInterned(compliant));
}

/// Operation: supports (static method)
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-supports
///
/// The static supports(type) method steps are:
/// 1. If type is "classic", then return true.
/// 2. If type is "module", then return true.
/// 3. If type is "importmap", then return true.
/// 4. If type is "speculationrules", then return true.
/// 5. Return false.
///
/// Note: The type argument has to exactly match these values; we do not perform
/// an ASCII case-insensitive match.
pub fn call_static_supports(instance: *runtime.Instance, @"type": runtime.DOMString) anyerror!bool {
    _ = instance; // Static method - instance not used

    const type_str = @"type".asSlice();

    // Step 1: If type is "classic", return true
    if (std.mem.eql(u8, type_str, "classic")) {
        return true;
    }

    // Step 2: If type is "module", return true
    if (std.mem.eql(u8, type_str, "module")) {
        return true;
    }

    // Step 3: If type is "importmap", return true
    if (std.mem.eql(u8, type_str, "importmap")) {
        return true;
    }

    // Step 4: If type is "speculationrules", return true
    if (std.mem.eql(u8, type_str, "speculationrules")) {
        return true;
    }

    // Step 5: Return false
    return false;
}

// =============================================================================
// Script Preparation and Execution Algorithms
// HTML Standard §4.12.1.1
// =============================================================================

// =============================================================================
// Attribute change steps
// =============================================================================

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { blocking, async, src };

/// Whether a change of `name` is the element's own affair (dom.attribute_change_steps TypeSteps.quiet): a source that comes prepares no script
/// that is in no document, and what has no state blocks no rendering.
fn changesQuietly(instance: *runtime.Instance, name: Stepped) bool {
    return switch (name) {
        .async => true,
        .src => !(instance_bridge.getNodeBase(instance) orelse return false).is_connected,
        .blocking => Scripts.madeState(instance) == null,
    };
}

/// The attribute change steps HTML defines for script elements, and the
/// force-async rule that rides on the same event.
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
/// "1. If namespace is not null, then return.
///  2. If localName is src and element is connected, then run the script HTML
///     element post-connection steps, given element."
/// "When an async attribute is added to a script element el, the user agent
///  must set el's force async to false."
///
/// Only when src is SET: removing it prepares nothing. The spec text reads
/// "src" with no condition on the value, but the review of whatwg/html PR
/// 10188 that wrote these steps settled on "set or changed", which is what
/// browsers do and what remove-src-attr-prepare-a-script.html asserts:
/// preparing on a removal would run a connected, unstarted script's inline
/// text.
///
/// A script inserted with an invalid type, or with no src and no text, is
/// connected and not yet started; setting its src afterwards is what runs it
/// (change-src-attr-prepare-a-script.html, execution-timing/023.html).
fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    // Installed for the local name "script", which an SVG script shares; the
    // steps are the HTML script element's.
    if (!Scripts.is(element)) return;

    // Step 1, "If namespace is not null, then return": the names of `Stepped` are in none.

    // HTML 3.1.6: changing blocking so the element is no longer potentially
    // render-blocking removes it. Adding a token never retroactively blocks.
    // An implicit parser classic blocker keeps blocking after token removal.
    if (name == .blocking and
        !@import("html").script_execution.isPotentiallyRenderBlocking(element))
    {
        dom_module.document_rendering.unblock(element);
    }

    if (name == .async and old_value == null and value != null) {
        Scripts.clearForceAsync(element);
    }

    // Step 2, for a src that is set.
    if (name != .src or value == null) return;
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    // The post-connection steps.
    Scripts.prepareUnlessParsers(element);
}
