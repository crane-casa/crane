//! HTML source candidates keep the URL resolved when src last changed.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
pub const State = interfaces.HTMLSourceElement.State;
/// The URL its src resolved to, made with the element: a block of the
/// Browser's arena, registered (dom.orphan_states). A source removed from
/// its tree while script held no wrapper of it - `innerHTML = ''` over a
/// parsed `<audio><source src>` - is an orphan nothing deinits; a block of
/// its own leaked, and its URL with it (lane orphanleak,
/// crane/cl-orphan-media.html).
pub const InternalState = struct {
    /// The allocator the URL came from: the context's.
    allocator: std.mem.Allocator,
    url: ?[]const u8 = null,

    /// Its insertion, removing and moving steps for a picture parent, this
    /// kind's own (dom.node_steps; lane ins653, [ruling ins653-8]).
    pub const node_steps: dom.node_steps.Steps = .{
        .insertion = &insertionSteps,
        .removing = &removingSteps,
        .moving = &movingSteps,
        .attribute_changed = .of(Stepped, attributeChanged),
    };

    /// What the state owns, without its element (dom.orphan_states).
    pub fn deinit(self: *InternalState) void {
        if (self.url) |url| self.allocator.free(url);
        self.url = null;
    }
};

const States = dom.orphan_states.Swept(.html_source_element, InternalState);

pub fn installHooks() void {
    dom.media_elements.installSourceElement(sourceURL);
    dom.attribute_change_steps.install("source", InternalState.node_steps.attribute_changed.?);
    // The states no deinit reached - orphaned sources' - at their Browser's
    // end.
    States.installSweep();
}
pub fn init(allocator: std.mem.Allocator, comptime StateType: type, vtable: *const runtime.VTable, ctx: runtime.Context) !*runtime.Instance {
    const instance = try interfaces.HTMLElement.initWithState(allocator, StateType, vtable, ctx);
    instance.getState(State).own._internal = null;
    errdefer instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(instance));
    instance.getState(State).own._internal = try States.create(instance, .{ .allocator = ctx.allocator });
    return instance;
}
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal != null) {
        state.own._internal = null;
        States.destroy(instance);
    }
    interfaces.HTMLElement.deinit(instance);
}
pub fn call_constructor(instance: *runtime.Instance) !void {
    // The generated constructor made it (WebIDL 3.7.1 step 1.8): no steps.
    _ = instance;
}
fn sourceURL(instance: *runtime.Instance) ?[]const u8 {
    const data = instance.getState(State).own._internal orelse return null;
    return data.url;
}
/// The attributes `attributeChanged` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { srcset, sizes, media, type, width, height, src };

fn attributeChanged(instance: *runtime.Instance, name: Stepped, _: ?[]const u8, value: ?[]const u8) void {
    switch (name) {
        // HTML 4.8.4.3.2: every following img sibling in a picture sees these
        // changes as relevant mutations, even an attribute set to the same value.
        .srcset, .sizes, .media, .type, .width, .height => return updateFollowingImages(instance),
        .src => {},
    }
    const data = instance.getState(State).own._internal orelse return;
    // Resource selection, children steps 4–7: the node document WHEN src
    // LAST CHANGED, so adopting a candidate does not silently rebase its URL.
    const url = if (value) |text| (if (text.len != 0) @import("html").encoding_parse.encodingParseAndSerialize(instance, text) catch null else null) else null;
    if (data.url) |old| instance.ctx.allocator.free(old);
    data.url = url;
}

fn isHtmlElement(instance: *runtime.Instance, name: []const u8) bool {
    const data = dom.element_data.of(instance) orelse return false;
    return std.mem.eql(u8, data.localName(), name) and
        std.mem.eql(u8, data.namespaceSlice() orelse "", "http://www.w3.org/1999/xhtml");
}

/// The source `node` is, when it is an HTML source element.
fn sourceOf(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != dom.NodeBase.ELEMENT_NODE) return null;
    const element: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
    return if (isHtmlElement(element, "source")) element else null;
}

fn isPictureNode(node: *dom.NodeBase) bool {
    if (node.node_type != dom.NodeBase.ELEMENT_NODE) return false;
    const element: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return false));
    return isHtmlElement(element, "picture");
}

/// Update the image data of each img child of `picture` (the relevant
/// mutation a source child's insertion, removal or move is to them).
fn updatePictureImages(picture: *dom.NodeBase) void {
    var children = picture.children();
    while (children.next()) |child| {
        if (child.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        const element: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(child) orelse continue));
        if (isHtmlElement(element, "img")) dom.image_sources.updateImageData(element);
    }
}

/// HTML source insertion step 3: "If insertedNode's parent is a picture
/// element", each img child of it sees a relevant mutation. (The media
/// resource selection steps of a source in a media element are the media
/// element's child steps.)
fn insertionSteps(node: *dom.NodeBase) bool {
    _ = sourceOf(node) orelse return false;
    const parent = node.parent_node orelse return false;
    if (!isPictureNode(parent)) return false;
    updatePictureImages(parent);
    return true;
}

/// HTML source removing step 1: removed from a picture parent (only the
/// removed subtree root has no parent after the removal; DOM supplies
/// oldParent to every descendant).
fn removingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    if (node.parent_node != null) return false;
    const parent = old_parent orelse return false;
    _ = sourceOf(node) orelse return false;
    if (!isPictureNode(parent)) return false;
    updatePictureImages(parent);
    return true;
}

/// HTML source moving step 2, for the old picture and - as Chrome and
/// Firefox do (HTMLImageElement's imgMovingSteps cites the ruling) - the new
/// one; a same-parent move updates once. DOM supplies old_parent only for
/// the subtree root.
fn movingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    const previous = old_parent orelse return false;
    _ = sourceOf(node) orelse return false;
    const current = node.parent_node;
    const old_picture = isPictureNode(previous);
    const new_picture = if (current) |parent| isPictureNode(parent) else false;
    if (old_picture) updatePictureImages(previous);
    if (new_picture and current.? != previous) updatePictureImages(current.?);
    return old_picture or new_picture;
}

fn updateFollowingImages(source: *runtime.Instance) void {
    const parent = (interfaces.Node.get_parentNode(source) catch null) orelse return;
    if (!isHtmlElement(parent, "picture")) return;
    var next = interfaces.Node.get_nextSibling(source) catch null;
    while (next) |child| : (next = interfaces.Node.get_nextSibling(child) catch null) {
        if (isHtmlElement(child, "img")) dom.image_sources.updateImageData(child);
    }
}
