//! A client sees a page as it changes: Page.startScreencast (GitHub #2427). Each update of the rendering that shows something else than the one before
//! is a frame, a picture of what the window shows, as Page.captureScreenshot makes it; a page that rests sends none, and for a page that nobody watches
//! nothing is drawn (dom.frame_viewers).
//!
//! What a client can say, which frames it is sent, how large they are and what is said with them follows Chromium's PageHandler
//! (content/browser/devtools/protocol/page_handler.cc at 8b6a04becbc8, BSD-3-Clause; THIRD_PARTY_NOTICES.md), whose frames are those of a compositor.
//! Asked of Chrome 160.0.8195.19 on Linux; Firefox 162 and Safari 27.3 have no such command. In three things it is another (docs/deviations.md):
//!
//! - A frame that would look like the last one sent is none. Chrome sends some of those: of a change outside of the window, of a page that is laid out anew.
//! - A client that has not acknowledged the frames that it has, and then does, is sent the page as it is by then, if that is another one: with or
//!   without `sendLastFrame`. Chrome without it sends nothing before the page changes once more, and a client's last picture may not be the last there was.
//! - A caret does not blink.

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
const PageSession = @import("page_session.zig").PageSession;
const page_domain = @import("domains/page.zig");
const P = @import("protocol/root.zig").Page;

/// What the client has said, which goes on in the tab's next page where that has another process.
pub const Asked = struct {
    /// Which of the session's casts it is: every frame of one says the same.
    number: i64,
    is_jpeg: bool = false,
    /// 0 to 1.
    quality: f64,
    /// 0 or less: there is none.
    max_width: i64 = 0,
    max_height: i64 = 0,
    every_nth: i64 = 1,
    most_in_flight: i64 = 3,
};

pub const Cast = struct {
    session: *PageSession,
    asked: Asked,
    /// How many pictures the page has shown; each `every_nth` of them is sent.
    shown: i64 = 0,
    in_flight: i64 = 0,
    /// What the last one was of; null: there was none.
    last: ?u64 = null,
    /// And what the last that was sent looked like.
    looked: ?u64 = null,
    /// The page has changed, it may be, while the client had as many as it takes.
    is_behind: bool = false,

    /// `asked` begins in the page that `document` is.
    pub fn start(session: *PageSession, document: *runtime.Instance, asked: Asked) std.mem.Allocator.Error!*Cast {
        const self = try session.allocator.create(Cast);
        errdefer session.allocator.destroy(self);
        self.* = .{ .session = session, .asked = asked };
        try dom.frame_viewers.add(document, .{ .context = self, .see = see });
        return self;
    }

    /// It is over, in the page that `document` is; null: that has gone.
    pub fn stop(self: *Cast, document: ?*runtime.Instance) void {
        if (document) |its| dom.frame_viewers.remove(its, self);
        self.session.allocator.destroy(self);
    }

    /// The client has one frame less that it has not looked at.
    pub fn acknowledged(self: *Cast, document: ?*runtime.Instance) void {
        self.in_flight -= 1;
        if (self.is_behind and self.in_flight < self.asked.most_in_flight) dom.frame_viewers.seeAgain(document orelse return);
    }

    fn see(context: *anyopaque, document: *runtime.Instance) void {
        const self: *Cast = @ptrCast(@alignCast(context));
        self.is_behind = self.in_flight >= self.asked.most_in_flight;
        // Nothing is drawn that is not sent.
        if (self.is_behind) return;
        self.frame(document) catch |err| std.log.scoped(.devtools).warn("no frame of a screencast: {t}", .{err});
    }

    fn frame(self: *Cast, document: *runtime.Instance) !void {
        const session = self.session;
        const seen = page_domain.seenOf(session, document);
        // (In the page's own pixels: how many the device has to one of them does not count.)
        const scale = seen.scale * scaleTo(seen.width * seen.scale, seen.height * seen.scale, self.asked);
        if (!(seen.width * scale >= 0.5 and seen.height * scale >= 0.5)) return;
        var picture = (try page_domain.Picture.of(session, document, .{ .width = seen.width, .height = seen.height })) orelse return;
        defer picture.deinit();
        var hasher: std.hash.Wyhash = .init(0);
        hasher.update(std.mem.asBytes(&[_]f64{ seen.x, seen.y, seen.width, seen.height, seen.scale }));
        picture.list.fingerprint(&hasher);
        const now = hasher.final();
        if (self.last == now) return;
        self.last = now;
        self.shown += 1;
        if (@rem(self.shown, self.asked.every_nth) != 0) return;

        const data = try picture.encode(scale, if (self.asked.is_jpeg) "image/jpeg" else "image/png", self.asked.quality);
        defer session.allocator.free(data);
        // (What is made of another list may look the same: something came that is below the window.)
        const looks = std.hash.Wyhash.hash(0, data);
        if (self.looked == looks) return;
        self.looked = looks;
        self.in_flight += 1;
        session.emit(P.screencastFrame, .{
            .data = data,
            .metadata = .{
                .offsetTop = 0,
                .pageScaleFactor = seen.scale,
                .deviceWidth = @round(seen.width * seen.scale),
                .deviceHeight = @round(seen.height * seen.scale),
                .scrollOffsetX = seen.x * seen.scale,
                .scrollOffsetY = seen.y * seen.scale,
                .timestamp = @as(f64, @floatFromInt(platform.wallNow().ns_since_epoch)) / std.time.ns_per_s,
                .monotonicTimestamp = @as(f64, @floatFromInt(platform.monotonicNow().ns)) / std.time.ns_per_s,
            },
            .sessionId = self.asked.number,
        });
    }
};

/// DetermineSnapshotSize: how much smaller a frame of `width` by `height` is, to be no larger than asked for.
fn scaleTo(width: f64, height: f64, asked: Asked) f64 {
    var scale: f64 = 1;
    if (asked.max_width > 0) scale = @min(scale, @as(f64, @floatFromInt(asked.max_width)) / width);
    if (asked.max_height > 0) scale = @min(scale, @as(f64, @floatFromInt(asked.max_height)) / height);
    return scale;
}
