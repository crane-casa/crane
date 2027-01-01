//! Implementation for HTMLAnchorElement interface
//!
//! Spec: https://html.spec.whatwg.org/multipage/text-level-semantics.html#htmlanchorelement
//!
//! HTMLAnchorElement represents the <a> element. It includes HTMLHyperlinkElementUtils
//! mixin for URL decomposition attributes.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const HTMLAnchorElement = interfaces.HTMLAnchorElement;

// The element's attributes, read in place (dom.element_data, which Element
// installs) and written through Element's own algorithms
// (dom.element_attributes), where "handle attribute changes" runs.
const dom = @import("dom");
const element_data = dom.element_data;

pub const State = HTMLAnchorElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

// Its internal state, in its own generated State (`own._internal`): runtime.OwnState.
const utils = @import("webidl").utils;
const Registry = runtime.OwnState(State, InternalState);

/// Internal state for HTMLAnchorElement implementation
/// Stores cached relList DOMTokenList instance
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;

    pub fn deinit(self: *InternalState) void {
        _ = self;
    }
};

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Its activation behaviour: following its hyperlink (dom.activation).
    @import("dom").activation.install(.{ .only_of = &interfaces.HTMLAnchorElement.vtable, .has = &hasActivationBehavior, .run = &runActivationBehavior });
}

/// HTMLAnchorElement's own construction steps: the generated chain runs HTMLElement's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    // Initialize HTMLAnchorElement's own internal state in its own State (runtime.OwnState)
    // The block is the arena's, and `Registry.remove` returns it to the
    // arena. With `set` it was dropped from the map and held to process
    // exit - 904 bytes per discarded element, measured.
    const internal = Registry.createFor(StateType, instance);
    internal.* = .{};
}

/// HTMLAnchorElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    // Clean up its internal state
    if (Registry.get(instance)) |internal| {
        internal.deinit();
    }
    Registry.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// Getter for ping: reflects the ping content attribute.
pub fn get_ping(instance: *runtime.Instance) anyerror!runtime.USVString {
    return reflectGetUsv(instance, "ping");
}

/// Getter for relList
/// Spec: https://html.spec.whatwg.org/multipage/text-level-semantics.html#dom-a-rellist
/// Returns a DOMTokenList reflecting the rel attribute.
pub fn get_relList(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = Registry.get(instance) orelse return error.InvalidState;
    const data = element_data.of(instance) orelse return error.InvalidState;

    // A new DOMTokenList each call: the generated [SameObject] cache is the
    // one copy, made per miss (codegen same_object_children.zig). A second
    // copy here, never freed, kept a list whose first wrap failed for the
    // element's life (lane keptchild1, queue 116).
    // Create a new DOMTokenList
    const token_list = interfaces.DOMTokenList.init(instance.ctx.allocator, instance.ctx) catch return error.OutOfMemory;
    errdefer runtime.gc.releaseOwned(token_list);

    // Initialize with current rel attribute value
    if (element_data.getAttributeByNamespaceAndLocalName(data, null, "rel")) |entry| {
        interfaces.DOMTokenList.set_value(token_list, runtime.DOMString.initInterned(entry.value)) catch return error.OutOfMemory;
    }

    // Associate with this element and the "rel" attribute (DOMTokenList's
    // step, through dom.token_lists)
    try dom.token_lists.associate(token_list, instance, "rel");

    return token_list;
}

/// Getter for text: HTML "the same as the textContent IDL attribute".
pub fn get_text(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return (try interfaces.Node.get_textContent(instance)) orelse runtime.DOMString.initEmpty();
}

/// Getter for referrerPolicy: reflects the referrerpolicy content attribute.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return reflectReferrerPolicy(instance);
}

/// Getter for attributionSourceId
pub fn get_attributionSourceId(instance: *runtime.Instance) anyerror!u32 {
    _ = instance;
    return error.NotImplemented;
}

/// Setter for text: the textContent setter.
pub fn set_text(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    return interfaces.Node.set_textContent(instance, value);
}

/// Setter for referrerPolicy: sets the referrerpolicy content attribute.
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    return reflectSet(instance, "referrerpolicy", value);
}

/// Setter for attributionSourceId
pub fn set_attributionSourceId(instance: *runtime.Instance, value: u32) anyerror!void {
    _ = instance;
    _ = value;
    return error.NotImplemented;
}

// =============================================================================
// Reflection (HTML 2.6.1) and activation behaviour
// =============================================================================

/// The USVString form of `reflectGet`, owned by the context allocator.
fn reflectGetUsv(instance: *runtime.Instance, comptime name: []const u8) ![]const u8 {
    const data = element_data.of(instance) orelse return error.InvalidState;
    const value = if (element_data.getAttributeByNamespaceAndLocalName(data, null, name)) |entry| entry.value else "";
    return instance.ctx.allocator.dupe(u8, value);
}

/// A DOMString attribute's setter: HTML 2.6.1 "set the content attribute"
/// with `value` - DOM "set an attribute value" given the element, `name`
/// and `value`. The algorithm, not the [CEReactions] setAttribute member,
/// whose scope would run reactions inside this setter's own.
fn reflectSet(instance: *runtime.Instance, comptime name: []const u8, value: runtime.DOMString) !void {
    try dom.element_attributes.set(instance, name, value.asSlice(), .{});
}

/// referrerPolicy: an enumerated attribute limited to the referrer policy
/// keywords, with no missing or invalid value default (the empty string).
fn reflectReferrerPolicy(instance: *runtime.Instance) !runtime.DOMString {
    const data = element_data.of(instance) orelse return error.InvalidState;
    const entry = element_data.getAttributeByNamespaceAndLocalName(data, null, "referrerpolicy") orelse return runtime.DOMString.initEmpty();
    const keywords = [_][]const u8{
        "no-referrer",                     "no-referrer-when-downgrade", "same-origin",
        "origin",                          "strict-origin",              "origin-when-cross-origin",
        "strict-origin-when-cross-origin", "unsafe-url",
    };
    for (keywords) |keyword| {
        if (std.ascii.eqlIgnoreCase(entry.value, keyword)) return runtime.DOMString.initInterned(keyword);
    }
    return runtime.DOMString.initEmpty();
}

/// dom.activation.
fn hasActivationBehavior(target: *runtime.Instance) bool {
    return target.stateAs(State) != null;
}

/// dom.activation: the a element's activation behaviour (HTML 4.6.4): "if
/// element has no href attribute, then return"; otherwise what the click asks
/// of the hyperlink (html.hyperlink_activation). The image map coordinates of
/// an ismap image are not modelled. Without one the click is for what is around
/// it (a summary, a button, a label), as in all three browsers: html/semantics/
/// interactive-elements/the-summary-element/anchor-without-link.html.
fn runActivationBehavior(target: *runtime.Instance, event: *runtime.Instance, _: *runtime.Instance) bool {
    // Browser rule: editable links do not activate (Blink IsLiveLink;
    // Chrome/Firefox/Safari pass anchor-contenteditable-navigate.html).
    if (interfaces.HTMLElement.get_isContentEditable(target) catch false) return false;
    const data = element_data.of(target) orelse return false;
    if (element_data.getAttributeByNamespaceAndLocalName(data, null, "href") == null) return false;
    @import("html").hyperlink_activation.activate(target, event, element_data.getAttributeByNamespaceAndLocalName(data, null, "download") != null);
    return true;
}
