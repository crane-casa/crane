//! Crane's private watch on a page's documents, by which the MCP server hears that a page is another one than it was (GitHub #1494):
//! `Crane._craneWatchDocument`. Local-only, as `Crane._craneDumpDocument` is (crane_content.zig): another client hears that there is no such
//! method.
//!
//! Params: `changes`, `content` (booleans: on or off). The answer says whether a look is on its way (`looks`): while there is none, the client
//! has heard of every change that was made before it asked. What it hears is `Crane._craneDocumentChanged`, with `what`:
//! - "changes": the tree, an attribute, a text or a control's value changed in one of the page's documents. A tool that waits for an element
//!   or a text looks again. At most one in 100 ms, however much a page changes.
//! - "content": the page's Markdown, as get_page_markdown gives it, is another one than at the last look. For a client that has subscribed to
//!   the page's document: each word to an agent may start a turn of its model, so it is told what a read would show, and not each change of an
//!   attribute. At most one look in a second, none while the page stands still, and of a long page no more than a tenth of its time.
//!
//! The DOM agents' probes say when (dom_events.zig `changed`), so a page that nobody watches pays nothing. A probe runs inside a DOM
//! algorithm and does no more than arm a timer of the top document's.

const std = @import("std");
const invariant = @import("invariant");
const html = @import("html");
const runtime = @import("runtime");
const platform = @import("platform");
const PageSession = @import("../page_session.zig").PageSession;
const dom_events = @import("../dom_events.zig");
const dom_domain = @import("dom.zig");

const log = std.log.scoped(.devtools);
const document_dump = html.document_dump;

pub const method = "Crane._craneWatchDocument";

pub const Changed = struct {
    pub const method = "Crane._craneDocumentChanged";
    pub const Params = struct { what: What };
};

pub const What = enum { changes, content };

/// Another question of the MCP server's (GitHub #2067): does the tab load, and when does it no more? `Crane._craneTellLoaded`, local-only too,
/// says whether it does (`loading`), a page that is on its way to it and one whose load is not over; where it does, `Crane._craneLoaded` follows,
/// once. It is never held (PageSession.holds): that a page has not come yet is what it is asked for.
pub const tell_loaded = "Crane._craneTellLoaded";

pub const Loaded = struct {
    pub const method = "Crane._craneLoaded";
    pub const Params = struct {};
};

/// The page's thread stands in a dialog that a page of another tab of its has opened, and answers nothing until somebody has answered that:
/// `by` is the other tab's target. Null: that dialog is closed. Said by itself, to the MCP server alone, by the devtools thread
/// (Server.tellHeld): as the dialog opens or closes, and at once to a page that comes while it is open.
pub const Held = struct {
    pub const method = "Crane._craneHeld";
    pub const Params = struct { by: ?[]const u8 = null };
};

pub const State = struct {
    on: std.EnumSet(What) = .empty,
    /// `Crane._craneLoaded` is owed.
    tells_loaded: bool = false,
    /// The timers that are armed.
    notices: std.EnumArray(What, ?*Notice) = .initFill(null),
    /// Of the Markdown that the client knows.
    content_hash: u64 = 0,
    /// How long the page took to make it, the last time.
    content_ms: u32 = 0,
};

/// Watch from now on what `on` has, and nothing else.
pub fn watch(session: *PageSession, on: std.EnumSet(What)) std.mem.Allocator.Error!void {
    const state = &session.states.Crane.watch;
    if (state.on.count() == 0 and on.count() != 0) try dom_events.registerWatch(session.side orelse return, session);
    if (state.on.count() != 0 and on.count() == 0) if (session.side) |side| dom_events.unregisterWatch(side, session);
    // What the client reads first is what there is now.
    if (on.contains(.content) and !state.on.contains(.content)) state.content_hash = contentHash(session) orelse 0;
    state.on = on;
    for (std.enums.values(What)) |what| if (!on.contains(what)) disarm(state, what);
}

/// Whether the client may hear of a change that has been made already.
pub fn looks(session: *const PageSession) bool {
    for (session.states.Crane.watch.notices.values) |notice| if (notice != null) return true;
    return false;
}

/// page.zig: the session's tab loads nothing any more.
pub fn stoppedLoading(session: *PageSession) void {
    const state = &session.states.Crane.watch;
    if (!state.tells_loaded) return;
    state.tells_loaded = false;
    session.emit(Loaded, .{});
}

/// The session ends.
pub fn sessionEnded(session: *PageSession) void {
    // (Registering alone can fail.)
    watch(session, .empty) catch |err| invariant.unexpected(err, @src());
}

/// dom_events.zig: something changed in a document of the session's Browser.
pub fn changed(session: *PageSession) void {
    const state = &session.states.Crane.watch;
    var on = state.on.iterator();
    while (on.next()) |what| arm(session, what);
}

/// A document's rendering was updated: a style sheet that came hides or shows what was there.
pub fn renderingUpdated(session: *PageSession) void {
    if (session.states.Crane.watch.on.contains(.content)) arm(session, .content);
}

/// Look again in a moment, unless that is on its way.
fn arm(session: *PageSession, what: What) void {
    const state = &session.states.Crane.watch;
    if (state.notices.get(what) != null) return;
    const document = dom_domain.topDocument(session) orelse return;
    const timer = document.ctx.getOptionalTimer() orelse return;
    const notice = session.allocator.create(Notice) catch return lost(what);
    notice.* = .{ .session = session, .allocator = session.allocator, .what = what };
    const delay_ms: u32 = switch (what) {
        .changes => 100,
        .content => @max(1000, 9 *| state.content_ms),
    };
    if (timer.setTimeoutOwned(delay_ms, Notice.fire, notice, Notice.drop) == 0) {
        session.allocator.destroy(notice);
        return lost(what);
    }
    state.notices.set(what, notice);
}

fn lost(what: What) void {
    log.warn("out of memory: a watcher does not hear of the document's {t}", .{what});
}

fn disarm(state: *State, what: What) void {
    if (state.notices.get(what)) |notice| notice.session = null;
    state.notices.set(what, null);
}

/// A timer that is armed. Its document's loop owns it, and runs it or drops it: a navigation takes the timer with it, and tells the client of
/// the new document itself.
const Notice = struct {
    /// Null: the session has ended, or watches no more.
    session: ?*PageSession,
    allocator: std.mem.Allocator,
    what: What,

    fn fire(context: ?*anyopaque) void {
        const self: *Notice = @ptrCast(@alignCast(context.?));
        defer self.allocator.destroy(self);
        const session = self.session orelse return;
        const state = &session.states.Crane.watch;
        state.notices.set(self.what, null);
        if (self.what == .content) {
            const hash = contentHash(session) orelse return;
            if (hash == state.content_hash) return;
            state.content_hash = hash;
        }
        session.emit(Changed, .{ .what = self.what });
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Notice = @ptrCast(@alignCast(context.?));
        if (self.session) |session| session.states.Crane.watch.notices.set(self.what, null);
        self.allocator.destroy(self);
    }
};

/// Of the page's Markdown, as get_page_markdown gives it by default.
fn contentHash(session: *PageSession) ?u64 {
    const document = dom_domain.topDocument(session) orelse return null;
    const began_ms = platform.monotonicMillis();
    defer session.states.Crane.watch.content_ms = std.math.lossyCast(u32, platform.monotonicMillis() - began_ms);
    var dump = document_dump.dump(session.allocator, document, .{ .format = .markdown, .markdown = .{ .mode = .fit } }) catch return null;
    defer dump.deinit(session.allocator);
    return std.hash.Wyhash.hash(0, dump.text);
}
