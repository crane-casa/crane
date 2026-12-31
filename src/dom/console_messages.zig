//! What the browser itself has to say to whoever writes a page, in the console of that page: that a rule kept something out, whose rule it
//! was and what would let it in (GitHub #1344). The page's scripts neither hear it nor can ask for it. Blink's ExecutionContext::
//! AddConsoleMessage, whose messages DevTools' Log domain hands on.
//!
//! The one who listens is DevTools, on the Browser that it serves. With nobody there nothing is said: a finder asks for the listener
//! (`listenerOf`) before it makes a text. For Windows, on the Browser's thread; and a worker's realm has a listener of its own, on the worker's
//! (`listenIn`; GitHub #1381).

const std = @import("std");
const runtime = @import("runtime");
const violation_events = @import("csp").violation_events;

pub const Violation = violation_events.Violation;
pub const Place = violation_events.SourceLocation;

/// The URL that a policy blocked, as a report has it, OWNED by the caller; null for what is none.
pub fn blockedUrlOf(allocator: std.mem.Allocator, violation: *const Violation) error{OutOfMemory}!?[]const u8 {
    return switch (violation.resource) {
        .url => |url| try violation_events.stripUrlForReports(allocator, url),
        else => null,
    };
}

pub const Message = struct {
    /// Whose rule it is about: a security policy's, or neither that nor the network's; or what came over the network, where no request of
    /// the page's own says so.
    source: enum { security, network, other },
    level: enum { info, warning, @"error" },
    text: []const u8,
    /// What the message is about, or where it comes from: a resource's URL, or a script's or a document's with the line there, from 1. ""
    /// and 0 for what is not known.
    url: []const u8 = "",
    line: u32 = 0,
};

/// Who hears what is said in a Browser's pages. Everything in a message is BORROWED for the call.
pub const Listener = struct {
    context: *anyopaque,
    /// `window`, or the worker's global.
    hears: *const fn (context: *anyopaque, window: *runtime.Instance, message: *const Message) void,
    /// A Content Security Policy of the page's found `violation`, whether or not a message says so too. `place`: its script's, or its
    /// element's, from 1; "" and 0 for what is not known.
    violated: *const fn (context: *anyopaque, window: *runtime.Instance, violation: *const Violation, place: Place) void,
};

/// A Browser scope's supplement: its listener, while it has one.
pub const Slot = struct {
    listener: ?Listener = null,

    pub fn init(_: std.mem.Allocator) Slot {
        return .{};
    }

    pub fn deinit(_: *Slot) void {}
};

/// `listener`, BORROWED until it is taken back with null, hears what is said in the console of `realm`, a worker's. On the worker's thread.
pub fn listenIn(realm: runtime.Context, listener: ?*const Listener) void {
    realm.console_listener = listener;
}

/// Who hears what is said in the console of `window`, a Window or a worker's global; null for nobody, and for any other global.
pub fn listenerOf(window: *runtime.Instance) ?Listener {
    if (window.ctx.console_listener) |own| return @as(*const Listener, @ptrCast(@alignCast(own))).*;
    if (!window.ctx.isWindow()) return null;
    const scope = window.ctx.browser_scope orelse return null;
    const slot = scope.existing(Slot) orelse return null;
    return slot.listener;
}
