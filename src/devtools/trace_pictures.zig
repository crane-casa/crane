//! The pictures in a trace, for a client that asks for "disabled-by-default-devtools.screenshot" (GitHub #415): how the page looked, each time that it
//! looked otherwise, in the strip above the trace. The page is seen as by a client that has its screencast (dom.frame_viewers), and the picture is the
//! painter's own; it is made on the page's thread, in the task that updates the rendering, and that task is as long as it takes.
//!
//! Which page, how large and how many follows Chromium's TracingHandler (content/browser/devtools/protocol/tracing_handler.cc at 8b6a04becbc8,
//! BSD-3-Clause; THIRD_PARTY_NOTICES.md): the page whose session records, never another; 500 pixels at most each way; 450 pictures.

const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const page_picture = @import("browser").page_picture;
const platform = @import("platform");
const runtime = @import("runtime");
const frames = @import("frames.zig");
const host_bridge = @import("host_bridge.zig");
const ids = @import("ids.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;

/// What a page's process is told of it. `page`: the id of the page's target.
pub const Asked = struct { page: []const u8, size: u32, most: u32 };

/// On the Browser's thread alone.
pub const Pictures = struct {
    page: ids.Token,
    size: u32,
    /// How many more are made.
    left: u32,
    made: u32 = 0,
    /// The tab that is looked at; 0: it has not been here.
    tab: u64 = 0,
    /// What the last picture was made of, and what it looked like.
    last: ?u64 = null,
    looked: ?u64 = null,
};

pub fn of(asked: Asked) ?Pictures {
    return .{ .page = ids.Token.parse(asked.page) orelse return null, .size = asked.size, .left = asked.most };
}

/// `pictures` are made for the trace that `side` begins to write: of the page if it is here, or when it comes (`look`).
pub fn begin(side: *BrowserSide, browser: *host_bridge.Browser, pictures: Pictures) void {
    end(side);
    side.pictures = pictures;
    const tabs = host_bridge.listTabs(browser, side.allocator) catch return;
    defer host_bridge.freeTabs(side.allocator, tabs);
    for (tabs) |tab| look(side, tab.id);
}

/// A document of the frame `navigable` is there: is it the page's?
pub fn look(side: *BrowserSide, navigable: u64) void {
    const self = if (side.pictures) |*its| its else return;
    if (!std.mem.eql(u8, ids.frameId(side.token, navigable).slice(), self.page.slice())) return;
    const document = documentOf(side, navigable) orelse return;
    // (Another page in the tab that is looked at: it may change nothing from here on.)
    if (self.tab != 0) return dom.frame_viewers.seeAgain(document);
    dom.frame_viewers.add(document, .{ .context = side, .see = see }) catch return;
    self.tab = navigable;
}

pub fn end(side: *BrowserSide) void {
    const self = side.pictures orelse return;
    side.pictures = null;
    // (A tab that has gone has let go by itself.)
    if (self.tab != 0) if (documentOf(side, self.tab)) |document| dom.frame_viewers.remove(document, side);
}

fn documentOf(side: *BrowserSide, navigable: u64) ?*runtime.Instance {
    const browser = side.browser orelse return null;
    const navigables = dom.browser_state.existingNavigablesIn(browser.scope) orelse return null;
    return frames.documentOf(navigables.byId(navigable) orelse return null);
}

fn see(context: *anyopaque, document: *runtime.Instance) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const self = if (side.pictures) |*its| its else return;
    const recorder = side.recorderOf(.screenshot) orelse return;
    if (self.left == 0) return;
    const file = (shot(side.allocator, self, document) catch return) orelse return;
    defer side.allocator.free(file);
    self.left -= 1;
    self.made += 1;
    recorder.mark(.{ .screenshot = .{ .number = self.made, .file = file } }, @intCast(platform.monotonicNow().ns));
}

/// What the window shows of `document`, as a JPEG, OWNED by `allocator`. Null: it looks as it did.
fn shot(allocator: std.mem.Allocator, self: *Pictures, document: *runtime.Instance) !?[]const u8 {
    const window = (try interfaces.Document.get_defaultView(document)) orelse return null;
    const area: platform.Rect = .{ .width = @floatFromInt(try interfaces.Window.get_innerWidth(window)), .height = @floatFromInt(try interfaces.Window.get_innerHeight(window)) };
    const scale = @min(1, @as(f64, @floatFromInt(self.size)) / @max(area.width, area.height));
    if (!(area.width * scale >= 0.5 and area.height * scale >= 0.5)) return null;
    var picture = (try html.page_picture.of(document, area, allocator)) orelse return null;
    defer picture.deinit();
    var hasher: std.hash.Wyhash = .init(0);
    hasher.update(std.mem.asBytes(&[_]f64{ area.width, area.height }));
    picture.fingerprint(&hasher);
    const now = hasher.final();
    if (self.last == now) return null;
    self.last = now;
    const file = try page_picture.encoded(&picture, area, allocator, .{ .scale = scale, .device_scale = 1, .mime_type = "image/jpeg", .quality = 0.8 });
    // (As screencast.zig: what is made of another list may look the same.)
    const looks = std.hash.Wyhash.hash(0, file);
    if (self.looked == looks) {
        allocator.free(file);
        return null;
    }
    self.looked = looks;
    return file;
}
