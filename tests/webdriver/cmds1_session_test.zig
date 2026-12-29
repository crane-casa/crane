//! A WebDriver session over its HTTP commands (src/webdriver/session.zig): its windows, its navigations and its prompts, which the session
//! asks and hears of over the DevTools protocol (GitHub #691).

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;
const give_up = @import("give_up");

const pages = [_]Page{
    .{ "/one", "<!doctype html><title>one</title><h1>one</h1><script>onpageshow = e => window.shown = e.persisted</script><a id=blank target=_blank href=/two>two</a>", "" },
    .{ "/two", "<!doctype html><title>two</title><h1>two</h1><iframe src=/inner></iframe>", "" },
    .{ "/inner", "<!doctype html><title>inner</title><b id=b>inner</b>", "" },
    .{ "/on", "<!doctype html><title>on</title><script>location.replace('/two')</script>", "" },
    .{ "/nothing", "", "HTTP/1.1 204 No Content\r\n" },
    .{ "/file", "a file", "Content-Disposition: attachment\r\n" },
    .{ "/alerts", "<!doctype html><title>alerts</title><script>answer = confirm('is it you?')</script>", "" },
    .{ "/cookies", "<!doctype html><title>cookies</title><script>document.cookie = 'seen=by all'</script>", "Set-Cookie: hidden=from script; HttpOnly; Path=/cookies\r\n" },
    .{ "/closes", "<!doctype html><title>closes</title><a id=a href='javascript:window.close()'>close</a>", "" },
    .{ "/asks", "<!doctype html><title>asks</title><script>onbeforeunload = e => e.preventDefault()</script><button id=b>b</button>", "" },
};

test "a session goes to pages, back and forward, and each command answers once the page has loaded" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        const here = try client.format("http://127.0.0.1:{d}", .{client.site.listener.port()});
        try client.go("/one");
        try client.expect("\"one\"", .GET, "/title", "");
        try client.expect(try client.format("\"{s}/one\"", .{here}), .GET, "/url", "");
        try client.go("/two");
        try client.expectRun("[\"two\",\"complete\",\"inner\"]", "return [document.title, document.readyState, frames[0].document.title]");
        // Back is the page as it was left, or another one of the same address.
        try client.expect("null", .POST, "/back", "");
        try client.expectRun("[\"/one\",\"complete\",1]", "return [location.pathname, document.readyState, history.length - 1 && 1]");
        try client.expect("null", .POST, "/forward", "");
        try client.expect("\"two\"", .GET, "/title", "");
        // There is nothing ahead.
        try client.expect("null", .POST, "/forward", "");
        try client.expect("\"two\"", .GET, "/title", "");
        _ = try client.run("window.mine = 1");
        try client.expect("null", .POST, "/refresh", "");
        try client.expectRun("[\"two\",\"complete\",\"undefined\"]", "return [document.title, document.readyState, typeof window.mine]");
        // A page that goes on elsewhere as it loads.
        try client.go("/on");
        try client.expectRun("[\"/two\",\"complete\"]", "return [location.pathname, document.readyState]");
        // A place in the page, by an address and by its script.
        _ = try client.run("window.mine = 1");
        try client.go("/two#there");
        try client.expectRun("[\"#there\",1]", "return [location.hash, window.mine]");
        try client.expect("null", .POST, "/back", "");
        try client.expectRun("[\"\",1]", "return [location.hash, window.mine]");
        // Where no page comes, the one that is there stays.
        for ([_][]const u8{ "/nothing", "/file" }) |path| {
            try client.go(path);
            try client.expectRun("[\"/two\",1]", "return [location.pathname, window.mine]");
        }
        try client.expect("null", .POST, "/url", "{\"url\":\"javascript:void(window.mine = 2)\"}");
        try client.expect("invalid argument", .POST, "/url", "{\"url\":\"no address\"}");
        try client.expect("\"two\"", .GET, "/title", "");
    }
}

test "the windows of a session: those that it opens and those that its pages do" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const first = (try client.handles())[0];
        try client.expect(try client.format("\"{s}\"", .{first}), .GET, "/window", "");
        // One of the client's, which does not become the current one.
        const made = try client.say(.POST, "/window/new", "{\"type\":\"tab\"}");
        const second = (try client.handles())[1];
        try testing.expectEqualStrings(try client.format("{{\"handle\":\"{s}\",\"type\":\"tab\"}}", .{second}), made);
        try client.expect("\"one\"", .GET, "/title", "");
        try client.switchTo(second);
        try client.go("/two");
        try client.expect("\"two\"", .GET, "/title", "");
        // Two of a page's: open() has a page at once, and a link's comes.
        try client.switchTo(first);
        try client.expectRun("\"about:blank\"", "opened = open('', '_blank'); return opened.location.href");
        try client.expectRun("null", "blank.click()");
        const all = try client.handles();
        try testing.expectEqual(4, all.len);
        try client.switchTo(all[2]);
        try client.expectRun("true", "return opener.opened === window");
        try client.go("/two");
        // The current frame is each window's own: the top one after each switch.
        try client.expect("null", .POST, "/frame", "{\"id\":0}");
        try client.expectRun("\"inner\"", "return document.title");
        try client.switchTo(second);
        try client.switchTo(all[2]);
        try client.expectRun("\"two\"", "return document.title");
        // One goes, and the others stay.
        const left = try client.say(.DELETE, "/window", "");
        try testing.expectEqualStrings(try client.format("[\"{s}\",\"{s}\",\"{s}\"]", .{ first, second, all[3] }), left);
        try client.expect("no such window", .GET, "/title", "");
        try client.expect("no such window", .POST, "/window", try client.format("{{\"handle\":\"{s}\"}}", .{all[2]}));
        try client.switchTo(first);
        try client.expectRun("true", "return opened.closed");
        // A page closes its own.
        _ = try client.run("open('/two', 'mine')");
        try testing.expectEqual(4, (try client.handles()).len);
        try client.switchTo((try client.handles())[3]);
        try client.expectRun("null", "window.close()");
        // (HTML closes it in a task of its own.)
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the window to close")) if ((try client.handles()).len == 3) break;
        try testing.expectEqual(3, (try client.handles()).len);
    }
}

test "a new window is as large as the current one" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const first = (try client.handles())[0];
        const size = "return [innerWidth, innerHeight, outerWidth, outerHeight].join()";
        _ = try client.say(.POST, "/window/rect", "{\"width\":1280,\"height\":800}");
        for ([_][]const u8{ "tab", "window" }) |kind| {
            _ = try client.say(.POST, "/window/new", try client.format("{{\"type\":\"{s}\"}}", .{kind}));
            const all = try client.handles();
            try client.switchTo(all[all.len - 1]);
            try client.expectRun("\"1280,800,1280,800\"", size);
        }
        // (The first one has its own still.)
        _ = try client.say(.POST, "/window/rect", "{\"width\":600}");
        try client.switchTo(first);
        try client.expectRun("\"1280,800,1280,800\"", size);
    }
}

fn untilPrompted(client: *Client) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a prompt")) if (!std.mem.eql(u8, "no such alert", try client.say(.GET, "/alert/text", ""))) return;
    return error.NotPrompted;
}

test "a prompt that a script opens waits for the client, and one that nobody handles is dismissed" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        try client.expect("no such alert", .GET, "/alert/text", "");
        // The script stands in it, and the command is done (13.2).
        try client.expectRun("null", "window.name = String(prompt('your name?', 'none')); return 1");
        try client.expect("\"your name?\"", .GET, "/alert/text", "");
        try client.expect("null", .POST, "/alert/text", "{\"text\":\"cmds1\"}");
        try client.expect("null", .POST, "/alert/accept", "");
        try client.expectRun("\"cmds1\"", "return window.name");
        try client.expectRun("null", "window.name = String(prompt('your name?', 'none'))");
        try client.expect("null", .POST, "/alert/accept", "");
        try client.expectRun("\"none\"", "return window.name");
        try client.expectRun("null", "window.name = String(confirm('sure?'))");
        try client.expect("element not interactable", .POST, "/alert/text", "{\"text\":\"x\"}");
        try client.expect("null", .POST, "/alert/dismiss", "");
        try client.expectRun("\"false\"", "return window.name");
        // Any other command finds it, dismisses it and fails (16.2).
        try client.expectRun("null", "window.name = String(prompt('again?'))");
        try client.expect("unexpected alert open", .GET, "/title", "");
        try client.expectRun("\"null\"", "return window.name");
        // One that comes between two commands.
        try client.expectRun("null", "setTimeout(() => window.name = String(confirm('later')))");
        try untilPrompted(&client);
        try client.expect("\"later\"", .GET, "/alert/text", "");
        try client.expect("null", .POST, "/alert/accept", "");
        try client.expectRun("\"true\"", "return window.name");
        // One that a click opens, or a key, or an action (GitHub #1855): what the client waits for is
        // done, and the prompt is there for its next command.
        _ = try client.run("document.body.innerHTML = '<button id=b onclick=\"window.name = String(confirm(1))\">b</button><input id=i onkeydown=\"alert(2)\">'");
        const button = try client.find("#b");
        for ([_][3][]const u8{
            .{ try client.format("/element/{s}/click", .{button}), "", "\"1\"" },
            .{ try client.format("/element/{s}/value", .{try client.find("#i")}), "{\"text\":\"k\"}", "\"2\"" },
            .{ "/actions", try client.format("{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"mouse\",\"actions\":[{{\"type\":\"pointerMove\",\"x\":0,\"y\":0,\"origin\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}},{{\"type\":\"pointerDown\",\"button\":0}},{{\"type\":\"pointerUp\",\"button\":0}}]}}]}}", .{button}), "\"1\"" },
        }) |its| {
            try client.expect("null", .POST, its[0], its[1]);
            try client.expect(its[2], .GET, "/alert/text", "");
            try client.expect("null", .POST, "/alert/accept", "");
        }
        // (The key goes on to what it types once its handler does.)
        try client.expectRun("[\"true\",\"k\"]", "return [window.name, document.querySelector('#i').value]");
        // One of a page that loads: the navigation is done.
        try client.go("/alerts");
        try client.expect("\"is it you?\"", .GET, "/alert/text", "");
        try client.expect("null", .POST, "/alert/accept", "");
        try client.expectRun("true", "return answer");
        // A popup's own first one is that window's.
        const opener = (try client.handles())[0];
        try client.expectRun("null", "window.popup = open('/alerts', 'asks')");
        try client.switchTo((try client.handles())[1]);
        try untilPrompted(&client);
        try client.expect("null", .POST, "/alert/accept", "");
        try client.switchTo(opener);
        try client.expectRun("true", "return new Promise(there => { const look = () => 'answer' in popup ? there(popup.answer) : setTimeout(look, 1); look() })");
    }
}

test "a page that asks whether it may go is left, and closed" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        const first = (try client.handles())[0];
        _ = try client.say(.POST, "/window/new", "{}");
        for ([_]enum { goes, closes }{ .goes, .closes }) |how| {
            try client.go("/asks");
            // (It is asked once the page has been used.)
            const button = try std.json.parseFromSliceLeaky(struct { @"element-6066-11e4-a52e-4f735466cecf": []const u8 }, client.arena.allocator(), try client.say(.POST, "/element", "{\"using\":\"css selector\",\"value\":\"#b\"}"), .{});
            try client.expect("null", .POST, try client.format("/element/{s}/click", .{button.@"element-6066-11e4-a52e-4f735466cecf"}), "{}");
            switch (how) {
                .goes => {
                    try client.go("/one");
                    try client.expect("\"one\"", .GET, "/title", "");
                },
                .closes => try testing.expect(std.mem.indexOf(u8, try client.say(.DELETE, "/window", ""), first) == null),
            }
        }
        // The session ends with its last window (11.2).
        try client.switchTo((try client.handles())[0]);
        try client.expect("[]", .DELETE, "/window", "");
        try client.expect("invalid session id", .GET, "/title", "");
    }
}

test "the cookies of a page, those among them that no script sees, and its permissions" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/cookies");
        try client.expectRun("\"seen=by all\"", "return document.cookie");
        const cookies = try std.json.parseFromSliceLeaky([]const struct { name: []const u8, value: []const u8, httpOnly: bool }, client.arena.allocator(), try client.say(.GET, "/cookie", ""), .{ .ignore_unknown_fields = true });
        try testing.expectEqual(2, cookies.len);
        for (cookies) |cookie| try testing.expectEqualStrings(if (cookie.httpOnly) "hidden" else "seen", cookie.name);
        try client.expect("{\"name\":\"hidden\",\"value\":\"from script\",\"path\":\"/cookies\",\"domain\":\"127.0.0.1\",\"secure\":false,\"httpOnly\":true,\"sameSite\":\"Lax\"}", .GET, "/cookie/hidden", "");
        try client.expect("no such cookie", .GET, "/cookie/none", "");
        try client.expect("null", .DELETE, "/cookie", "");
        try client.expect("[]", .GET, "/cookie", "");
        try client.expectRun("\"\"", "return document.cookie");
        // The page has heard of a permission's change when the command is done.
        try client.expectRun("null", "window.heard = []; return navigator.permissions.query({ name: 'geolocation' }).then(status => { window.status_ = status; status.onchange = () => heard.push(status.state) }).then(() => null)");
        for ([_][]const u8{ "granted", "denied" }) |state| try client.expect("null", .POST, "/permissions", try client.format("{{\"descriptor\":{{\"name\":\"geolocation\"}},\"state\":\"{s}\"}}", .{state}));
        try client.expectRun("[\"granted\",\"denied\"]", "return heard");
        try client.expect("invalid argument", .POST, "/permissions", "{\"descriptor\":{\"name\":\"geolocation\"},\"state\":\"perhaps\"}");
    }
}

test "a window whose page ends says so, comes back with Navigate To, and is alone in it" {
    // (Where the pages are threads of this process, such an end ends this process.)
    for (Client.forms) |form| if (form == .processes) {
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        const other = try client.sessions.createSession();
        const others = try client.arena.allocator().dupe(u8, other.id);
        const first = (try client.handles())[0];
        try client.go("/one");
        _ = try client.say(.POST, "/window/new", "{}");
        const second = (try client.handles())[1];
        try client.switchTo(second);
        try client.go("/two");
        // An engine that has no memory left ends the process; here a client of `se:cdp` does it.
        try client.crashCurrent();
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the crash to be told")) if (std.mem.eql(u8, "unknown error", try client.say(.GET, "/title", ""))) break;
        try client.expect("unknown error", .POST, "/element", "{\"using\":\"css selector\",\"value\":\"h1\"}");
        try client.expect("unknown error", .POST, "/execute/sync", "{\"script\":\"return 1\",\"args\":[]}");
        // Its handle is there, and the other window goes on; so does another session.
        try testing.expectEqual(2, (try client.handles()).len);
        try client.switchTo(first);
        try client.expect("\"one\"", .GET, "/title", "");
        const own = client.id;
        client.id = others;
        try client.expectRun("2", "return 1 + 1");
        client.id = own;
        try client.switchTo(second);
        try client.go("/one");
        try client.expectRun("\"one\"", "return document.title");
        try client.expect("null", .POST, "/back", "");
        try client.expect("\"two\"", .GET, "/title", "");
        // One that has crashed closes.
        try client.crashCurrent();
        const left = try client.say(.DELETE, "/window", "");
        try testing.expectEqualStrings(try client.format("[\"{s}\"]", .{first}), left);
    };
}

/// The addresses that make a page crash, as Chrome has them, in two spellings each.
const crash_addresses = [_][]const u8{ "chrome://crash", "CHROME://Crash/?now#here", "chrome://kill", "chrome://kill/" };

test "Navigate To an address that makes the page crash says that it has, and the window comes back with the next one" {
    for (Client.forms) |form| for (crash_addresses) |address| {
        errdefer std.debug.print("{t} {s}\n", .{ form, address });
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        // Another session has a browser of its own, wherever its pages are.
        const other = try client.sessions.createSession();
        const others = try client.arena.allocator().dupe(u8, other.id);
        const first = (try client.handles())[0];
        try client.go("/one");
        _ = try client.say(.POST, "/window/new", "{}");
        const second = (try client.handles())[1];
        try client.switchTo(second);
        try client.go("/two");
        const crash = try client.format("{{\"url\":\"{s}\"}}", .{address});
        try client.expect("unknown error", .POST, "/url", crash);
        try client.expect("unknown error", .GET, "/title", "");
        try client.expect("unknown error", .POST, "/execute/sync", "{\"script\":\"return 1\",\"args\":[]}");
        // Both windows are there, and may be switched to.
        try testing.expectEqual(2, (try client.handles()).len);
        try client.switchTo(first);
        // (As threads of one process the two may share one, and go together.)
        if (form == .processes) try client.expect("\"one\"", .GET, "/title", "");
        const own = client.id;
        client.id = others;
        try client.expectRun("2", "return 1 + 1");
        client.id = own;
        try client.switchTo(second);
        try client.go("/one");
        try client.expect("\"one\"", .GET, "/title", "");
        // One that has crashed closes.
        try client.expect("unknown error", .POST, "/url", crash);
        const left = try client.say(.DELETE, "/window", "");
        try testing.expectEqualStrings(try client.format("[\"{s}\"]", .{first}), left);
    };
}

test "a page that never answers is left by Navigate To, and the commands about windows ask it once" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const first = (try client.handles())[0];
        _ = try client.say(.POST, "/window/new", "{}");
        const second = (try client.handles())[1];
        try client.expectRun("null", "setTimeout(() => { for (;;); })");
        // (The threads of one process have one agent between them.)
        if (form == .processes) {
            const session = client.sessions.getSession(client.id).?;
            try client.switchTo(second);
            try client.switchTo(first);
            const before = session.client.next_id;
            try client.switchTo(second);
            try testing.expectEqual(before + 2, session.client.next_id);
            try testing.expectEqual(2, (try client.handles()).len);
            try client.switchTo(first);
        }
        try client.go("/two");
        try client.expect("\"two\"", .GET, "/title", "");
        // It answers again, and is asked again: what a script has it do is done for the command behind that.
        try client.go("/one");
        try client.expectRun("null", "blank.click()");
        try testing.expectEqual(3, (try client.handles()).len);
    }
}

test "a command asks one thing of the page's browser" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const session = client.sessions.getSession(client.id).?;
        const before = session.client.next_id;
        try client.expect("\"one\"", .GET, "/title", "");
        _ = try client.say(.POST, "/element", "{\"using\":\"css selector\",\"value\":\"h1\"}");
        try testing.expectEqual(before + 2, session.client.next_id);
    }
}

test "a window that a click closes is gone for the command behind the click" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const first = (try client.handles())[0];
        for (0..3) |_| {
            _ = try client.say(.POST, "/window/new", "{\"type\":\"tab\"}");
            try client.switchTo((try client.handles())[1]);
            try client.go("/closes");
            const link = try client.find("#a");
            try client.expect("null", .POST, try client.format("/element/{s}/click", .{link}), "{}");
            const left = try client.handles();
            try testing.expectEqual(1, left.len);
            try testing.expectEqualStrings(first, left[0]);
            try client.expect("no such window", .GET, "/title", "");
            try client.switchTo(first);
        }
    }
}

test "an element that is waited for is found in the page that comes meanwhile, in the window and in a frame" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.expect("null", .POST, "/timeouts", std.fmt.comptimePrint("{{\"implicit\":{d}}}", .{give_up.floor_ms}));
        try client.go("/one");
        // (The answer comes before the page goes: the next command starts in this one.)
        _ = try client.run("setTimeout(() => location.href = '/two', 200)");
        _ = try client.find("iframe");
        try client.expect("null", .POST, "/frame", "{\"id\":0}");
        // (The frame's own page: a timer of the empty one before it goes with that.)
        _ = try client.find("#b");
        _ = try client.run("setTimeout(() => location.href = '/closes', 200)");
        _ = try client.find("#a");
    }
}

test "a prompt that opens as soon as the last one is answered is there for the next command" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        // (The page and the answer's way to the client are two threads: which is quicker is chance, each time.)
        try client.expectRun("null", "for (let i = 0; i < 200; i++) alert(i)");
        for (0..200) |i| {
            errdefer std.debug.print("the prompt {d}\n", .{i});
            try client.expect(try client.format("\"{d}\"", .{i}), .GET, "/alert/text", "");
            try client.expect("null", .POST, if (i % 2 == 0) "/alert/accept" else "/alert/dismiss", "{}");
        }
        try client.expect("no such alert", .GET, "/alert/text", "");
        try client.expect("\"one\"", .GET, "/title", "");
    }
}

test "a prompt is its window's: what asks no page goes on beside it, and so does another window that has a process" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        const first = (try client.handles())[0];
        _ = try client.say(.POST, "/window/new", "{}");
        const other = (try client.handles())[1];
        try client.expectRun("null", "alert('of the first')");
        try client.expect(try client.format("\"{s}\"", .{first}), .GET, "/window", "");
        try testing.expectEqual(2, (try client.handles()).len);
        try client.switchTo(other);
        try client.expect("no such alert", .GET, "/alert/text", "");
        // (Windows that share a thread stand in one's prompt together.)
        if (form == .processes) try client.expect("\"\"", .GET, "/title", "");
        try client.switchTo(first);
        try client.expect("\"of the first\"", .GET, "/alert/text", "");
        try client.expect("unexpected alert open", .POST, "/window/new", "{}");
        try client.expect("no such alert", .GET, "/alert/text", "");
        try client.expect("\"one\"", .GET, "/title", "");
        // A page and the one that it has opened share a thread in any case. The client hears why the page does not answer, and the
        // prompt is there for it in its window.
        try client.expectRun("null", "window.popup = open('about:blank'); popup.setTimeout(\"alert('of the popup')\", 0)");
        const popup = (try client.handles())[2];
        try client.switchTo(popup);
        try untilPrompted(&client);
        try client.switchTo(first);
        try client.expect("no such alert", .GET, "/alert/text", "");
        for (0..2) |_| try client.expect("unexpected alert open", .GET, "/title", "");
        try client.switchTo(popup);
        try client.expect("\"of the popup\"", .GET, "/alert/text", "");
        try client.expect("null", .POST, "/alert/accept", "");
        try client.switchTo(first);
        try client.expect("\"one\"", .GET, "/title", "");
    }
}
