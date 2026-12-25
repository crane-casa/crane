//! SVGScriptElement: the script element in the SVG namespace.
//!
//! Spec: https://svgwg.org/svg2-draft/interact.html#ScriptElement
//! "A script element is equivalent to the script element in HTML and thus is
//! the place for scripts". Its state and its steps are HTMLScriptElement's
//! (html.script_element_owner), and so is its algorithm (html.script_execution),
//! which reads its `href`, or the deprecated `xlink:href`, for the `src`.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const SVGScriptElement = interfaces.SVGScriptElement;

const dom_module = @import("dom");

pub const State = SVGScriptElement.State;

pub const ImplError = error{
    NotImplemented,
};

const Scripts = @import("html").script_element_owner.Owner(SVGScriptElement, .svg_script_element, .inAnyNamespace(Stepped, attributeChangeSteps));

pub const InternalState = Scripts.InternalState;

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    Scripts.install(.svg);
    // HTML's third trigger, for its URL attribute: href or xlink:href.
    dom_module.attribute_change_steps.installForSvgElement("script", InternalState.node_steps.attribute_changed.?);
}

/// SVGScriptElement's own construction steps: the generated chain runs SVGElement's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = .{ allocator, StateType, args };
    // The node's name, which the DOM's insertion and children-changed steps
    // dispatch on.
    try dom_module.node_creation.setNodeLocalName(instance, runtime.DOMString.initInterned("script"));
}

/// SVGScriptElement's own teardown: the generated chain runs SVGElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    Scripts.deinitOwn(instance);
}

/// Getter for async, which the three browsers have and SVG 2's interface does
/// not (specs/supplementary/svg-script-async.idl): HTML 4.12.1's, "true if
/// this's force async is true", or if the attribute is there.
pub fn get_async(instance: *runtime.Instance) anyerror!bool {
    if (Scripts.forcesAsync(instance)) return true;
    return dom_module.element_data.hasAttribute(dom_module.element_data.of(instance) orelse return false, "async");
}

/// Setter for async: HTML 4.12.1's, "set this's force async to false", then the
/// attribute.
pub fn set_async(instance: *runtime.Instance, value: bool) anyerror!void {
    Scripts.clearForceAsync(instance);
    if (value) return dom_module.element_attributes.set(instance, "async", "", .{});
    dom_module.element_attributes.remove(instance, null, "async");
}

/// Getter for crossOrigin: SVG 2 15.10.1 "Interface SVGScriptElement", "The
/// crossOrigin IDL attribute reflects the 'crossorigin' content attribute,
/// limited to only known values" - HTML 2.6.1's enumerated reflection of a
/// CORS settings attribute (HTML 2.5.4): "anonymous" and "use-credentials";
/// the empty string and an invalid value are the Anonymous state, a missing
/// one is null - as HTMLScriptElement's (GH #216: the attribute was a
/// placeholder; Chrome, Firefox and Safari all ship it).
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return dom_module.reflection.getEnumerated(?runtime.DOMString, instance, .{
        .name = "crossorigin",
        .keywords = &.{ "anonymous", "use-credentials" },
        .missing = null,
        .invalid = "anonymous",
    });
}

/// Setter for crossOrigin: HTML 2.6.1, a nullable DOMString reflection -
/// null removes the content attribute, any other value sets it.
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |v| {
        try dom_module.element_attributes.set(instance, "crossorigin", v.asSlice(), .{});
    } else {
        dom_module.element_attributes.remove(instance, null, "crossorigin");
    }
}

/// Getter for referrerPolicy: SVG 2 15.10.1 "Interface SVGScriptElement", "The referrerPolicy IDL
/// attribute reflects the 'referrerpolicy' content attribute, limited to
/// only known values" - HTML 2.6.1's enumerated reflection over the
/// referrer policies (Referrer Policy 3), the empty string for a missing or
/// invalid value, as HTMLImageElement's and HTMLScriptElement's.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom_module.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "referrerpolicy",
        .keywords = dom_module.reflection.referrer_policy_keywords,
    });
}

/// Setter for referrerPolicy: sets the content attribute to the value as
/// given (HTML 2.6.1, the DOMString setter steps).
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try dom_module.reflection.set(runtime.DOMString, instance, .{ .name = "referrerpolicy" }, value);
}

// =============================================================================
// Attribute change steps
// =============================================================================

const xlink_namespace = "http://www.w3.org/1999/xlink";

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { async, href };

/// HTML's attribute change steps for script elements, for an SVG one.
///
/// "When an async attribute is added to a script element el, the user agent
/// must set el's force async to false."
///
/// HTML 4.12.1.1: "When a script element el that is not parser-inserted
/// experiences one of the events listed in the following list, the user
/// agent must immediately prepare the script element: ... el has a src
/// attribute set where previously the element had no src attribute" - for an
/// SVG script, its URL attribute: an href, or the deprecated xlink:href, set
/// where it had neither (SVG 2 §15.2). An empty parsed SVG script is not
/// parser-inserted after its end tag (prepare step 6 returns before step 14
/// restores the parser document), so setting its href runs it
/// (execution-timing/146-href.html: Chrome 157, Firefox 160, Safari 27.2).
fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
    if (!Scripts.is(element)) return;
    if (old_value != null or value == null) return;
    if (name == .async) {
        if (namespace == null) Scripts.clearForceAsync(element);
        return;
    }
    // The URL attribute is href in no namespace or in the XLink namespace.
    if (namespace) |ns| if (!std.mem.eql(u8, ns, xlink_namespace)) return;
    // "where previously the element had no" URL attribute: the other one
    // must be absent too.
    const data = dom_module.element_data.of(element) orelse return;
    const other_namespace: ?[]const u8 = if (namespace == null) xlink_namespace else null;
    if (data.findAttribute(other_namespace, "href") != null) return;
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    Scripts.prepareUnlessParsers(element);
}
