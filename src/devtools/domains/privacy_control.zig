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
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    return .{ .gpc = server.options.context_config.global_privacy_control };
}

/// Devtools thread.
pub fn set(session: *targets.Session, params: B.setGlobalPrivacyControl.Params) B.setGlobalPrivacyControl.Result {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    server.options.context_config.global_privacy_control = params.gpc;
    for (server.contexts.items) |context| {
        if (!context.disposed) say(context.side, params.gpc);
    }
    return .{ .gpc = params.gpc };
}

/// Any thread: the Browser of `side` hears it here and now, and one that is a process of its own by the next message
/// on its channel, before anything that comes behind the client's answer: a navigation, or an event for a
/// service worker, which another page's process may send.
pub fn say(side: *BrowserSide, asked: bool) void {
    const remote = side.remote orelse {
        _ = host_bridge.setGlobalPrivacyControl(side.host, asked);
        return;
    };
    // The requests that no page makes are this process's.
    if (remote.profile.scope.existing(fetch.network.NetworkContext)) |network| network.setPrivacyControl(asked);
    remote.tell(.{ .privacy_control = asked }) catch {};
}
