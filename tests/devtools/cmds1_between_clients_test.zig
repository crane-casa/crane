//! What one MCP client's tool does while another client's waits (GitHub #1847). The tool that waited goes on with what is so then, and not with
//! what was so before; and what one tool has not finished yet is not taken for done by another.
//!
//! Which tool is served when is chance. `Meanwhile` lets another client act at one moment of a tool's work, so each run has the same order.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const mcp = devtools.mcp;
const Session = mcp.session.Session;
const Turns = mcp.client.Client.Turns;
const Harness = @import("mcp1_harness.zig").Harness;
const FirstPage = @import("cmds1_first_page_site.zig");
const give_up = @import("give_up");
const page_events = @import("page_events.zig");

const Meanwhile = struct {
    h: *Harness,
    own: Turns = undefined,
    /// Whether it is time: asked when a tool lets others have their turn.
    now: *const fn (self: *Meanwhile, session: *Session) bool,
    /// What the other client does.
    does: *const fn (self: *Meanwhile) anyerror!void,
    done: bool = false,
    /// `begin`'s.
    thread: ?std.Thread = null,
    message: []const u8 = undefined,
    answer: []const u8 = "",
    is_over: std.atomic.Value(bool) = .init(false),

    /// `self` stays where it is until `stop`.
    fn start(self: *Meanwhile) void {
        const session = self.h.hold();
        defer self.h.letGo();
        self.own = session.turns.?;
        session.turns = .{ .context = self, .give = give };
        // Before each answer.
        session.client.own_turn_ms = 0;
    }

    fn stop(self: *Meanwhile) !void {
        if (self.thread) |thread| thread.join();
        const session = self.h.hold();
        session.turns = self.own;
        session.client.own_turn_ms = 10;
        self.h.letGo();
        try testing.expect(self.done);
    }

    fn give(context: *anyopaque, ms: i64) void {
        const self: *Meanwhile = @ptrCast(@alignCast(context));
        if (self.done or !self.now(self, self.h.mcp_server.session)) return self.own.give(self.own.context, ms);
        self.done = true;
        // The lock is given back.
        self.h.letGo();
        defer _ = self.h.hold();
        self.does(self) catch |err| std.debug.panic("{t}", .{err});
    }

    /// The other client's tool, whose `answer` is there after `stop`: on a thread of its own, for it may have to wait for the one that lets it act.
    /// It is over on return, or at work and lets others have their turn, with `asks` behind its first question.
    fn begin(self: *Meanwhile, tool: []const u8, arguments: []const u8, asks: bool) !void {
        self.message = try std.fmt.allocPrint(self.h.arena.allocator(), "{{\"jsonrpc\":\"2.0\",\"id\":1000,\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{s}}}}}", .{ tool, arguments });
        self.thread = try .spawn(.{}, run, .{self});
        const waiting: give_up.Deadline = .default();
        while (!self.is_over.load(.acquire)) {
            const session = self.h.hold();
            const waits = session.at_work.items.len == 2 and (!asks or session.client.expected.items.len == 2);
            self.h.letGo();
            if (waits) return;
            if (waiting.expired()) return error.NobodyCame;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        }
    }

    fn run(self: *Meanwhile) void {
        defer self.is_over.store(true, .release);
        const answer = self.h.mcp_server.handle(std.heap.page_allocator, self.message) catch |err| std.debug.panic("{t}", .{err});
        self.answer = answer orelse "";
    }

    fn expectAnswer(self: *Meanwhile, text: []const u8) !void {
        defer std.heap.page_allocator.free(self.answer);
        errdefer std.debug.print("{s}\n{s}\n", .{ self.message, self.answer });
        try testing.expect(std.mem.indexOf(u8, self.answer, text) != null);
    }

    fn atOnce(_: *Meanwhile, _: *Session) bool {
        return true;
    }
};

/// `tool`'s answer has `text`.
fn expect(h: *Harness, tool: []const u8, arguments: []const u8, text: []const u8) !void {
    const said = try h.tool(tool, arguments);
    errdefer std.debug.print("{s} {s}\n{s}\n", .{ tool, arguments, said.text });
    try testing.expect(std.mem.indexOf(u8, said.text, text) != null);
}

/// `tool` says `text` before long.
fn comesTo(h: *Harness, tool: []const u8, arguments: []const u8, text: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        const said = try h.tool(tool, arguments);
        if (std.mem.indexOf(u8, said.text, text) != null) return;
        errdefer std.debug.print("{s} {s}\n{s}\n", .{ tool, arguments, said.text });
        try waiting.check(text);
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}

test "two clients that close a page each leave the last one open" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try expect(&h, "new_page", "{\"url\":\"about:blank\"}", "2: ");
    var other: Meanwhile = .{ .h = &h, .now = Meanwhile.atOnce, .does = struct {
        fn closes(other: *Meanwhile) !void {
            try other.begin("close_page", "{\"pageId\":2}", false);
        }
    }.closes };
    other.start();
    try expect(&h, "close_page", "{\"pageId\":1}", "2: about:blank [selected]");
    try other.stop();
    try other.expectAnswer("The last open page cannot be closed.");
}

test "a new page that does not come leaves the page selected that another client has selected meanwhile" {
    for ([_]bool{ false, true }) |is_there| {
        errdefer std.debug.print("the new page is there: {}\n", .{is_there});
        var h: Harness = .{};
        try h.start();
        defer h.stop();
        // (The page is looked at once, and is selected with no question to it then.)
        try expect(&h, "select_page", "{\"pageId\":1}", "1: about:blank [selected]");
        try expect(&h, "new_page", "{\"url\":\"about:blank\"}", "2: about:blank [selected]");
        var other: Meanwhile = .{ .h = &h, .now = if (is_there) struct {
            fn isSelected(_: *Meanwhile, session: *Session) bool {
                return session.selected.?.id == 3;
            }
        }.isSelected else Meanwhile.atOnce, .does = struct {
            fn selects(other: *Meanwhile) !void {
                try other.begin("select_page", "{\"pageId\":1}", false);
            }
        }.selects };
        other.start();
        const said = try h.tool("new_page", "{\"url\":\"http://127.0.0.1:1/\"}");
        try testing.expect(said.is_error);
        try other.stop();
        try other.expectAnswer("## Pages");
        try expect(&h, "list_pages", "{}", "1: about:blank [selected]\n2: about:blank");
    }
}

test "a page that another client closes while it is selected is no page" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try expect(&h, "new_page", "{\"url\":\"about:blank\"}", "2: ");
    try expect(&h, "new_page", "{\"url\":\"about:blank\"}", "3: ");
    // It was not looked at yet, and is asked something for it.
    {
        defer h.letGo();
        h.hold().pages.items[1].focus_emulated = false;
    }
    var other: Meanwhile = .{
        .h = &h,
        .now = Meanwhile.atOnce,
        .does = struct {
            fn closes(other: *Meanwhile) !void {
                // (As a tool that has closed it does, and as an event that says so.)
                const session = other.h.hold();
                defer other.h.letGo();
                session.pageClosed(session.pageById(2).?);
            }
        }.closes,
    };
    other.start();
    try expect(&h, "select_page", "{\"pageId\":2}", "Error: No page found");
    try other.stop();
    try expect(&h, "list_pages", "{}", "3: about:blank [selected]");
}

/// How often the browser said that somebody has come to a page.
const Attached = struct {
    own: mcp.client.EventSink,
    count: u32 = 0,

    fn heard(context: *anyopaque, method: []const u8, params: std.json.Value, session_id: []const u8) void {
        const self: *Attached = @ptrCast(@alignCast(context));
        if (std.mem.eql(u8, method, "Target.attachedToTarget")) self.count += 1;
        self.own.on_event(self.own.context, method, params, session_id);
    }

    fn fate(context: *anyopaque, session_id: []const u8) mcp.client.Fate {
        const self: *Attached = @ptrCast(@alignCast(context));
        return self.own.fate.?(self.own.context, session_id);
    }
};

const waits_for_its_word = "{\"pageId\":1,\"timeout\":" ++ std.fmt.comptimePrint("{d}", .{give_up.floor_ms}) ++ ",\"events\":[{\"type\":\"console\",\"text\":\"its word\"}]}";
const says_its_word = "{\"pageId\":1,\"function\":\"() => { console.log('its word'); return 'said' }\"}";

test "a tool that waits for an event and another client's on the same page set it up once" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    // It is looked at, and no more than that.
    try expect(&h, "select_page", "{\"pageId\":1}", "1: about:blank [selected]");
    var attached: Attached = undefined;
    {
        const session = h.hold();
        defer h.letGo();
        attached = .{ .own = session.client.sink.? };
        session.client.sink = .{ .context = &attached, .on_event = Attached.heard, .fate = Attached.fate };
    }
    defer {
        h.hold().client.sink = attached.own;
        h.letGo();
    }
    var other: Meanwhile = .{ .h = &h, .now = Meanwhile.atOnce, .does = struct {
        fn speaks(other: *Meanwhile) !void {
            try other.begin("evaluate_script", says_its_word, false);
        }
    }.speaks };
    other.start();
    try expect(&h, "wait_for_event", waits_for_its_word, "its word");
    try other.stop();
    try other.expectAnswer("said");
    try testing.expectEqual(1, attached.count);
}

test "two tools that look into one page's document at once make what they need there once" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try h.evaluateBetweenCalls("document.body.innerHTML = '<p>it is there'; 1");
    // The page is set up with the first tool.
    try expect(&h, "list_console_messages", "{\"pageId\":1}", "no console messages");
    // Each asks the page the same, one answer after the other. (What was made twice is a leak.)
    var other: Meanwhile = .{ .h = &h, .now = Meanwhile.atOnce, .does = struct {
        fn looks(other: *Meanwhile) !void {
            try other.begin("wait_for", "{\"pageId\":1,\"text\":[\"it is there\"]}", true);
        }
    }.looks };
    other.start();
    try expect(&h, "wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"element\",\"selector\":\"p\"}]}", "events[0] (element)");
    try other.stop();
    try other.expectAnswer("found.");
}

test "a tool waits for the page of the command line while another client's asks how far it is" {
    var client: FirstPage.Client = undefined;
    try client.start("/first", true, false);
    defer client.stop();
    var other: Meanwhile = .{ .h = &client.h, .now = Meanwhile.atOnce, .does = struct {
        fn asks(other: *Meanwhile) !void {
            try other.begin("evaluate_script", "{\"pageId\":1,\"function\":\"() => location.pathname\"}", false);
        }
    }.asks };
    other.start();
    try expect(&client.h, "list_pages", "{}", "/first");
    try other.stop();
    try other.expectAnswer("/first");
}

/// Another tool takes what the browser has said out of the queue: the answer that a tool waits for, and a message that came behind it.
const Taker = struct {
    session: *Session,
    is_done: bool = false,

    fn give(context: *anyopaque, _: i64) void {
        const self: *Taker = @ptrCast(@alignCast(context));
        const client = &self.session.client;
        if (self.is_done) return testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
        self.is_done = true;
        client.post("Runtime.evaluate", "{\"expression\":\"go()\"}", self.session.pages.items[0].session_id) catch |err| std.debug.panic("{t}", .{err});
        // go's own answer, the one that is waited for, and the message.
        const waiting: give_up.Deadline = .default();
        while (client.link.queued() < 3 and waiting.on("the page's answers")) testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
        _ = client.pump(0) catch |err| std.debug.panic("{t}", .{err});
    }
};

test "what came behind an answer is recorded once its tool has made something of the answer, whoever takes it out" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try expect(&h, "list_console_messages", "{\"pageId\":1}", "no console messages");
    const session = h.hold();
    defer h.letGo();
    const page = session.pages.items[0];
    var taker: Taker = .{ .session = session };
    session.client.own_turn_ms = 0;
    session.client.turns = .{ .context = &taker, .give = Taker.give };
    defer {
        session.client.own_turn_ms = 10;
        session.client.turns = null;
    }
    var answer = try session.client.call("Runtime.evaluate", "{\"awaitPromise\":true,\"expression\":\"new Promise(done => { go = () => { done(); setTimeout(() => console.log('behind it')); }; })\"}", page.session_id, give_up.floor_ms);
    answer.deinit();
    try testing.expect(taker.is_done);
    try testing.expectEqual(0, page.console.currentItems().len);
    session.client.turns = null;
    const deadline: give_up.Deadline = .default();
    while (page.console.currentItems().len == 0) {
        try deadline.check("the message behind the answer");
        _ = try session.client.pump(10);
    }
    try testing.expectEqual(1, page.console.currentItems().len);
}

test "navigate_page names the dialog that the next page opens, behind the question whether to leave the last one" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try expect(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => { addEventListener('beforeunload', e => e.preventDefault()); return 'asks' }\"}", "asks");
    const said = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<script>alert('hello')</script>\"}");
    errdefer std.debug.print("{s}\n", .{said.text});
    for ([_][]const u8{ "Accepted a beforeunload dialog.", "# Open dialog\nalert: hello." }) |text| try testing.expect(std.mem.indexOf(u8, said.text, text) != null);
    try expect(&h, "handle_dialog", "{\"pageId\":1,\"action\":\"accept\"}", "Successfully accepted the dialog");
}

test "back says that its time is over where the page does not come to it, and the page goes back when it does" {
    const site = try page_events.Site.start(testing.allocator, &.{ .{ "/a", "<!doctype html><title>a</title>", "" }, .{ "/b", "<!doctype html><title>b</title>", "" }, .{ "/slow", "", "" } });
    defer site.stop();
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const arena = h.arena.allocator();
    for ([_][]const u8{ "a", "b" }) |name| try expect(&h, "navigate_page", try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/{s}\"}}", .{ site.listener.port(), name }), "Successfully navigated");
    // Its thread stands in a script that waits for the server.
    site.hold("/slow");
    defer site.letGo();
    try h.evaluateBetweenCalls("setTimeout(() => { const request = new XMLHttpRequest(); request.open('GET', '/slow', false); request.send() }), 1");
    try testing.expect(site.awaitHeld());
    // The time is over each time that the tool looks for an answer: for that to where the page has been too, which is said beside its script. So it is over
    // of the step alone, which was asked for (GitHub #2348).
    const limit = give_up.assertedTimeout(1, "the tool's own limit is what the answer has to name");
    var late: Late = .{ .ms = limit };
    late.begin(&h);
    const said = try h.tool("navigate_page", try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"type\":\"back\",\"timeout\":{d}}}", .{limit}));
    late.end(&h);
    errdefer std.debug.print("{s}\n", .{said.text});
    try testing.expect(std.mem.startsWith(u8, said.text, "Unable to navigate back in the selected page: Navigation timeout of 1 ms exceeded."));
    site.letGo();
    // As by Chrome, the page takes it once its script has ended.
    try comesTo(&h, "list_pages", "{}", "\n1: a (");
}

/// The tools of a session look for no answer before `ms` have gone by since they asked, or looked the last time.
const Late = struct {
    ms: u64,
    own: ?Turns = null,

    fn begin(self: *Late, h: *Harness) void {
        const session = h.hold();
        defer h.letGo();
        self.own = session.turns;
        session.turns = .{ .context = self, .give = give };
        session.client.own_turn_ms = 0;
    }

    fn end(self: *Late, h: *Harness) void {
        const session = h.hold();
        defer h.letGo();
        session.turns = self.own;
        session.client.own_turn_ms = 10;
    }

    fn give(context: *anyopaque, _: i64) void {
        const self: *Late = @ptrCast(@alignCast(context));
        // (A sleep is that long at least.)
        testing.io.sleep(.fromMilliseconds(@intCast(self.ms + 1)), .awake) catch {};
    }
};

/// The site answers once a tool that waits lets others have their turn.
const LetsGo = struct {
    site: *page_events.Site,

    fn give(context: *anyopaque, _: i64) void {
        const self: *LetsGo = @ptrCast(@alignCast(context));
        self.site.letGo();
        testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
};

test "a question that a tool has for the debugger of a page ends when the page is closed before it is asked there" {
    const site = try page_events.Site.start(testing.allocator, &.{ .{ "/a", "<!doctype html><title>a</title>", "" }, .{ "/slow", "", "" } });
    defer site.stop();
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const arena = h.arena.allocator();
    try expect(&h, "navigate_page", try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/a\"}}", .{site.listener.port()}), "Successfully navigated");
    try expect(&h, "new_page", "{\"url\":\"about:blank\"}", "2: about:blank [selected]");
    try expect(&h, "list_console_messages", "{\"pageId\":2}", "no console messages");
    // The thread of both pages stands in a script of the first one's, and comes to neither the question nor the end of the page.
    site.hold("/slow");
    defer site.letGo();
    try h.evaluateBetweenCalls("setTimeout(() => { const request = new XMLHttpRequest(); request.open('GET', '/slow', false); request.send() }), 1");
    try testing.expect(site.awaitHeld());
    const session = h.hold();
    defer h.letGo();
    const page = session.pageById(2).?;
    const debugger = try arena.dupe(u8, page.debugger_session_id.?);
    try session.client.post("Target.closeTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\"}}", .{page.target_id}), "");
    var goes: LetsGo = .{ .site = site };
    session.client.own_turn_ms = 0;
    session.client.turns = .{ .context = &goes, .give = LetsGo.give };
    defer {
        session.client.own_turn_ms = 10;
        session.client.turns = null;
    }
    // The page is told of as closed with its own session, behind the debugger's. That one had no page then, and the tool waited its thirty seconds.
    try testing.expectError(error.PageClosed, session.client.call("Debugger.setSkipAllPauses", "{\"skip\":true}", debugger, give_up.floor_ms));
}
