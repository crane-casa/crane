//! Browser.getGlobalPrivacyControl and Browser.setGlobalPrivacyControl (GitHub #2183):
//! the person's one preference (specs/w3c/gpc.md), of every browser context, as the
//! protocol has it: "the current globally-applied privacy control status". What it is
//! set to is heard by the next navigation of each page; one that stands keeps what it
//! began with (dom.privacy_control).
//!
//! The server keeps it with the configuration that its later Browsers are made with, and
//! tells those there are: a page that is a process of its own by a message, for its
//! `navigator` and the headers of its requests are made there.

const std = @import("std");
const fetch = @import("fetch");
const host_bridge = @import("../host_bridge.zig");
const protocol = @import("../protocol/root.zig");
const targets = @import("../targets.zig");
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const Server = @import("../server.zig").Server;

const B = protocol.Browser;

/// Devtools thread.
pub fn get(session: *targets.Session) B.getGlobalPrivacyControl.Result {
    const server: *Server = @ptrCast(@alignCast(session.server));
    return .{ .gpc = server.options.context_config.global_privacy_control };
}

/// Devtools thread.
pub fn set(session: *targets.Session, params: B.setGlobalPrivacyControl.Params) B.setGlobalPrivacyControl.Result {
    const server: *Server = @ptrCast(@alignCast(session.server));
    server.options.context_config.global_privacy_control = params.gpc;
    for (server.contexts.items) |context| {
        if (!context.disposed) Task.post(context.side, params.gpc);
    }
    return .{ .gpc = params.gpc };
}

/// Says it on a Browser's thread, among what its sessions are sent: a navigation that is asked for behind it
/// hears it.
pub const Task = struct {
    side: *BrowserSide,
    asked: bool,

    pub fn post(side: *BrowserSide, asked: bool) void {
        if (side.remote) |remote| {
            // The requests that no page makes are this process's.
            if (remote.profile.scope.existing(fetch.network.NetworkContext)) |network| network.setPrivacyControl(asked);
            return remote.tell(.{ .privacy_control = asked }) catch {};
        }
        const task = side.allocator.create(Task) catch return;
        task.* = .{ .side = side.retain(), .asked = asked };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        browser.setGlobalPrivacyControl(task.asked);
        drop(context);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};
