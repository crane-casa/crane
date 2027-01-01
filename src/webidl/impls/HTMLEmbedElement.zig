//! Implementation for HTMLEmbedElement interface (HTML 4.8.6).
//!
//! An embed element fetches its src URL - "the embed element setup steps",
//! queued whenever it becomes potentially active or its src or type
//! attribute changes while it is - and shows a document or an image in a
//! child navigable, or nothing (Crane has no plugins: "display no plugin").
//! The processing is shared with the object element
//! (src/html/embedded_content.zig); this impl holds the element's record and
//! hears the DOM's steps for it. The reflected attributes (src, type, width,
//! height) are the generated interface's.
//!
//! Spec: https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-embed-element

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const embedded_content = @import("html").embedded_content;
const HTMLEmbedElement = interfaces.HTMLEmbedElement;

pub const State = HTMLEmbedElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// The element's processing record (src/html/embedded_content.zig), made
/// with the element and handed back when it goes. Kept by value in this
/// interface's own State (runtime.OwnState): an element torn down with its
/// tree may never run its own deinit, and its Browser's final sweep ends the
/// record then (`deinit`). A block of the arena, and the record, once
/// stayed behind for such an orphan (GH #411).
pub const InternalState = struct {
    /// The embed element's post-connection and removing steps, dispatched by
    /// kind (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{ .removing = &removingSteps, .post_connection = &postConnectionSteps, .attribute_changed = .of(Stepped, attributeChangeSteps) };

    content: *embedded_content.Content,

    pub const embedded_in_state = true;

    /// What the state owns, with no element, document or realm: its record,
    /// ended by the final sweep (`sweepRemaining`).
    pub fn deinit(self: *InternalState) void {
        embedded_content.orphaned(self.content);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// `instance`'s state, or null when it is no HTMLEmbedElement - the DOM's
/// steps reach this with any element named "embed".
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// dom.embedded_rendering: an object around it shows what is in it.
fn nestedContentShown(instance: *runtime.Instance) void {
    embedded_content.nowShown((getInternal(instance) orelse return).content);
}

/// dom.image_sources: the image that the embed represents.
fn pictureOf(instance: *runtime.Instance) ?*const dom.style.engine.available_images.Image {
    return (getInternal(instance) orelse return null).content.image;
}

/// `dom.teardown_sweeps`: the record of every embed element of `scope` no
/// deinit reached.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Own.deinitAllAndClear(scope);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // "Has its src attribute set, changed, or removed or its type attribute
    // set, changed, or removed".
    dom.attribute_change_steps.install("embed", InternalState.node_steps.attribute_changed.?);
    dom.embedded_rendering.installNested(.embed, &nestedContentShown);
    dom.image_sources.installEmbedded(.embed_picture, &pictureOf);
    dom.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// Initialize instance (creates the instance)
/// Chains to parent class: HTMLElement -> Element -> Node -> EventTarget
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try interfaces.HTMLElement.initWithState(allocator, StateType, vtable, ctx);
    errdefer interfaces.HTMLElement.deinit(instance);
    // The DOM's insertion, removing and post-connection steps hand their
    // callbacks a NodeBase, found to be this type's by its node name - which
    // an element's naming leaves empty. Named here, as the iframe and script
    // elements are.
    if (dom.instance_bridge.getNodeBase(instance)) |node_base| {
        if (!node_base.hasOwnedNodeName()) try node_base.setStaticNodeName("EMBED");
    }
    // In the element's own State: an element torn down with its tree may
    // never run its own deinit, and the final sweep ends its record then.
    const internal = try Own.create(instance);
    errdefer Own.remove(instance);
    internal.* = .{
        .content = try embedded_content.create(allocator, instance, .embed),
    };
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // A second deinit finds nothing to free: `remove` clears the bit.
    if (Own.get(instance)) |internal| embedded_content.elementGone(internal.content);
    Own.remove(instance);
    interfaces.HTMLElement.deinit(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

// ============================================================================
// The DOM's steps for the element
// ============================================================================

/// The instance of `node` when it is an embed element.
fn embedOf(node: *dom.NodeBase) ?*InternalState {
    if (node.node_type != 1 or !std.ascii.eqlIgnoreCase(node.nodeName(), "embed")) return null;
    const ptr = dom.instance_bridge.getInstance(node) orelse return null;
    return getInternal(@ptrCast(@alignCast(ptr)));
}

fn postConnectionSteps(node: *dom.NodeBase) bool {
    const internal = embedOf(node) orelse return false;
    if (!(interfaces.Node.get_isConnected(internal.content.element) catch false)) return false;
    embedded_content.inserted(internal.content);
    return true;
}

fn removingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    _ = old_parent;
    const internal = embedOf(node) orelse return false;
    embedded_content.removed(internal.content);
    return true;
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { src, type };

fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, _: ?[]const u8, _: ?[]const u8) void {
    const internal = getInternal(element) orelse return;
    embedded_content.attributeChanged(internal.content, @tagName(name));
}

// ============================================================================
// IDL members
// ============================================================================

/// Operation: getSVGDocument - this's content document, if it was made for
/// an image/svg+xml resource; otherwise null.
pub fn call_getSVGDocument(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    return embedded_content.svgDocument(internal.content);
}
