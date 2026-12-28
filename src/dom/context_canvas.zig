//! The canvas of a rendering context: "the value it was initialized to when the object was created" (HTML 4.12.5), an element or an OffscreenCanvas, which `context.canvas` answers for as long as
//! the context's wrapper lives. Every kind of context keeps it in one of these.
const runtime = @import("runtime");
const engine = @import("engine");
const same_object = @import("same_object.zig");

pub const ContextCanvas = struct {
    link: ?same_object.Link = null,
    // traced-edges: to-node: the canvas keeps its context, by an edge that is a strong hold while it has no wrapper: a count back is a cycle
    edge: same_object.Traced = .{ .slot = .{ .name = "canvas", .to_node = .kept_by_the_node } },

    /// "Initialize context's canvas attribute to point to target."
    pub fn hold(self: *ContextCanvas, context: *runtime.Instance, canvas: *runtime.Instance) !void {
        try self.edge.hold(context, canvas);
        self.link = .to(canvas);
    }

    /// The context goes. (The canvas is not touched: the collector may have freed it first.)
    pub fn release(self: *ContextCanvas, context: *runtime.Instance) void {
        self.edge.release(context);
        self.link = null;
    }

    pub fn get(self: *const ContextCanvas) ?*runtime.Instance {
        const link = self.link orelse return null;
        return if (link.isLive()) link.instance else null;
    }
};
