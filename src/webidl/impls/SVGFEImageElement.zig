const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const mixins = @import("mixins");
const SVGFEImageElement = interfaces.SVGFEImageElement;

pub const State = SVGFEImageElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// Its DOM steps, dispatched by kind (dom.node_steps; lane ins653 D14).
    pub const node_steps: @import("dom").node_steps.Steps = .{ .insertion = &insertionSteps, .attribute_changed = .inAnyNamespace(Stepped, attributeChangeSteps) };
};

/// Filter Effects 1 §15.13: an href (or xlink:href, which an href attribute
/// overrides - SVG 2 §16.1.2) or crossorigin change fetches the image the
/// href names, as Blink's SVGFEImageElement::SvgAttributeChanged rebuilds its
/// pending resource. The insertion half is its own kind's step
/// (`insertionSteps`); the fetch itself, and its golden-rule-2 evidence, is
/// resource_loading.fetchReferencedImage.
pub fn installHooks() void {
    @import("dom").attribute_change_steps.installForSvgElement("feImage", InternalState.node_steps.attribute_changed.?);
}

/// An feImage set up while detached fetches the image its href names once it
/// is connected (Blink's SVGFEImageElement::InsertedInto).
fn insertionSteps(node: *@import("dom").NodeBase) bool {
    const dom = @import("dom");
    if (!node.is_connected) return false;
    const instance = node.registeredInstance() orelse return false;
    if (instance.stateAs(State) == null) return false;
    if (dom.style.engine.resource_loading.svg_resources.href(instance) == null) return false;
    dom.style.engine.resource_loading.fetchFeImageReference(instance);
    return true;
}

/// The attributes `attributeChangeSteps` is for, in no namespace or in XLink's (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { href, crossorigin };

fn attributeChangeSteps(instance: *runtime.Instance, name: Stepped, _: ?[]const u8, _: ?[]const u8, namespace: ?[]const u8) void {
    const dom = @import("dom");
    const svg_resources = dom.style.engine.resource_loading.svg_resources;
    if (namespace) |ns| {
        if (name != .href or !std.mem.eql(u8, ns, svg_resources.xlink_namespace)) return;
        const data = dom.element_data.of(instance) orelse return;
        if (data.findAttribute(null, "href") != null) return;
    }
    dom.style.engine.resource_loading.fetchFeImageReference(instance);
}

/// Filter Effects 1 9.16: preserveAspectRatio reflects the preserveAspectRatio attribute, an
/// SVGAnimatedPreserveAspectRatio (coords.html 8.15.5) made per call and
/// kept by the generated [SameObject] cache.
pub fn get_preserveAspectRatio(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedPreserveAspectRatio.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
    });
}

/// Getter for crossOrigin
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}
