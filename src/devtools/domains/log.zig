//! The Log domain on page sessions (lane cdph, P4; design 3.11): accepted
//! per session, as every runner enables it. Log.entryAdded carries the
//! browser's own messages about the page - network errors, CSP and
//! permissions-policy violations, interventions (Blink's InspectorLogAgent)
//! - from their report points; the page's console output is Runtime's
//! (consoleAPICalled), not Log's.
//!
//! A tab's entries are kept for a Log.enable that comes later (`Storage`:
//! Blink's ConsoleMessageStorage, which Log.enable replays), whether or not
//! a session listens, while the remote end is on the Browser (the storage
//! is the BrowserSide's, so a Browser with no devtools pays nothing).

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine");
const runtime = @import("runtime");
const PageSession = @import("../page_session.zig").PageSession;
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const host_bridge = @import("../host_bridge.zig");
const contexts = @import("../contexts.zig");
const Refused = @import("../refusals.zig").Told.Said;
const protocol = @import("../protocol/root.zig");
const L = protocol.Log;
const html = @import("html");
const dom = @import("dom");
const perf = dom.performance_monitor;

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
    /// Log.startViolationsReport's thresholds were asked for.
    violations: bool = false,
    /// Those thresholds, as subscribed: what a crashed tab's reload
    /// subscribes again (GH #420; Blink keeps them in the agent's state).
    /// OWNED.
    settings: std.ArrayListUnmanaged(Setting) = .empty,
};

pub const Setting = struct { violation: perf.Violation, threshold_ns: i64 };

/// InspectorLogAgent::enable (third_party/blink/renderer/core/inspector/
/// inspector_log_agent.cc, BSD): already enabled, nothing more; otherwise
/// InnerEnable - the tab's kept entries go out, before the answer.
pub fn enable(session: *PageSession, params: L.enable.Params) !L.enable.Result {
    _ = params;
    if (session.states.Log.enabled) return .{};
    session.states.Log.enabled = true;
    if (session.side) |side| replay(session, &side.log_storage);
    return .{};
}

pub fn disable(session: *PageSession, params: L.disable.Params) !L.disable.Result {
    _ = params;
    unsubscribe(session);
    session.states.Log = .{};
    return .{};
}

pub fn sessionEnded(session: *PageSession) void {
    unsubscribe(session);
}

fn unsubscribe(session: *PageSession) void {
    session.states.Log.settings.clearAndFree(session.allocator);
    if (!session.states.Log.violations) return;
    session.states.Log.violations = false;
    const browser = session.browser orelse return;
    const monitor = perf.Monitor.of(browser.scope) catch return;
    monitor.unsubscribeAll(session);
}

/// The tab's kept entries go (InspectorLogAgent::clear -> storage_->Clear()):
/// a later Log.enable, in any session on the tab, replays none of them.
pub fn clear(session: *PageSession, params: L.clear.Params) !L.clear.Result {
    _ = params;
    if (session.side) |side| side.log_storage.clearTab(side.allocator, session.tab);
    return .{};
}

/// The session hears the violations named, each at its threshold
/// (InspectorLogAgent::startViolationsReport: the earlier settings go,
/// unknown names are skipped) through the Browser's performance monitor
/// (dom.performance_monitor: Blink's PerformanceMonitor).
pub fn startViolationsReport(session: *PageSession, params: L.startViolationsReport.Params) !L.startViolationsReport.Result {
    if (!session.states.Log.enabled) return session.fail("Log is not enabled");
    const browser = session.browser orelse return session.fail("Violations are not supported for this target");
    const monitor = perf.Monitor.of(browser.scope) catch return session.fail("Violations are not supported for this target");
    monitor.unsubscribeAll(session);
    session.states.Log.violations = true;
    session.states.Log.settings.clearRetainingCapacity();
    for (params.config) |setting| {
        const violation = perf.Violation.ofName(@tagName(setting.name)) orelse continue;
        const threshold_ns: i64 = std.math.lossyCast(i64, setting.threshold * std.time.ns_per_ms);
        try monitor.subscribe(.{ .context = session, .tab = session.tab, .report = onViolation }, violation, threshold_ns);
        try session.states.Log.settings.append(session.allocator, .{ .violation = violation, .threshold_ns = threshold_ns });
    }
    return .{};
}

pub fn stopViolationsReport(session: *PageSession, params: L.stopViolationsReport.Params) !L.stopViolationsReport.Result {
    _ = params;
    unsubscribe(session);
    return .{};
}

/// A violation the session subscribed to: InspectorLogAgent::
/// ReportGenericViolation - source violation, level verbose. Sent to the
/// session only, never kept: Blink's agent makes the message and calls its
/// own ConsoleMessageAdded, past the page's ConsoleMessageStorage.
fn onViolation(context: *anyopaque, violation: perf.Violation, text: []const u8, url: []const u8) void {
    _ = violation;
    const session: *PageSession = @ptrCast(@alignCast(context));
    if (!session.states.Log.enabled) return;
    session.emit(L.entryAdded, .{ .entry = .{
        .source = .violation,
        .level = .verbose,
        .text = text,
        .timestamp = wallMs(),
        .url = if (url.len > 0) url else null,
    } });
}

// ============================================================================
// Entries (Blink's InspectorLogAgent::ConsoleMessageAdded)
// ============================================================================

/// Runtime.Timestamp: milliseconds since the epoch.
fn wallMs() f64 {
    return @as(f64, @floatFromInt(@import("platform").wallNow().ns_since_epoch)) / std.time.ns_per_ms;
}

/// `entry` is kept for the tab (ConsoleMessageStorage::AddConsoleMessage
/// tells the agents - probe::ConsoleMessageAdded - and stores it), and
/// Log.entryAdded goes to every session on `tab` with the domain enabled.
pub fn emitToTab(side: *BrowserSide, tab: u64, entry: L.LogEntry) void {
    side.log_storage.add(side.allocator, tab, entry) catch {};
    for (side.sessions.items) |s| {
        if (s.tab != tab or !s.states.Log.enabled) continue;
        s.emit(L.entryAdded, .{ .entry = entry });
    }
}

/// Who hears what the browser itself says in the consoles of the side's
/// Browser (dom.console_messages): Blink's InspectorLogAgent::
/// ConsoleMessageAdded, for a message that is no script's.
pub fn listener(side: *BrowserSide) dom.console_messages.Listener {
    return .{ .context = side, .hears = hears, .violated = @import("../issues.zig").violated };
}

fn hears(context: *anyopaque, window: *runtime.Instance, message: *const dom.console_messages.Message) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const tab = (dom.browser_state.browsingContextOf(window) orelse return).getTop().id;
    var arena_state: std.heap.ArenaAllocator = .init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // All of it while somebody hears it; an entry that is kept for who
    // comes later has the place alone (V8InspectorImpl::captureStackTrace).
    emitToTab(side, tab, entryOf(arena, message, runningStack(side, arena, for (side.sessions.items) |s| {
        if (s.tab == tab and s.states.Log.enabled) break 200;
    } else 1)));
}

/// `message` as the log has it, in `arena`: a page's, or a worker's.
pub fn entryOf(arena: Allocator, message: *const dom.console_messages.Message, stack: ?protocol.Runtime.StackTrace) L.LogEntry {
    return .{
        .source = switch (message.source) {
            .security => .security,
            .network => .network,
            .other => .other,
        },
        .level = switch (message.level) {
            .info => .info,
            .warning => .warning,
            .@"error" => .@"error",
        },
        .text = printable(arena, message.text),
        .timestamp = wallMs(),
        // Both, where Chrome gives the stack alone: Playwright and Puppeteer
        // read these two.
        .url = if (message.url.len > 0) printable(arena, message.url) else null,
        .lineNumber = if (message.line > 0) message.line - 1 else null,
        .stackTrace = stack,
    };
}

/// `text` as JSON can carry it: a header that it has words of may have any
/// byte.
fn printable(arena: Allocator, text: []const u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return text;
    return std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(text)}) catch "";
}

/// The stack of the script that runs, at most `max` calls of it, in `arena`;
/// null when none does.
pub fn runningStack(side: *BrowserSide, arena: Allocator, max: u32) ?protocol.Runtime.StackTrace {
    if (comptime !contexts.have_inspector) return null;
    return stackOf((side.browser orelse return null).agent orelse return null, arena, max);
}

/// `runningStack` of `agent`, a page's or a worker's.
pub fn stackOf(agent: *engine.Agent, arena: Allocator, max: u32) ?protocol.Runtime.StackTrace {
    if (comptime !contexts.have_inspector) return null;
    const json = (engine.inspectorStackTrace(agent, max, arena) catch return null) orelse return null;
    const stack = std.json.parseFromSliceLeaky(protocol.Runtime.StackTrace, arena, json, .{ .ignore_unknown_fields = true }) catch return null;
    return if (stack.callFrames.len > 0) stack else null;
}

/// A fetch of the tab's was refused by a rule of the web's (refusals.zig),
/// for the document at `page`: Blink's ResourceLoader::HandleError, which
/// says so before the request ends.
pub fn refused(side: *BrowserSide, tab: u64, said: Refused, page: []const u8) void {
    emitToTab(side, tab, refusalOf(said, page));
}

/// What `said` is as the log has it; `page`: the document's URL, "" for a worker.
pub fn refusalOf(said: Refused, page: []const u8) L.LogEntry {
    return .{
        .source = said.source,
        .level = .@"error",
        .category = said.category,
        .text = said.text,
        .timestamp = wallMs(),
        .url = if (page.len > 0) page else null,
    };
}

/// A fetch of the tab's failed (the fetch observer's loadingFailed, not for
/// a cancellation): Blink's FrameConsole::DidFailLoading - "Failed to load
/// resource" and the error's description, source network, level error, the
/// failing URL and the request's id; `by_cors`: a rule of CORS refused it.
pub fn loadingFailed(side: *BrowserSide, tab: u64, url: []const u8, request_id: []const u8, error_text: []const u8, by_cors: bool) void {
    var buffer: [256]u8 = undefined;
    const text = if (error_text.len > 0)
        std.fmt.bufPrint(&buffer, "Failed to load resource: {s}", .{error_text}) catch "Failed to load resource"
    else
        "Failed to load resource";
    emitToTab(side, tab, .{
        .source = .network,
        .level = .@"error",
        .category = if (by_cors) .cors else null,
        .text = text,
        .timestamp = wallMs(),
        .url = if (url.len > 0) url else null,
        .networkRequestId = if (request_id.len > 0) request_id else null,
    });
}

/// A response of 400 or more for a fetch of the tab: Blink's
/// ResourceLoadObserverForFrame::DidReceiveResponse - "Failed to load
/// resource: the server responded with a status of <status> (<text>)".
pub fn errorResponse(side: *BrowserSide, tab: u64, url: []const u8, request_id: []const u8, status: u16, status_text: []const u8) void {
    var buffer: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "Failed to load resource: the server responded with a status of {d} ({s})", .{ status, status_text }) catch "Failed to load resource";
    emitToTab(side, tab, .{
        .source = .network,
        .level = .@"error",
        .text = text,
        .timestamp = wallMs(),
        .url = if (url.len > 0) url else null,
        .networkRequestId = if (request_id.len > 0) request_id else null,
    });
}

// ============================================================================
// The kept entries (Blink's ConsoleMessageStorage)
// ============================================================================

/// A document, by identity and slab generation (the navigation observer's).
const DocumentRef = html.navigation.observer.DocumentRef;

/// Each tab's Log entries, kept for a Log.enable that comes later - Blink's
/// ConsoleMessageStorage, one per Page (third_party/blink/renderer/core/
/// inspector/console_message_storage.cc, BSD): AddConsoleMessage keeps at
/// most kMaxConsoleMessageCount (1000), dropping the oldest and counting it
/// (expired_count_); Clear empties both. A page's storage is emptied when
/// its main frame commits a new document for a regular reason
/// (DocumentLoader::DidCommitNavigation -> Page::DidCommitLoad,
/// third_party/blink/renderer/core/page/page.cc - read, not copied: LGPL),
/// and by InspectorLogAgent::clear. A javascript: URL's or XSLT's
/// replacement document, and the initial empty document, do not reach
/// Page::DidCommitLoad: the page's entries stay. A page the back/forward
/// cache keeps is a Page of its own in Chrome, with its own storage, which
/// shows again when the page is restored: here the entries of the page a
/// regular commit left are parked by its document, and a restore of that
/// document takes them back.
///
/// Kept by the BrowserSide (`log_storage`), on the Browser's thread. The
/// tabs are few, so lists, searched (no hash map to tombstone).
pub const Storage = struct {
    /// The page each tab shows now.
    pages: std.ArrayList(Page) = .empty,
    /// Pages a commit left, for a restore of their document (oldest first;
    /// as many as the Browser's back/forward cache keeps).
    parked: std.ArrayList(Page) = .empty,

    /// Blink's kMaxConsoleMessageCount.
    pub const max_entries = 1000;

    pub const Page = struct {
        tab: u64,
        /// The document the page shows, from its top-level commits; null
        /// when none was seen (the remote end came after it).
        document: ?DocumentRef = null,
        /// The entries: in order while fewer than `max_entries`; once full,
        /// a ring whose oldest is at `head`.
        ring: std.ArrayList(KeptEntry) = .empty,
        head: usize = 0,
        /// How many the bound dropped since the last clear.
        expired: u64 = 0,

        fn clearEntries(self: *Page, allocator: Allocator) void {
            for (self.ring.items) |*kept| kept.free(allocator);
            self.ring.deinit(allocator);
            self.ring = .empty;
            self.head = 0;
            self.expired = 0;
        }

        fn deinit(self: *Page, allocator: Allocator) void {
            self.clearEntries(allocator);
        }

        fn shows(self: *const Page, document: DocumentRef) bool {
            const mine = self.document orelse return false;
            return mine.document == document.document and mine.generation == document.generation;
        }
    };

    pub fn deinit(self: *Storage, allocator: Allocator) void {
        for (self.pages.items) |*page| page.deinit(allocator);
        self.pages.deinit(allocator);
        for (self.parked.items) |*page| page.deinit(allocator);
        self.parked.deinit(allocator);
        self.* = .{};
    }

    fn indexOf(self: *const Storage, tab: u64) ?usize {
        for (self.pages.items, 0..) |page, i| if (page.tab == tab) return i;
        return null;
    }

    fn current(self: *Storage, tab: u64) ?*Page {
        const i = self.indexOf(tab) orelse return null;
        return &self.pages.items[i];
    }

    /// Keep a copy of `entry` for `tab`'s page; when it has `max_entries`
    /// already, its oldest goes and is counted.
    pub fn add(self: *Storage, allocator: Allocator, tab: u64, entry: L.LogEntry) Allocator.Error!void {
        var copy: KeptEntry = try .of(allocator, entry);
        errdefer copy.free(allocator);
        const page = self.current(tab) orelse blk: {
            try self.pages.append(allocator, .{ .tab = tab });
            break :blk &self.pages.items[self.pages.items.len - 1];
        };
        if (page.ring.items.len < max_entries) {
            try page.ring.append(allocator, copy);
            return;
        }
        page.ring.items[page.head].free(allocator);
        page.ring.items[page.head] = copy;
        page.head = (page.head + 1) % max_entries;
        page.expired += 1;
    }

    /// Log.clear (InspectorLogAgent::clear -> ConsoleMessageStorage::Clear):
    /// the entries of `tab`'s page and their count go; the page stays.
    pub fn clearTab(self: *Storage, allocator: Allocator, tab: u64) void {
        if (self.current(tab)) |page| page.clearEntries(allocator);
    }

    /// The tab is gone: its page and its parked pages go.
    pub fn forgetTab(self: *Storage, allocator: Allocator, tab: u64) void {
        if (self.indexOf(tab)) |i| {
            var page = self.pages.swapRemove(i);
            page.deinit(allocator);
        }
        var i: usize = 0;
        while (i < self.parked.items.len) {
            if (self.parked.items[i].tab != tab) {
                i += 1;
                continue;
            }
            var page = self.parked.orderedRemove(i);
            page.deinit(allocator);
        }
    }

    /// Top-level traversable `tab` committed `document` for `kind`, or
    /// showed it again from the back/forward cache (`restored`); the
    /// Browser's cache keeps at most `parked_cap` pages.
    pub fn committed(self: *Storage, allocator: Allocator, tab: u64, document: DocumentRef, kind: html.navigation.observer.CommitKind, restored: bool, parked_cap: usize) void {
        if (restored) {
            // Not a commit in Blink: the restored Page, with the storage it
            // had, is shown again; the page left keeps its own.
            self.park(allocator, tab, parked_cap);
            const page = self.takeParked(tab, document) orelse Page{ .tab = tab, .document = document };
            self.pages.append(allocator, page) catch {
                var lost = page;
                lost.deinit(allocator);
            };
            return;
        }
        switch (kind) {
            // Page::DidCommitLoad: a new page's storage, empty.
            .regular => {
                self.park(allocator, tab, parked_cap);
                self.pages.append(allocator, .{ .tab = tab, .document = document }) catch {};
            },
            // The same page goes on with a replacement document.
            .javascript_url, .xslt => if (self.current(tab)) |page| {
                page.document = document;
            },
            // The first document of a traversable: nothing kept yet.
            .initialization => {},
        }
    }

    /// `tab`'s page leaves: parked by its document when it has entries and
    /// a document to be found by - the oldest parked one going when there
    /// are more than `cap`, as the cache's oldest page leaves first
    /// (src/browser/back_forward_cache.zig) - else freed.
    fn park(self: *Storage, allocator: Allocator, tab: u64, cap: usize) void {
        const i = self.indexOf(tab) orelse return;
        var page = self.pages.swapRemove(i);
        if (cap == 0 or page.document == null or (page.ring.items.len == 0 and page.expired == 0)) {
            page.deinit(allocator);
            return;
        }
        self.parked.append(allocator, page) catch {
            page.deinit(allocator);
            return;
        };
        while (self.parked.items.len > cap) {
            var oldest = self.parked.orderedRemove(0);
            oldest.deinit(allocator);
        }
    }

    fn takeParked(self: *Storage, tab: u64, document: DocumentRef) ?Page {
        for (self.parked.items, 0..) |*page, i| {
            if (page.tab == tab and page.shows(document)) return self.parked.orderedRemove(i);
        }
        return null;
    }

    /// `tab`'s kept entries, oldest first, each to `visit`, after the
    /// count of those dropped.
    pub fn each(self: *Storage, tab: u64, context: anytype, comptime visit: fn (@TypeOf(context), expired: u64, entry: ?*const L.LogEntry) void) void {
        const page = self.current(tab) orelse return;
        if (page.expired > 0) visit(context, page.expired, null);
        const n = page.ring.items.len;
        for (0..n) |i| visit(context, 0, &page.ring.items[(page.head + i) % n].entry);
    }
};

/// An entry that is kept, with all that it says in memory of its own. No entry
/// has arguments; none is kept.
const KeptEntry = struct {
    entry: L.LogEntry,
    memory: std.heap.ArenaAllocator.State,

    fn of(allocator: Allocator, entry: L.LogEntry) Allocator.Error!KeptEntry {
        var arena_state: std.heap.ArenaAllocator = .init(allocator);
        errdefer arena_state.deinit();
        const arena = arena_state.allocator();
        var copy = entry;
        if (entry.workerId) |id| copy.workerId = try arena.dupe(u8, id);
        copy.args = null;
        copy.text = try arena.dupe(u8, entry.text);
        if (entry.url) |url| copy.url = try arena.dupe(u8, url);
        if (entry.networkRequestId) |id| copy.networkRequestId = try arena.dupe(u8, id);
        if (entry.stackTrace) |stack| copy.stackTrace = try stackIn(arena, stack);
        return .{ .entry = copy, .memory = arena_state.state };
    }

    /// `stack` with all that it says in `arena`.
    fn stackIn(arena: Allocator, stack: protocol.Runtime.StackTrace) Allocator.Error!protocol.Runtime.StackTrace {
        var copy = stack;
        if (stack.description) |text| copy.description = try arena.dupe(u8, text);
        const calls = try arena.dupe(protocol.Runtime.CallFrame, stack.callFrames);
        for (calls) |*call| {
            call.functionName = try arena.dupe(u8, call.functionName);
            call.scriptId = try arena.dupe(u8, call.scriptId);
            call.url = try arena.dupe(u8, call.url);
        }
        copy.callFrames = calls;
        if (stack.parent) |parent| {
            const its = try arena.create(protocol.Runtime.StackTrace);
            its.* = try stackIn(arena, parent.*);
            copy.parent = its;
        }
        if (stack.parentId) |id| copy.parentId = .{
            .id = try arena.dupe(u8, id.id),
            .debuggerId = if (id.debuggerId) |debugger| try arena.dupe(u8, debugger) else null,
        };
        return copy;
    }

    fn free(self: *KeptEntry, allocator: Allocator) void {
        self.memory.promote(allocator).deinit();
        self.* = undefined;
    }
};

/// InspectorLogAgent::InnerEnable's replay to `session`: when entries were
/// dropped, a warning saying how many ("<n> log entries are not shown.",
/// source other, timestamp 0), then each kept entry as it was made.
fn replay(session: *PageSession, storage: *Storage) void {
    replayTo(session, storage, session.tab);
}

/// `replay` to a page's or a worker's session of what is kept for `tab`.
pub fn replayTo(session: anytype, storage: *Storage, tab: u64) void {
    const Visit = struct {
        fn send(s: @TypeOf(session), expired: u64, entry: ?*const L.LogEntry) void {
            if (entry) |e| return s.emit(L.entryAdded, .{ .entry = e.* });
            var buffer: [64]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d} log entries are not shown.", .{expired}) catch return;
            s.emit(L.entryAdded, .{ .entry = .{ .source = .other, .level = .warning, .text = text, .timestamp = 0 } });
        }
    };
    storage.each(tab, session, Visit.send);
}

/// A milestone of the Browser's navigables, whether or not a session
/// listens (BrowserSide.fanOutNavigation): a top-level traversable's commit
/// - its navigable id is its tab's - goes to the storage with its kind
/// (Storage.committed); a child navigable's commit is not its page's.
/// A main document's own error response (errorResponse, at its response)
/// is cleared with the rest at its regular commit, as in Chrome, where
/// DocumentLoader::CommitNavigation reports it
/// (RecordConsoleMessagesForCommit) before DidCommitNavigation reaches
/// Page::DidCommitLoad: a session listening then hears it, a later
/// Log.enable does not.
pub fn onMilestone(side: *BrowserSide, milestone: *const host_bridge.Milestone) void {
    const commit = switch (milestone.event) {
        .committed => |c| c,
        else => return,
    };
    const browser = side.browser orelse return;
    const navigables = dom.browser_state.existingNavigablesIn(browser.scope) orelse return;
    const bc = navigables.byId(milestone.navigable_id) orelse return;
    if (bc.parent != null) return;
    side.log_storage.committed(side.allocator, milestone.navigable_id, commit.document, commit.kind, commit.restored, browser.config.back_forward_cache_size);
}

/// The page that the tab shows again has its entries again
/// (`Storage.committed`), and a session with the domain enabled hears them:
/// Blink's agent restores (InspectorLogAgent::Restore -> InnerEnable).
pub fn onNavigation(session: *PageSession, milestone: *const host_bridge.Milestone) void {
    if (milestone.navigable_id != session.tab or !session.states.Log.enabled) return;
    switch (milestone.event) {
        .committed => |committed| if (committed.restored) if (session.side) |side| replay(session, &side.log_storage),
        else => {},
    }
}

/// The tab is gone: its kept entries go with it.
pub fn tabGone(side: *BrowserSide, tab: u64) void {
    side.log_storage.forgetTab(side.allocator, tab);
}

fn testEntry(text: []const u8) L.LogEntry {
    return .{ .source = .network, .level = .@"error", .text = text, .timestamp = 1, .url = "https://a.test/x", .networkRequestId = "7" };
}

/// What `Storage.each` visited, for the tests.
const Seen = struct {
    expired: u64 = 0,
    first: [16]u8 = undefined,
    first_len: usize = 0,
    last: [16]u8 = undefined,
    last_len: usize = 0,
    count: usize = 0,

    fn visit(self: *Seen, expired: u64, entry: ?*const L.LogEntry) void {
        const e = entry orelse {
            self.expired = expired;
            return;
        };
        if (self.count == 0) {
            @memcpy(self.first[0..e.text.len], e.text);
            self.first_len = e.text.len;
        }
        @memcpy(self.last[0..e.text.len], e.text);
        self.last_len = e.text.len;
        self.count += 1;
    }

    fn of(storage: *Storage, tab: u64) Seen {
        var seen: Seen = .{};
        storage.each(tab, &seen, visit);
        return seen;
    }
};

test "a tab keeps at most 1000 entries, the oldest dropped and counted; Log.clear and the tab's end empty it" {
    const allocator = std.testing.allocator;
    var storage: Storage = .{};
    defer storage.deinit(allocator);
    var buffer: [16]u8 = undefined;
    for (0..Storage.max_entries + 2) |i| {
        try storage.add(allocator, 1, testEntry(try std.fmt.bufPrint(&buffer, "e{d}", .{i})));
    }
    try storage.add(allocator, 2, testEntry("other tab"));

    const seen = Seen.of(&storage, 1);
    try std.testing.expectEqual(@as(u64, 2), seen.expired);
    try std.testing.expectEqual(@as(usize, Storage.max_entries), seen.count);
    try std.testing.expectEqualStrings("e2", seen.first[0..seen.first_len]);
    try std.testing.expectEqualStrings("e1001", seen.last[0..seen.last_len]);

    storage.clearTab(allocator, 1);
    const cleared = Seen.of(&storage, 1);
    try std.testing.expectEqual(@as(usize, 0), cleared.count);
    try std.testing.expectEqual(@as(u64, 0), cleared.expired);
    try std.testing.expectEqual(@as(usize, 1), Seen.of(&storage, 2).count);
    storage.forgetTab(allocator, 2);
    try std.testing.expectEqual(@as(usize, 0), Seen.of(&storage, 2).count);
}

test "only a regular commit starts a new page's entries; a restore shows its own page's again (Blink's CommitReason, Page::DidCommitLoad)" {
    const allocator = std.testing.allocator;
    var storage: Storage = .{};
    defer storage.deinit(allocator);
    var a_doc: u8 = 0;
    var b_doc: u8 = 0;
    var c_doc: u8 = 0;
    const a: DocumentRef = .{ .document = &a_doc, .generation = 1 };
    const b: DocumentRef = .{ .document = &b_doc, .generation = 1 };
    const js: DocumentRef = .{ .document = &c_doc, .generation = 1 };

    // The initial about:blank, then page A (regular) with an entry.
    storage.committed(allocator, 1, .{ .document = &a_doc, .generation = 0 }, .initialization, false, 8);
    storage.committed(allocator, 1, a, .regular, false, 8);
    try storage.add(allocator, 1, testEntry("on a"));
    // A javascript: URL's document replaces A's: the same page, kept.
    storage.committed(allocator, 1, js, .javascript_url, false, 8);
    try std.testing.expectEqual(@as(usize, 1), Seen.of(&storage, 1).count);
    // Page B (regular): a new page, empty; A's (now the javascript: URL
    // document's) parked.
    storage.committed(allocator, 1, b, .regular, false, 8);
    try std.testing.expectEqual(@as(usize, 0), Seen.of(&storage, 1).count);
    try storage.add(allocator, 1, testEntry("on b"));
    // Back to the javascript: URL's document from the cache: its page's
    // entry again, and B's parked.
    storage.committed(allocator, 1, js, .regular, true, 8);
    const back = Seen.of(&storage, 1);
    try std.testing.expectEqual(@as(usize, 1), back.count);
    try std.testing.expectEqualStrings("on a", back.first[0..back.first_len]);
    // Forward to B from the cache.
    storage.committed(allocator, 1, b, .regular, true, 8);
    const forward = Seen.of(&storage, 1);
    try std.testing.expectEqualStrings("on b", forward.first[0..forward.first_len]);
    // A restore of a document whose page was not parked shows nothing.
    var d_doc: u8 = 0;
    storage.committed(allocator, 1, .{ .document = &d_doc, .generation = 1 }, .regular, true, 8);
    try std.testing.expectEqual(@as(usize, 0), Seen.of(&storage, 1).count);
}

test "parked pages are as many as the back/forward cache keeps, the oldest leaving first" {
    const allocator = std.testing.allocator;
    var storage: Storage = .{};
    defer storage.deinit(allocator);
    var docs: [3]u8 = .{ 0, 0, 0 };
    const x: DocumentRef = .{ .document = &docs[0], .generation = 1 };
    const y: DocumentRef = .{ .document = &docs[1], .generation = 1 };
    const z: DocumentRef = .{ .document = &docs[2], .generation = 1 };
    storage.committed(allocator, 1, x, .regular, false, 1);
    try storage.add(allocator, 1, testEntry("x"));
    storage.committed(allocator, 1, y, .regular, false, 1);
    try storage.add(allocator, 1, testEntry("y"));
    // A third page: y's is parked, x's (the oldest) leaves.
    storage.committed(allocator, 1, z, .regular, false, 1);
    storage.committed(allocator, 1, x, .regular, true, 1);
    try std.testing.expectEqual(@as(usize, 0), Seen.of(&storage, 1).count);
    storage.committed(allocator, 1, y, .regular, true, 1);
    const kept = Seen.of(&storage, 1);
    try std.testing.expectEqualStrings("y", kept.first[0..kept.first_len]);
    // A slab generation that moved on is another document.
    storage.committed(allocator, 1, .{ .document = &docs[1], .generation = 2 }, .regular, false, 1);
    storage.committed(allocator, 1, .{ .document = &docs[1], .generation = 3 }, .regular, true, 1);
    try std.testing.expectEqual(@as(usize, 0), Seen.of(&storage, 1).count);
}

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// InspectorLogAgent's state: enabled, and the violations it reports, each with its
/// threshold.
pub const Kept = struct {
    enabled: bool = false,
    violations: bool = false,
    settings: []const Setting = &.{},
};

pub fn keep(session: *PageSession, _: Allocator) Allocator.Error!Kept {
    const s = &session.states.Log;
    return .{ .enabled = s.enabled, .violations = s.violations, .settings = s.settings.items };
}

/// Enabled again - the next page's tab has no kept entries to replay - and
/// subscribed to the same thresholds.
pub fn restore(session: *PageSession, kept: *const Kept) void {
    const s = &session.states.Log;
    s.enabled = kept.enabled;
    if (!kept.violations) return;
    const browser = session.browser orelse return;
    const monitor = perf.Monitor.of(browser.scope) catch return;
    s.violations = true;
    for (kept.settings) |setting| {
        monitor.subscribe(.{ .context = session, .tab = session.tab, .report = onViolation }, setting.violation, setting.threshold_ns) catch continue;
    }
    s.settings.clearRetainingCapacity();
    s.settings.appendSlice(session.allocator, kept.settings) catch {};
}
