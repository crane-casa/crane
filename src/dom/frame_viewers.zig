//! Who sees the frames of a tab: a client that has its screencast (devtools/screencast.zig, GitHub #2427). HTML 8.1.7.3 step 22, "update the rendering
//! or user interface of doc and its node navigable to reflect the current state": Crane has no window to do that in, and draws nothing for itself.
//!
//! While somebody does, each change of a document of the tab's brings an update of the rendering, as in a browser with a window
//! (`update_the_rendering.look`); a page that rests has none. A supplement of the tab's scope, on the Browser's thread.

const std = @import("std");
const runtime = @import("runtime");
const update_the_rendering = @import("update_the_rendering.zig");

pub const Viewer = struct {
    context: *anyopaque,
    /// An update of the tab's page `document` is over. It runs no script and closes no tab.
    see: *const fn (context: *anyopaque, document: *runtime.Instance) void,
};

const Viewers = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(Viewer) = .empty,

    pub fn deinit(self: *Viewers) void {
        self.list.deinit(self.allocator);
    }
};

fn of(document: *runtime.Instance) ?*Viewers {
    const tab = runtime.TabScope.ofRealm(document.ctx) orelse return null;
    return tab.get(.frame_viewers, Viewers);
}

/// Whether anybody sees the tab that `document` is in.
pub fn any(document: *runtime.Instance) bool {
    return if (of(document)) |viewers| viewers.list.items.len != 0 else false;
}

/// `viewer` sees the tab that shows `document` from its next update on, which is asked for, until `remove`.
pub fn add(document: *runtime.Instance, viewer: Viewer) std.mem.Allocator.Error!void {
    const tab = runtime.TabScope.ofRealm(document.ctx) orelse return;
    const viewers = tab.get(.frame_viewers, Viewers) orelse made: {
        const made = try tab.allocator.create(Viewers);
        made.* = .{ .allocator = tab.allocator };
        if (!tab.put(.frame_viewers, Viewers, made)) return;
        break :made made;
    };
    try viewers.list.append(viewers.allocator, viewer);
    seeAgain(document);
}

/// The tab that shows `document` is seen anew by all who see it.
pub fn seeAgain(document: *runtime.Instance) void {
    // (An update has every document of the tab watched from then on.)
    update_the_rendering.requestFrame(document);
}

/// `document` looks otherwise by something that no style and no tree has: a selection, what a canvas has on it. Where nobody sees it that is nothing to anybody.
pub fn looksOtherwise(document: *runtime.Instance) void {
    if (any(document)) update_the_rendering.boxesMayMove(document);
}

/// The viewer with `context` sees no more. (Nothing where the tab has gone, and what it held with it.)
pub fn remove(document: *runtime.Instance, context: *const anyopaque) void {
    const viewers = of(document) orelse return;
    for (viewers.list.items, 0..) |viewer, i| if (viewer.context == context) {
        _ = viewers.list.orderedRemove(i);
        return;
    };
}

/// Step 22, for the page of a tab: its frames are in it.
pub fn show(document: *runtime.Instance) void {
    const viewers = of(document) orelse return;
    for (viewers.list.items) |viewer| viewer.see(viewer.context, document);
}
