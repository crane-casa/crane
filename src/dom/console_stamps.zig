//! Who hears of `console.timeStamp()` in a Browser's pages: its DevTools server, whose clients with the Performance domain on are told of it (GitHub #1562). Nobody prints it, so the developer console has none of it.
//! A supplement of the Browser's scope; on the Browser's thread. A worker's are heard by nobody, as in Chrome 160.

const std = @import("std");
const runtime = @import("runtime");

pub const Listener = struct {
    context: *anyopaque,
    /// Whether anybody waits for one in `window`'s tab. Asked first: the label may be an object of the page's, whose own code makes a text of it.
    wants: *const fn (context: *anyopaque, window: *runtime.Instance) bool,
    /// One was made in `window`; `label`: BORROWED for the call.
    stamped: *const fn (context: *anyopaque, window: *runtime.Instance, label: []const u8) void,
};

pub const Slot = struct {
    listener: ?Listener = null,

    pub fn init(_: std.mem.Allocator) Slot {
        return .{};
    }

    pub fn deinit(_: *Slot) void {}
};

/// Who hears of one that script of `realm` makes, and its Window; null for nobody.
pub fn heardIn(realm: runtime.Context) ?struct { Listener, *runtime.Instance } {
    if (!realm.isWindow()) return null;
    const slot = (realm.browser_scope orelse return null).existing(Slot) orelse return null;
    const listener = slot.listener orelse return null;
    const record = realm.getRealm() orelse return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    return if (listener.wants(listener.context, window)) .{ listener, window } else null;
}
