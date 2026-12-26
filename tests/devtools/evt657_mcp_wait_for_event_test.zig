//! `wait_for_event`, an MCP tool of Crane's own (GitHub #1494): it waits for the first of several things on a page and tells which. An
//! agent that wants to know whether an answer has come asked again and again, one call after the other, and what came between two calls
//! told nobody.
//!
//! Chrome DevTools MCP waits for a text (`wait_for`), Playwright's server for a text that comes or goes. Both let a wait stop every
//! other client's calls, or have one client only.

const std = @import("std");
const testing = std.testing;
const rig_mod = @import("evt657_mcp_rig.zig");
const Rig = rig_mod.Rig;
const Site = @import("evt657_mcp_site.zig").Site;
const give_up = @import("give_up");

/// `scene` over each of the two transports.
fn overBoth(scene: *const fn (rig: *Rig) anyerror!void) !void {
    for ([_]rig_mod.Transport{ .stdio, .http }) |transport| {
        var rig: Rig = .{ .transport = transport };
        try rig.start();
        defer {
            // Whatever still waits is late by now.
            rig.clock.advance(std.time.ms_per_hour);
            rig.stop();
        }
        scene(&rig) catch |err| {
            std.debug.print("over {t}: {t}\n", .{ transport, err });
            return err;
        };
    }
}

fn args(rig: *Rig, comptime format: []const u8, values: anytype) ![]const u8 {
    return std.fmt.allocPrint(rig.arena.allocator(), format, values);
}

/// Runs a function on page 1, as an agent does.
fn onPage(rig: *Rig, function: []const u8) ![]const u8 {
    return rig.run("evaluate_script", try args(rig, "{{\"pageId\":1,\"function\":{f}}}", .{std.json.fmt(function, .{})}));
}

/// What `wait_for_event` says of `events` on page 1.
fn waitFor(rig: *Rig, events: []const u8) ![]const u8 {
    return rig.run("wait_for_event", try args(rig, "{{\"pageId\":1,\"events\":{s}}}", .{events}));
}

/// `said` names the event, `events[0] (console)`, and says of it what `words` are.
fn expectEvent(said: []const u8, event: []const u8, words: []const u8) !void {
    const line = std.mem.indexOfScalar(u8, said, '\n') orelse {
        std.debug.print("no event: {s}\n", .{said});
        return error.NoEvent;
    };
    if (!std.mem.startsWith(u8, said, event)) {
        std.debug.print("expected {s}: {s}\n", .{ event, said });
        return error.AnotherEvent;
    }
    try testing.expectEqualStrings(words, said[line + 1 ..]);
}

test "tools/list has the tool, and says of it what an agent has to know" {
    var rig: Rig = .{ .transport = .stdio };
    try rig.start();
    defer rig.stop();
    const list = (try rig.call("tools/list", "{}")).object.get("tools").?.array.items;
    const tool = for (list) |tool| {
        if (std.mem.eql(u8, tool.object.get("name").?.string, "wait_for_event")) break tool.object;
    } else return error.NoSuchTool;
    const annotations = tool.get("annotations").?.object;
    try testing.expectEqualStrings("navigation", annotations.get("category").?.string);
    try testing.expect(annotations.get("readOnlyHint").?.bool);
    const properties = tool.get("inputSchema").?.object.get("properties").?.object;
    try testing.expect(properties.get("events").?.object.get("items").?.object.get("properties").?.object.get("type").?.object.get("enum").?.array.items.len == 12);
    // Its text is the whole answer (cmds1_mcp_one_answer_test.zig).
    try testing.expect(tool.get("outputSchema") == null);
}

test "what a page did since the last tool that acted on it counts, in the order in which it came, and once" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            _ = try onPage(rig, "() => { console.log('one'); console.error('two', 2); console.log('three'); }");
            // Reading is no act: what came is still there.
            _ = try rig.run("list_console_messages", "{\"pageId\":1}");
            try expectEvent(try waitFor(rig, "[{\"type\":\"request\"},{\"type\":\"console\"}]"), "events[1] (console) had already come", "msgid=1 [log] one (1 args)");
            try expectEvent(try waitFor(rig, "[{\"type\":\"console\",\"level\":\"error\"}]"), "events[0] (console) had already come", "msgid=2 [error] two 2 (2 args)");
            try expectEvent(try waitFor(rig, "[{\"type\":\"console\",\"text\":\"hre\"}]"), "events[0] (console) had already come", "msgid=3 [log] three (1 args)");
            // Another act: what came before it is of no interest any more.
            _ = try onPage(rig, "() => { console.log('four'); }");
            _ = try onPage(rig, "() => { console.log('five'); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"console\"}]"), "events[0] (console) had already come", "msgid=5 [log] five (1 args)");
        }
    }.scene);
}

test "nothing in time is no error: the answer says what else there was, and the next wait goes on from there" {
    var rig: Rig = .{ .transport = .stdio };
    try rig.start();
    defer rig.stop();
    _ = try onPage(&rig, "() => { console.log('here'); }");
    // The wait's own end is read first, then the time.
    rig.clock.jumpAfterNextRead(30_001);
    const said = try waitFor(&rig, "[{\"type\":\"console\",\"text\":\"there\"}]");
    try testing.expectEqualStrings("None of the events came in 30000 ms. The page did this meanwhile: 1 console message. Call wait_for_event again to go on waiting.", said);
    try expectEvent(try waitFor(&rig, "[{\"type\":\"console\"}]"), "events[0] (console) had already come", "msgid=1 [log] here (1 args)");
    rig.clock.jumpAfterNextRead(5);
    const short = try rig.run("wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"dialog\"}],\"timeout\":4}");
    try testing.expectEqualStrings("None of the events came in 4 ms. The page did nothing meanwhile. Call wait_for_event again to go on waiting.", short);
}

test "another call is answered while one waits, and what it does ends the wait" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            // The clock stands still: only the page can end this wait.
            const waits = try rig.begin("wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"dialog\"},{\"type\":\"console\",\"text\":\"go\"}]}");
            try rig.begun(waits);
            _ = try rig.run("list_pages", "{}");
            _ = try onPage(rig, "() => { console.log('ready'); console.log('go'); }");
            try expectEvent(try rig.textOf(waits), "events[1] (console) came after", "msgid=2 [log] go (1 args)");
        }
    }.scene);
}

test "a page tells it by itself, with no call in between" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            _ = try onPage(rig, "() => { setTimeout(() => console.log('late'), 300); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"console\",\"text\":\"late\"}]"), "events[0] (console)", "msgid=1 [log] late (1 args)");
        }
    }.scene);
}

test "a page that is closed ends the wait for it" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            _ = try rig.run("new_page", "{\"url\":\"about:blank\"}");
            const waits = try rig.begin("wait_for_event", "{\"pageId\":2,\"events\":[{\"type\":\"console\"}]}");
            try rig.begun(waits);
            _ = try rig.run("close_page", "{\"pageId\":2}");
            try testing.expectEqualStrings("Error: The page was closed before the tool was done.", try rig.textOf(waits));
        }
    }.scene);
}

test "a client that takes a wait back has no answer to it, and the wait is over" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            const waits = try rig.begin("wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"console\"}]}");
            try rig.begun(waits);
            try rig.notify("notifications/cancelled", try args(rig, "{{\"requestId\":{d},\"reason\":\"no more\"}}", .{waits.id}));
            // Over HTTP its response ends with nothing in it.
            if (rig.transport == .http) try testing.expectEqual(null, try rig.answer(waits));
            // One that was not taken back goes on, and this message ends it alone.
            const other = try rig.begin("wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"console\"}]}");
            try rig.begun(other);
            _ = try onPage(rig, "() => { console.log('for the other'); }");
            try expectEvent(try rig.textOf(other), "events[0] (console)", "msgid=1 [log] for the other (1 args)");
            if (rig.transport == .http) return;
            // Over stdio everything that is still to come has come when the server ends.
            rig.closeInput();
            try testing.expectEqual(null, try rig.answer(waits));
        }
    }.scene);
}

test "an HTTP client that is gone waits no more" {
    var rig: Rig = .{ .transport = .http };
    try rig.start();
    defer rig.stop();
    const waits = try rig.begin("wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"console\"}],\"timeout\":300000}");
    try rig.begun(waits);
    _ = std.c.close(waits.connection);
    // Its connection is given back. The server says a word every 15 seconds of its clock, and hears that nobody is there. The wait's own end,
    // after 300 seconds, does not come.
    const give: give_up.Deadline = .default();
    var seconds: u32 = 0;
    while (rig.http.?.connectionCount() != 0) {
        try give.check("the end of the wait of a client that is gone");
        if (seconds < 285) {
            rig.clock.advance(15_000);
            seconds += 15;
        }
        std.Io.sleep(testing.io, .fromMilliseconds(300), .awake) catch {};
    }
}

test "a request, a message of a WebSocket and of an event stream, a navigation, a dialog and a new page" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            const site = try Site.start(testing.allocator);
            defer site.stop();
            const root = try args(rig, "http://127.0.0.1:{d}", .{site.port()});
            _ = try rig.run("navigate_page", try args(rig, "{{\"pageId\":1,\"type\":\"url\",\"url\":\"{s}/\"}}", .{root}));

            _ = try onPage(rig, "() => { fetch('/data'); fetch('/gone').catch(() => {}); }");
            const data = try waitFor(rig, "[{\"type\":\"request\",\"url\":\"/data\"}]");
            try expectRequest(data, try args(rig, "GET {s}/data [200]", .{root}));
            _ = try onPage(rig, "() => { fetch('/gone').catch(() => {}); }");
            const gone = try waitFor(rig, "[{\"type\":\"request\",\"url\":\"/gone\"}]");
            try expectRequest(gone, try args(rig, "GET {s}/gone [net::ERR_EMPTY_RESPONSE]", .{root}));

            _ = try onPage(rig, "async () => { await socket(); s.send('one'); s.send('two'); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"eventsource\"},{\"type\":\"websocket\",\"text\":\"tw\"}]"), "events[1] (websocket)", try args(rig, "ws://127.0.0.1:{d}/socket: two", .{site.port()}));

            _ = try onPage(rig, "async () => { await stream(); fetch('/price'); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"eventsource\",\"url\":\"/stream\",\"text\":\"4\"}]"), "events[0] (eventsource)", try args(rig, "{s}/stream: price: 42", .{root}));

            _ = try onPage(rig, "() => { setTimeout(() => location.hash = 'there', 200); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"navigation\",\"url\":\"#there\"}]"), "events[0] (navigation)", try args(rig, "{s}/#there", .{root}));

            _ = try onPage(rig, "() => { setTimeout(() => window.open('/other'), 200); }");
            // With its address, and with its title if its document has come as far.
            const opened = try waitFor(rig, "[{\"type\":\"page\"}]");
            const titled = std.mem.indexOf(u8, opened, "2: other (") != null;
            try expectEvent(opened, "events[0] (page)", if (titled) try args(rig, "2: other ({s}/other)", .{root}) else try args(rig, "2: {s}/other", .{root}));
            _ = try onPage(rig, "() => { setTimeout(() => window.open(), 200); }");
            const blank = try waitFor(rig, "[{\"type\":\"page\"}]");
            if (std.mem.indexOf(u8, blank, "\n3: ") == null) return error.NoPage;

            // One that a tool has answered has been there all the same.
            _ = try onPage(rig, "() => { confirm('sure?'); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"dialog\"}]"), "events[0] (dialog) had already come", "confirm: sure? (accepted by the tool that was running)");
            _ = try onPage(rig, "() => { fetch('/held').then(() => confirm('really?')); }");
            site.release();
            const asked = try waitFor(rig, "[{\"type\":\"dialog\"}]");
            try expectEvent(asked, "events[0] (dialog)", "# Open dialog\nconfirm: really?.\nCall handle_dialog to handle it before continuing.");
            // It is open still, so another wait for one has it at once.
            try expectEvent(try waitFor(rig, "[{\"type\":\"dialog\"}]"), "events[0] (dialog) had already come", "# Open dialog\nconfirm: really?.\nCall handle_dialog to handle it before continuing.");
            _ = try rig.run("handle_dialog", "{\"pageId\":1,\"action\":\"accept\"}");
        }

        /// The request's own number is the page's business.
        fn expectRequest(said: []const u8, words: []const u8) !void {
            const at = std.mem.indexOf(u8, said, "\nreqid=") orelse {
                std.debug.print("no request: {s}\n", .{said});
                return error.NoEvent;
            };
            const rest = said[at + 1 ..];
            try testing.expect(std.mem.startsWith(u8, said, "events[0] (request)"));
            try testing.expectEqualStrings(words, rest[std.mem.indexOfScalar(u8, rest, ' ').? + 1 ..]);
        }
    }.scene);
}

test "a text and an element that come and go, in the page and in a frame of it" {
    try overBoth(struct {
        fn scene(rig: *Rig) !void {
            _ = try onPage(rig, "() => { document.body.innerHTML = '<p id=a>one</p><iframe srcdoc=\"<p id=b>two</p>\"></iframe>'; }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"console\"},{\"type\":\"text\",\"text\":\"one\"}]"), "events[1] (text) had already come", "one");
            try expectEvent(try waitFor(rig, "[{\"type\":\"element\",\"selector\":\"#nowhere\"},{\"type\":\"element\",\"selector\":\"p#b\"}]"), "events[1] (element)", "p#b");
            _ = try onPage(rig, "() => { setTimeout(() => { document.getElementById('a').firstChild.data = 'three'; }, 200); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"textGone\",\"text\":\"one\"}]"), "events[0] (textGone)", "one");
            _ = try onPage(rig, "() => { setTimeout(() => { document.body.append(document.createElement('hr')); }, 200); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"element\",\"selector\":\"hr\"}]"), "events[0] (element)", "hr");
            _ = try onPage(rig, "() => { setTimeout(() => { document.querySelector('hr').remove(); }, 200); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"elementGone\",\"selector\":\"hr\"}]"), "events[0] (elementGone)", "hr");
            // An attribute, in the frame.
            _ = try onPage(rig, "() => { setTimeout(() => { document.querySelector('iframe').contentDocument.getElementById('b').className = 'ready'; }, 200); }");
            try expectEvent(try waitFor(rig, "[{\"type\":\"element\",\"selector\":\".ready\"}]"), "events[0] (element)", ".ready");
        }
    }.scene);
}

test "what a page says while nobody asks does not pile up in the queue, and nobody reads the clock for it" {
    var clock: rig_mod.TestClock = .{};
    var h: @import("mcp1_harness.zig").Harness = .{};
    h.options.clock = clock.tickClock();
    try h.start();
    defer h.stop();
    // (A test sets its clock to go on after the next read, which is its own call's: the server's thread, which looks what there is to tell, has nobody to tell.)
    clock.jumpAfterNextRead(1000);
    const watcher = &h.mcp_server.watcher;
    const page = h.mcp_server.session.pages.items[0];
    {
        watcher.acquire();
        defer watcher.release();
        try h.mcp_server.session.client.post("Runtime.evaluate", "{\"expression\":\"for (let i = 0; i < 5000; i++) console.log(i)\"}", page.session_id);
    }
    // Nobody calls. What is recorded is recorded by the server itself, and what is left in the queue is no portion of it worth a look.
    const give: give_up.Deadline = .default();
    while (true) {
        watcher.acquire();
        const recorded = page.console.next_id - 1;
        const left = h.mcp_server.link.queued();
        watcher.release();
        if (recorded + left >= 5000 and left < 1000) break;
        try give.check("the page's messages to be taken out of the queue");
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    }
    try testing.expect(clock.jump_ns.load(.seq_cst) != 0);
}

test "the arguments are checked, and the answer says what is wrong with them" {
    var rig: Rig = .{ .transport = .stdio };
    try rig.start();
    defer rig.stop();
    try testing.expectEqualStrings("Input validation error: Invalid arguments for tool wait_for_event: events: Too small: expected array to have >=1 items", try waitFor(&rig, "[]"));
    try testing.expectEqualStrings("Error: events[1]: an event of the type element needs a selector.", try waitFor(&rig, "[{\"type\":\"console\"},{\"type\":\"element\"}]"));
    try testing.expectEqualStrings("Error: events[0]: p[ is not a valid CSS selector.", try waitFor(&rig, "[{\"type\":\"element\",\"selector\":\"p[\"}]"));
    try testing.expectEqualStrings("Error: events[0]: an event of the type text needs a text.", try waitFor(&rig, "[{\"type\":\"text\"}]"));
    try testing.expectEqualStrings("Error: events[0]: url says nothing about an event of the type console.", try waitFor(&rig, "[{\"type\":\"console\",\"url\":\"/\"}]"));
}
