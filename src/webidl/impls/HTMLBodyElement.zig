//! Implementation for HTMLBodyElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLBodyElement = interfaces.HTMLBodyElement;
const dom = @import("dom");

pub const State = HTMLBodyElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// The steps of the body element for the colors that it names for its
    /// document's links (HTML 15.3.2; dom.node_steps).
    pub const node_steps: dom.node_steps.Steps = .{ .insertion = &inserted, .removing = &removed, .moving = &moved, .attribute_changed = .of(LinkColor, linkColorChanged) };

    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// Installed at process start through this type's generated interface.
pub fn installHooks() void {
    dom.attribute_change_steps.install("body", InternalState.node_steps.attribute_changed.?);
}

/// The attributes that name a color of the document's links.
const LinkColor = enum { link, vlink, alink };

fn linkColorChanged(body: *runtime.Instance, _: LinkColor, _: ?[]const u8, _: ?[]const u8) void {
    const engine = engineAt(dom.instance_bridge.getNodeBase(body) orelse return) orelse return;
    engine.linkColorsChanged();
}

/// A body that comes to a document may be the one whose colors count there, which
/// the next read of a style finds (dom.style's dimension_hints.linkColors). It
/// has nothing to find where this one names none and no other did.
fn inserted(node: *dom.NodeBase) bool {
    const body = bodyOf(node) orelse return false;
    const engine = engineAt(node) orelse return false;
    if (!namesLinkColor(body) and !engine.linkColors().any()) return false;
    engine.linkColorsChanged();
    return true;
}

/// One that goes may have stood before another, which counts from here on.
fn removed(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    _ = bodyOf(node) orelse return false;
    const engine = engineAt(old_parent orelse return false) orelse return false;
    engine.linkColorsChanged();
    return true;
}

fn moved(node: *dom.NodeBase, _: ?*dom.NodeBase) bool {
    return removed(node, node);
}

fn bodyOf(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != dom.NodeBase.ELEMENT_NODE) return null;
    const instance = dom.instance_bridge.getInstanceTyped(runtime.Instance, node) orelse return null;
    return if (instance.vtable == &HTMLBodyElement.vtable) instance else null;
}

fn namesLinkColor(body: *runtime.Instance) bool {
    const data = dom.element_data.of(body) orelse return false;
    inline for (@typeInfo(LinkColor).@"enum".field_names) |name| if (data.findAttribute(null, name) != null) return true;
    return false;
}

/// The styles of the document that `place` is in; null where it is in none.
fn engineAt(place: *dom.NodeBase) ?*dom.style.engine.StyleEngine {
    if (!place.is_connected or !place.documentIsLive()) return null;
    return dom.style.engine.engineOf(place.documentInstance() orelse return null);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}
