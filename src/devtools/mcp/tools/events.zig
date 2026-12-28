//! wait_for_event (GitHub #1494): wait for the first of several things on a page, and tell which. Crane's own (schemas/crane.json).
//!
//! An agent that waits for an answer, a message or an error asked for it again and again, a call each time, and a page that says something
//! between two calls told nobody. What others have: Chrome DevTools MCP waits for a text (its `wait_for`, which Crane has as it is),
//! Playwright's server for a text that comes or goes (`browser_wait_for`: "waits for the first one to happen"); in Playwright's library the
//! same is `page.waitForEvent()`, whence the name.
//!
//! - What has happened since the last tool that acted on the page began counts too (happenings.zig): nothing is missed between a click and
//!   this call. A wait that follows one that told something goes on behind that.
//! - A text or an element is looked for in the page as it is, so one that is there ends the wait at once.
//! - The call rests in between (`Session.rest`), so other clients, and this one, are served meanwhile.
//! - Nothing in time is an answer and no error: an agent calls again to go on waiting, as Chrome's server says of its own tool that waits for
//!   a person's comment.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json_value = @import("../json_value.zig");
const registry = @import("../tools.zig");
const Context = registry.Context;
const Tool = registry.Tool;
const session_mod = @import("../session.zig");
const Page = session_mod.Page;
const response_mod = @import("../response.zig");
const Response = response_mod.Response;
const console = @import("../console.zig");
const network = @import("../network.zig");
const happenings = @import("../happenings.zig");
const text_util = @import("../text.zig");
const snapshot_tools = @import("snapshot.zig");

pub const list = [_]Tool{
    // Not what was downloaded meanwhile: the next tool says that, and this one what was waited for.
    .{ .name = "wait_for_event", .page_tool = true, .crane = true, .tells_downloads = false, .waits = true, .run = waitForEvent },
};

/// The definition's `timeout`: as wait_for's when nothing is said, and as long as a client's own limit is likely to be at most.
pub const default_timeout_ms = 30_000;
pub const longest_timeout_ms = 300_000;
/// The definition's `events`: how many.
const most_events = 20;
/// Of a message's own text in the answer; the whole of a console message is in get_console_message.
const most_of_text = 2_000;

/// One of the things that are waited for.
const Wanted = struct {
    type: Type,
    text: ?[]const u8,
    url: ?[]const u8,
    selector: ?[]const u8,
    level: ?[]const u8,

    const Type = enum {
        console,
        request,
        websocket,
        eventsource,
        text,
        textGone,
        element,
        elementGone,
        navigation,
        dialog,
        download,
        page,

        /// It is looked for in the page as it is, and not among what has happened.
        fn inPage(self: Type) bool {
            return switch (self) {
                .text, .textGone, .element, .elementGone => true,
                else => false,
            };
        }

        /// Which members say something about an event of the type.
        fn takes(self: Type, member: Member) bool {
            return switch (member) {
                .text => switch (self) {
                    .console, .websocket, .eventsource, .text, .textGone => true,
                    else => false,
                },
                .url => switch (self) {
                    .request, .websocket, .eventsource, .navigation, .download, .page => true,
                    else => false,
                },
                .selector => self == .element or self == .elementGone,
                .level => self == .console,
            };
        }

        /// The member without which there is nothing to look for.
        fn needs(self: Type) ?Member {
            return switch (self) {
                .text, .textGone => .text,
                .element, .elementGone => .selector,
                else => null,
            };
        }
    };
    const Member = enum { text, url, selector, level };

    /// The `index`th of the call's events, or the error that says what is wrong with it. The schema has checked its members' types.
    fn read(ctx: *Context, index: usize, object: std.json.ObjectMap) !Wanted {
        const kind = std.meta.stringToEnum(Type, registry.stringArg(object, "type").?).?;
        for (std.enums.values(Member)) |member| {
            const given = registry.stringArg(object, @tagName(member)) != null;
            if (given and !kind.takes(member)) return ctx.fail("events[{d}]: {t} says nothing about an event of the type {t}.", .{ index, member, kind });
            if (!given and kind.needs() == member) return ctx.fail("events[{d}]: an event of the type {t} needs a {t}.", .{ index, kind, member });
        }
        return .{
            .type = kind,
            .text = registry.stringArg(object, "text"),
            .url = registry.stringArg(object, "url"),
            .selector = registry.stringArg(object, "selector"),
            .level = registry.stringArg(object, "level"),
        };
    }

    /// Whether `one` is it.
    fn is(self: *const Wanted, ctx: *Context, page: *Page, one: *const happenings.Happening) bool {
        const its: Type = switch (one.kind) {
            .console => .console,
            .request => .request,
            .websocket => .websocket,
            .eventsource => .eventsource,
            .navigation => .navigation,
            .dialog => .dialog,
            .download => .download,
            .page => .page,
        };
        if (self.type != its) return false;
        switch (one.kind) {
            .console => {
                const message = page.console.byId(one.ref) orelse return false;
                if (self.level) |level| if (!std.mem.eql(u8, level, message.type)) return false;
                return has(message.text, self.text);
            },
            .request => return has((page.network.requests.byId(one.ref) orelse return false).url, self.url),
            // Its address as it is now: a page that was opened has its own a moment later.
            .page => return has((ctx.session.pageById(one.ref) orelse return false).url, self.url),
            else => return has(one.url orelse "", self.url) and has(one.text orelse "", self.text),
        }
    }

    fn has(all: []const u8, part: ?[]const u8) bool {
        return std.mem.indexOf(u8, all, part orelse return true) != null;
    }
};

fn waitForEvent(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const target = page.?;
    const session = ctx.session;
    const given = args.get("events").?.array.items;
    if (given.len > most_events) return ctx.fail("events: {d} are too many, {d} are the most.", .{ given.len, most_events });
    const wanted = try ctx.arena.alloc(Wanted, given.len);
    for (given, wanted, 0..) |one, *slot, i| slot.* = try .read(ctx, i, one.object);
    const timeout_ms: i64 = if (registry.numberArg(args, "timeout")) |t| (if (t > 0) json_value.whole(i64, @min(t, longest_timeout_ms)) else default_timeout_ms) else default_timeout_ms;

    const began = session.clock.nowMs();
    if (session.watcher) |watcher| watcher.attend();
    defer if (session.watcher) |watcher| watcher.leave();
    const looks = for (wanted) |*want| {
        if (want.type.inPage()) break true;
    } else false;
    if (looks) try session.lookInto(target, true);
    defer if (looks) session.lookInto(target, false) catch {};
    ctx.look_timeout_ms = 2_000;
    // The page's documents as they were at the last look.
    var seen: u64 = 0;
    // What has been looked at; `from` stays for the wait that finds nothing.
    var next = target.happenings.from;
    var nameless: Nameless = .{};
    var rested = false;
    while (true) {
        if (ctx.request.cancelled) return error.Cancelled;
        if (target.closed) return error.PageClosed;
        if (target.crashed) return error.PageCrashed;
        const now = session.clock.nowMs();
        nameless.is_told = now >= @min(began + timeout_ms, (nameless.since orelse now) + Nameless.longest_ms);
        if (try first(ctx, target, wanted, &next, &nameless)) |found| return tell(ctx, target, wanted, found, if (rested) session.clock.nowMs() - began else null, response);
        // A page that a dialog holds answers nothing, and nothing happens in it until that is answered.
        if (target.standsIn() != null) return error.DialogOpen;
        if (looks and seen != target.document_changes) {
            const as_they_are = target.document_changes;
            if (try inPage(ctx, target, wanted)) |found| return tell(ctx, target, wanted, found, if (rested) session.clock.nowMs() - began else null, response);
            if (!ctx.unanswered) {
                seen = as_they_are;
                // Whatever came with the page's answers is looked at first.
                continue;
            }
            // It was busy: again in a moment.
        }
        const left = began + timeout_ms - session.clock.nowMs();
        if (left <= 0 or (session.watcher != null and session.watcher.?.stopping.load(.acquire))) return nothing(ctx, target, timeout_ms, response);
        rested = true;
        try session.rest(if (nameless.since) |since| @max(1, @min(left, since + Nameless.longest_ms - session.clock.nowMs())) else left, ctx.request);
    }
}

/// A page that was opened and has no address yet: it goes to it after it was made, and is told with it. One that is given none
/// (`window.open()`) is told after a second.
const Nameless = struct {
    /// When one was seen first.
    since: ?i64 = null,
    /// It is told as it is.
    is_told: bool = false,

    const longest_ms = 1_000;
};

const Found = struct { index: usize, happening: ?happenings.Happening };

/// The first of `wanted` that has happened on `page` and has not been told, or that is so now.
fn first(ctx: *Context, page: *Page, wanted: []const Wanted, next: *u64, nameless: *Nameless) !?Found {
    for (page.happenings.since(@min(next.*, page.happenings.from))) |*one| {
        // A page that was opened is looked at again: it goes to its address after it was made.
        if (one.number < next.* and one.kind != .page) continue;
        for (wanted, 0..) |*want, i| if (want.is(ctx, page, one)) {
            if (one.kind == .page and !nameless.is_told and ctx.session.pageById(one.ref).?.url.len == 0) {
                if (nameless.since == null) nameless.since = ctx.session.clock.nowMs();
                continue;
            }
            page.happenings.from = one.number + 1;
            return .{ .index = i, .happening = one.* };
        };
    }
    next.* = page.happenings.next;
    // A dialog holds the page until it is answered.
    if (page.dialog != null) for (wanted, 0..) |*want, i| if (want.type == .dialog) return .{ .index = i, .happening = null };
    return null;
}

fn isThere(ctx: *Context, page: *Page, want: *const Wanted) !bool {
    if (want.selector) |selector| return try snapshot_tools.elementOnPage(ctx, page, selector) orelse error.NoSelector;
    return snapshot_tools.textOnPage(ctx, page, &.{.{ .string = want.text.? }});
}

/// The first of `wanted` that is so in the page's documents as they are.
fn inPage(ctx: *Context, page: *Page, wanted: []const Wanted) !?Found {
    // A wait may look a thousand times: what a look takes goes with it.
    var scratch: std.heap.ArenaAllocator = .init(ctx.session.allocator);
    defer scratch.deinit();
    var look = ctx.*;
    look.arena = scratch.allocator();
    look.unanswered = false;
    defer ctx.unanswered = look.unanswered;
    for (wanted, 0..) |*want, i| {
        if (!want.type.inPage()) continue;
        const there = isThere(&look, page, want) catch |err| switch (err) {
            error.NoSelector => return ctx.fail("events[{d}]: {s} is not a valid CSS selector.", .{ i, want.selector.? }),
            // Its first command had no answer in time.
            error.Timeout => {
                look.unanswered = true;
                return null;
            },
            else => return err,
        };
        if (look.unanswered) return null;
        if (there == (want.type == .text or want.type == .element)) return .{ .index = i, .happening = null };
    }
    return null;
}

/// The answer: which it was, and what it was in the words of the tools that list such things. It has copies: the page's records go on while the
/// answer is put together.
fn tell(ctx: *Context, page: *Page, wanted: []const Wanted, found: Found, after_ms: ?i64, response: *Response) !void {
    const a = ctx.arena;
    const kind = wanted[found.index].type;
    if (after_ms) |ms| try response.line("events[{d}] ({t}) came after {d} ms:", .{ found.index, kind, ms }) else try response.line("events[{d}] ({t}) had already come:", .{ found.index, kind });
    var event: std.json.ObjectMap = .empty;
    try event.put(a, "index", .{ .integer = @intCast(found.index) });
    try event.put(a, "type", .{ .string = @tagName(kind) });
    if (found.happening) |one| switch (one.kind) {
        .console => {
            const message = page.console.byId(one.ref).?;
            var out: std.Io.Writer.Allocating = .init(a);
            try console.writeConcise(&out.writer, message, 1, null);
            try response.lines.append(a, out.written());
            try event.put(a, "msgid", .{ .integer = one.ref });
            try event.put(a, "level", .{ .string = try a.dupe(u8, message.type) });
            try event.put(a, "text", .{ .string = try a.dupe(u8, message.text) });
        },
        .request => {
            const request = page.network.requests.byId(one.ref).?;
            const status = try request.statusText(a);
            try response.lines.append(a, try network.concise(a, request.id, request.method, request.url, status));
            try event.put(a, "reqid", .{ .integer = one.ref });
            try event.put(a, "method", .{ .string = try a.dupe(u8, request.method) });
            try event.put(a, "url", .{ .string = try a.dupe(u8, request.url) });
            try event.put(a, "status", .{ .string = try a.dupe(u8, status) });
        },
        .websocket, .eventsource => {
            const words = try a.dupe(u8, try text_util.truncateText(a, one.text.?, most_of_text, .{}));
            try response.line("{s}: {s}", .{ one.url.?, words });
            try event.put(a, "url", .{ .string = try a.dupe(u8, one.url.?) });
            try event.put(a, "text", .{ .string = words });
        },
        .navigation => {
            const url = try a.dupe(u8, one.url.?);
            try response.lines.append(a, url);
            try event.put(a, "url", .{ .string = url });
        },
        .download => {
            const words = try a.dupe(u8, one.text.?);
            try response.lines.append(a, words);
            try event.put(a, "url", .{ .string = try a.dupe(u8, one.url.?) });
            try event.put(a, "text", .{ .string = words });
        },
        .page => {
            try event.put(a, "pageId", .{ .integer = one.ref });
            ctx.session.refreshTitles();
            if (ctx.session.pageById(one.ref)) |opened| {
                try response.lines.append(a, try response_mod.pageLabel(a, opened));
                try event.put(a, "url", .{ .string = try a.dupe(u8, opened.url) });
            } else try response.line("{d}: closed again", .{one.ref});
        },
        // The answer shows an open one of itself, whatever was waited for. This one is closed again: a tool has answered it.
        .dialog => if (page.dialog == null) {
            const words = try a.dupe(u8, one.text.?);
            try response.lines.append(a, words);
            try event.put(a, "text", .{ .string = words });
        },
    };
    switch (kind) {
        .dialog => if (page.dialog) |dialog| try event.put(a, "text", .{ .string = try a.dupe(u8, dialog.message) }),
        .text, .textGone => {
            try response.lines.append(a, wanted[found.index].text.?);
            try event.put(a, "text", .{ .string = wanted[found.index].text.? });
        },
        .element, .elementGone => {
            try response.lines.append(a, wanted[found.index].selector.?);
            try event.put(a, "selector", .{ .string = wanted[found.index].selector.? });
        },
        else => {},
    }
    response.own_members = try members(a, .{ .object = event }, after_ms orelse 0);
}

/// Nothing came: how long it was waited for, and what there was meanwhile.
fn nothing(ctx: *Context, page: *Page, timeout_ms: i64, response: *Response) !void {
    const a = ctx.arena;
    const names = [_][2][]const u8{
        .{ "console message", "console messages" },
        .{ "request", "requests" },
        .{ "WebSocket message", "WebSocket messages" },
        .{ "event stream message", "event stream messages" },
        .{ "navigation", "navigations" },
        .{ "dialog", "dialogs" },
        .{ "download", "downloads" },
        .{ "new page", "new pages" },
    };
    var counts: [names.len]usize = @splat(0);
    for (page.happenings.since(page.happenings.from)) |*one| counts[@backingInt(one.kind)] += 1;
    var others: std.ArrayList([]const u8) = .empty;
    for (counts, names) |count, name| if (count != 0) try others.append(a, try std.fmt.allocPrint(a, "{d} {s}", .{ count, name[@intFromBool(count != 1)] }));
    const meanwhile = if (others.items.len == 0) "The page did nothing meanwhile." else try std.fmt.allocPrint(a, "The page did this meanwhile: {s}.", .{try std.mem.join(a, ", ", others.items)});
    try response.line("None of the events came in {d} ms. {s} Call wait_for_event again to go on waiting.", .{ timeout_ms, meanwhile });
    response.own_members = try members(a, .null, timeout_ms);
}

fn members(arena: Allocator, event: std.json.Value, waited_ms: i64) !std.json.ObjectMap {
    var object: std.json.ObjectMap = .empty;
    try object.put(arena, "event", event);
    try object.put(arena, "waitedMs", .{ .integer = waited_ms });
    return object;
}
