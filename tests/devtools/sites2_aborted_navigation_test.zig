//! A client that holds a page's requests and fails a navigation with the reason `Aborted` says "do not go there" (GitHub #1385): the page,
//! or the frame, stays as it is, as after an answer that makes no document (204). With any other reason there is a document for the
//! error. Chrome 160 does the same: its NavigationRequest shows no error page for a request that was called off.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// Each address has a page of its own, whose title is the address.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,

    const page = "<a id=link href=/gone>x</a><form id=form action=/gone><input id=field name=q></form>";
    const frames = "<script>heard = []; onload = () => heard.push('page')</script>" ++
        "<iframe id=first src=/gone onload=\"heard.push('first')\"></iframe><iframe id=other src=/c onload=\"heard.push('other')\"></iframe>";

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            answer(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn answer(stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        var body: [1024]u8 = undefined;
        const text = try std.fmt.bufPrint(&body, "<!doctype html><title>{s}</title><link rel=icon href='data:,'>{s}", .{ path, if (std.mem.eql(u8, path, "/a")) page else if (std.mem.eql(u8, path, "/frames")) frames else "" });
        var output: [2048]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ text.len, text });
        try out.flush();
    }
};

/// A client of a page, which holds each request for `/gone`.
const Client = struct {
    site: Site,
    h: Harness,

    fn begin(self: *Client) !void {
        try self.site.start();
        errdefer self.site.stop();
        try self.h.init(testing.allocator);
        errdefer self.h.deinit();
        for ([_][]const u8{ "Page.enable", "Network.enable" }) |method| _ = try self.h.call(method, "{}");
        _ = try self.h.call("Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/gone*\"}]}");
    }

    fn end(self: *Client) void {
        self.h.deinit();
        self.site.stop();
    }

    fn address(self: *Client, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.h.arena(), "http://127.0.0.1:{d}{s}", .{ self.site.listener.port(), path });
    }

    /// Send the page to `path`: the id of the command.
    fn navigate(self: *Client, path: []const u8) !i64 {
        return self.h.sendOn(0, "Page.navigate", try std.fmt.allocPrint(self.h.arena(), "{{\"url\":\"{s}\"}}", .{try self.address(path)}));
    }

    /// The string that `expression` is in the page.
    fn say(self: *Client, expression: []const u8) ![]const u8 {
        const answer = try self.h.call("Runtime.evaluate", try std.fmt.allocPrint(self.h.arena(), "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})}));
        return (answer.object.get("result").?.object.get("value") orelse return error.Threw).string;
    }

    /// The request for `/gone` that comes after message `from` fails for `reason`.
    fn fail(self: *Client, from: usize, reason: []const u8) !void {
        const paused = self.h.seen.items[try self.h.waitEvent("Fetch.requestPaused", from)].value.object.get("params").?.object.get("requestId").?.string;
        _ = try self.h.call("Fetch.failRequest", try std.fmt.allocPrint(self.h.arena(), "{{\"requestId\":\"{s}\",\"errorReason\":\"{s}\"}}", .{ paused, reason }));
    }

    /// What the client is told of the navigation, since message `from`.
    fn told(self: *Client, from: usize) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (self.h.seen.items[from..]) |parsed| {
            const method = (parsed.value.object.get("method") orelse continue).string;
            const params = (parsed.value.object.get("params") orelse continue).object;
            if (std.mem.eql(u8, method, "Page.frameStartedLoading")) try out.appendSlice(self.h.arena(), " started");
            if (std.mem.eql(u8, method, "Page.frameStoppedLoading")) try out.appendSlice(self.h.arena(), " stopped");
            if (std.mem.eql(u8, method, "Page.frameNavigated")) try out.appendSlice(self.h.arena(), " navigated");
            if (std.mem.eql(u8, method, "Network.loadingFailed")) try out.print(self.h.arena(), " {s}", .{params.get("errorText").?.string});
        }
        return std.mem.trim(u8, out.items, " ");
    }
};

const where = "[location.pathname + location.hash, document.title, document.getElementById('field') ? field.value : 'gone'].join(' ')";

test "a page stays where it is when its client calls the navigation off, whoever began it" {
    var c: Client = undefined;
    try c.begin();
    defer c.end();
    for ([_][]const u8{ "link.click()", "form.submit()", "location.href = '/gone'" }) |act| {
        try c.h.load(try c.address("/a"));
        _ = try c.say("(field.value = 'typed', history.pushState(1, '', '#x'), 'ok')");
        const from = c.h.seen.items.len;
        _ = try c.say(try std.fmt.allocPrint(c.h.arena(), "({s}, 'ok')", .{act}));
        try c.fail(from, "Aborted");
        _ = try c.h.waitEvent("Page.frameStoppedLoading", from);
        try testing.expectEqualStrings("/a#x /a typed", try c.say(where));
        try testing.expectEqualStrings("started net::ERR_ABORTED stopped", try c.told(from));
    }
    // The client's own: its command is told so.
    const from = c.h.seen.items.len;
    const id = try c.navigate("/gone");
    try c.fail(from, "Aborted");
    try testing.expectEqualStrings("net::ERR_ABORTED", (try c.h.result(id)).object.get("errorText").?.string);
    try testing.expectEqualStrings("/a#x /a typed", try c.say(where));
}

test "a navigation that fails for another reason has a document for the error" {
    var c: Client = undefined;
    try c.begin();
    defer c.end();
    for ([_][]const u8{ "Failed", "ConnectionRefused", "NameNotResolved" }) |reason| {
        try c.h.load(try c.address("/a"));
        const from = c.h.seen.items.len;
        _ = try c.say("(link.click(), 'ok')");
        try c.fail(from, reason);
        _ = try c.h.waitEvent("Page.frameNavigated", from);
        try testing.expectEqualStrings("gone", try c.say("document.getElementById('field') ? 'there' : 'gone'"));
    }
}

test "a frame stays where it is when a client calls its navigation off, and nobody hears it load" {
    var c: Client = undefined;
    try c.begin();
    defer c.end();
    var from = c.h.seen.items.len;
    _ = try c.navigate("/frames");
    try c.fail(from, "Aborted");
    _ = try c.h.waitEvent("Page.loadEventFired", from);
    // (Its first document, which the page may touch.)
    const frames = "[heard.join(), first.contentDocument.URL, other.contentDocument.title].join(' ')";
    try testing.expectEqualStrings("other,page about:blank /c", try c.say(frames));
    for ([_][]const u8{ "other.src = '/gone'", "other.contentWindow.location.href = '/gone'" }) |act| {
        from = c.h.seen.items.len;
        _ = try c.say(try std.fmt.allocPrint(c.h.arena(), "({s}, 'ok')", .{act}));
        try c.fail(from, "Aborted");
        _ = try c.h.waitEvent("Page.frameStoppedLoading", from);
        try testing.expectEqualStrings("other,page about:blank /c", try c.say(frames));
        try testing.expectEqualStrings("started net::ERR_ABORTED stopped", try c.told(from));
    }
}
