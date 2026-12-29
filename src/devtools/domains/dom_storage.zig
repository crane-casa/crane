//! The DOMStorage domain on page sessions (GitHub #714): a client reads and writes the
//! localStorage and sessionStorage of the tab's documents, and hears of each change to
//! them, whoever makes it - a script of the tab, one of another tab or process, a client.
//!
//! What Chrome 160 answers to each command and each form of an id, and what it tells of
//! each change: wpt-results/lanes/cmds1/evidence/domstorage714/chrome160.txt. Firefox and
//! Safari have no DevTools protocol; their inspectors show the same areas. Which event
//! goes with which change, and the text of its error, are Chrome's
//! (third_party/blink/renderer/modules/storage/inspector_dom_storage_agent.cc,
//! BSD-3-Clause; THIRD_PARTY_NOTICES.md).
//!
//! An area is found by a frame of the tab that has it: `storageKey` as the event has it,
//! or, without one, `securityOrigin`. No frame, no area.
//!
//! The client's change is the user's and no document's: each document with the area has
//! its storage event, the tab's own among them (Chrome 160 the same), so a page takes it
//! up as it does another tab's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const frames = @import("../frames.zig");
const storage_keys = @import("../storage_keys.zig");
const S = protocol.DOMStorage;
const events = dom.storage_events;

pub const State = struct { enabled: bool = false };

/// What the browser keeps for the tab's next page (page_domains.Kept).
pub const Kept = State;

pub fn keep(session: *PageSession, _: Allocator) Allocator.Error!Kept {
    return session.states.DOMStorage;
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    if (kept.enabled) listen(session) catch {};
}

pub fn enable(session: *PageSession, _: S.enable.Params) !S.enable.Result {
    try listen(session);
    return .{};
}

pub fn disable(session: *PageSession, _: S.disable.Params) !S.disable.Result {
    sessionEnded(session);
    return .{};
}

fn listen(session: *PageSession) Allocator.Error!void {
    const state = &session.states.DOMStorage;
    const browser = session.browser orelse return;
    if (state.enabled) return;
    try (try browser.scope.of(events.Listeners)).add(.{ .context = session, .heard = &heard });
    state.enabled = true;
}

pub fn sessionEnded(session: *PageSession) void {
    const state = &session.states.DOMStorage;
    if (!state.enabled) return;
    state.enabled = false;
    const browser = session.browser orelse return;
    if (browser.scope.existing(events.Listeners)) |listeners| listeners.remove(session);
}

pub fn getDOMStorageItems(session: *PageSession, params: S.getDOMStorageItems.Params) !S.getDOMStorageItems.Result {
    var read: Read = .{ .window = try find(session, &params.storageId), .kind = kindOf(&params.storageId), .arena = session.arena.? };
    try inRealmOf(session, read.window, &read, Read.steps);
    return .{ .entries = try read.result };
}

pub fn setDOMStorageItem(session: *PageSession, params: S.setDOMStorageItem.Params) !S.setDOMStorageItem.Result {
    try write(session, &params.storageId, .{ .set = .{ .key = params.key, .value = params.value } });
    return .{};
}

pub fn removeDOMStorageItem(session: *PageSession, params: S.removeDOMStorageItem.Params) !S.removeDOMStorageItem.Result {
    try write(session, &params.storageId, .{ .remove = params.key });
    return .{};
}

pub fn clear(session: *PageSession, params: S.clear.Params) !S.clear.Result {
    try write(session, &params.storageId, .clear);
    return .{};
}

// ============================================================================
// An area
// ============================================================================

fn kindOf(id: *const S.StorageId) events.Kind {
    return if (id.isLocalStorage) .local else .session;
}

/// The Window of a frame of the tab that has the area `id`.
fn find(session: *PageSession, id: *const S.StorageId) !*runtime.Instance {
    if (session.browser) |browser| if (dom.browser_state.existingNavigablesIn(browser.scope)) |navigables| for (navigables.contexts()) |bc| {
        if (bc.is_closed or bc.orphaned or bc.getTop().id != session.tab) continue;
        const window = frames.windowOf(bc) orelse continue;
        const key = (try dom.global_settings.storageKeyOf(window)) orelse continue;
        const is_it = if (id.storageKey) |wanted| std.mem.eql(u8, wanted, try storage_keys.write(session.arena.?, key)) else if (id.securityOrigin) |wanted| std.mem.eql(u8, wanted, key.origin) else false;
        if (is_it) return window;
    };
    return session.fail("Frame not found for the given storage id");
}

fn inRealmOf(session: *PageSession, window: *runtime.Instance, call: anytype, steps: *const fn (?*anyopaque) void) !void {
    engine.runInRealm(window.ctx, steps, call) catch return session.fail("Frame not found for the given storage id");
}

const Read = struct {
    window: *runtime.Instance,
    kind: events.Kind,
    arena: Allocator,
    result: anyerror![]const S.Item = &.{},

    fn steps(data: ?*anyopaque) void {
        const self: *Read = @ptrCast(@alignCast(data.?));
        self.result = self.items();
    }

    /// In the order that `key()` numbers them.
    fn items(self: *const Read) ![]const S.Item {
        const area = try switch (self.kind) {
            .local => interfaces.Window.get_localStorage(self.window),
            .session => interfaces.Window.get_sessionStorage(self.window),
        };
        const all = try self.arena.alloc(S.Item, try interfaces.Storage.get_length(area));
        for (all, 0..) |*item, i| {
            const key = (try interfaces.Storage.call_key(area, @intCast(i))) orelse return error.InvalidState;
            const value = (try interfaces.Storage.call_getItem(area, key)) orelse return error.InvalidState;
            const pair = try self.arena.alloc([]const u8, 2);
            pair[0] = try self.arena.dupe(u8, key.asSlice());
            pair[1] = try self.arena.dupe(u8, value.asSlice());
            item.* = pair;
        }
        return all;
    }
};

/// A value that the area has no room for is an error: Chrome 160 answers {}, and stores
/// nothing, so a client that seeds an area does not learn that it has not.
fn write(session: *PageSession, id: *const S.StorageId, change: events.Write) !void {
    const Call = struct {
        window: *runtime.Instance,
        kind: events.Kind,
        change: events.Write,
        result: events.WriteError!void = {},

        fn steps(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.result = events.write(self.window, self.kind, self.change);
        }
    };
    var call: Call = .{ .window = try find(session, id), .kind = kindOf(id), .change = change };
    try inRealmOf(session, call.window, &call, Call.steps);
    call.result catch |err| return switch (err) {
        error.QuotaExceededError => session.fail("The storage of this origin has no room for the value"),
        error.SecurityError => session.fail("The document has no access to storage"),
        error.OutOfMemory => error.OutOfMemory,
    };
}

// ============================================================================
// What changes
// ============================================================================

/// An area changed, in the tab or elsewhere: the client hears of the tab's session storage,
/// and of a local storage that a frame of the tab has.
fn heard(context: *anyopaque, change: *const events.Heard) void {
    const session: *PageSession = @ptrCast(@alignCast(context));
    if (!inTab(session, change)) return;
    var arena_state: std.heap.ArenaAllocator = .init(session.allocator);
    defer arena_state.deinit();
    const id: S.StorageId = .{
        .securityOrigin = change.storage_key.origin,
        .storageKey = storage_keys.write(arena_state.allocator(), change.storage_key) catch return,
        .isLocalStorage = change.kind == .local,
    };
    const key = change.key orelse return session.emit(S.domStorageItemsCleared, .{ .storageId = id });
    const new = change.new_value orelse return session.emit(S.domStorageItemRemoved, .{ .storageId = id, .key = key });
    const old = change.old_value orelse return session.emit(S.domStorageItemAdded, .{ .storageId = id, .key = key, .newValue = new });
    session.emit(S.domStorageItemUpdated, .{ .storageId = id, .key = key, .oldValue = old, .newValue = new });
}

fn inTab(session: *PageSession, change: *const events.Heard) bool {
    if (change.kind == .session) return change.tab == session.tab;
    const navigables = dom.browser_state.existingNavigablesIn(session.browser.?.scope) orelse return false;
    for (navigables.contexts()) |bc| {
        if (bc.is_closed or bc.orphaned or bc.getTop().id != session.tab) continue;
        const key = (dom.global_settings.storageKeyOf(frames.windowOf(bc) orelse continue) catch return false) orelse continue;
        if (key.equals(change.storage_key)) return true;
    }
    return false;
}
