//! HTML 13.2.3.2 step 8 in a whole Browser, with a server that says nothing of a page's encoding (GitHub #2355): a page that trickles in is shown as it comes and
//! asked for once, its scripts see what it is decoded with, a script without a charset is read in the page's encoding, and a page of plain text is guessed too.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// "Все люди рождаются свободными" in windows-1251.
const russian = "\xC2\xF1\xE5 \xEB\xFE\xE4\xE8 \xF0\xEE\xE6\xE4\xE0\xFE\xF2\xF1\xFF \xF1\xE2\xEE\xE1\xEE\xE4\xED\xFB\xEC\xE8";
const log = "<script>(window.seen ??= []).push(document.characterSet)</script>";
/// Behind it the parser's scan for a `<meta>` is over.
const past_the_scan = "<!doctype html>" ++ log ++ "<!--" ++ @as([1200]u8, @splat('a')) ++ "-->";

const Page = struct { path: []const u8, type: []const u8 = "text/html", first: []const u8, rest: []const u8 = "" };
const pages = [_]Page{
    .{ .path = "/start", .type = "text/html; charset=utf-8", .first = "<title>start</title>" },
    // Ten letters of Russian, a wait, and the rest.
    .{ .path = "/ten", .first = past_the_scan ++ "<p id=p>" ++ russian[0..12] ++ "</p>" ++ log, .rest = "<p id=q>" ++ russian ++ "</p>" ++ log },
    // ASCII and a sign, a wait, and the text.
    .{ .path = "/sign", .first = past_the_scan ++ "<p id=p>\xA9 2003</p>" ++ log, .rest = "<p id=q>" ++ russian ++ "</p>" ++ log },
    .{ .path = "/script", .first = "<!doctype html><script src=/words.js></script><p id=p>" ++ russian ++ "</p>" },
    .{ .path = "/words.js", .type = "text/javascript", .first = "window.words = '" ++ russian[0..3] ++ "';" },
    .{ .path = "/plain", .type = "text/plain", .first = russian },
};

const Server = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    released: std.atomic.Value(bool) = .init(false),
    asked: [pages.len]std.atomic.Value(u32) = @splat(.init(0)),

    fn start(self: *Server) !void {
        self.* = .{ .listener = try .open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, loop, .{self});
    }

    fn stop(self: *Server) void {
        self.released.store(true, .release);
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn loop(self: *Server) void {
        while (self.listener.accept()) |stream| {
            self.serve(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn serve(self: *Server, stream: std.Io.net.Stream) !void {
        var room: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &room);
        try reader.interface.fillMore();
        var words = std.mem.splitScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        var writer = stream.writer(testing.io, &.{});
        const out = &writer.interface;
        for (&pages, &self.asked) |*page, *asked| {
            if (!std.mem.eql(u8, page.path, path)) continue;
            _ = asked.fetchAdd(1, .acq_rel);
            try out.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{s}", .{ page.type, page.first });
            try out.flush();
            if (page.rest.len == 0) return;
            const waiting: give_up.Deadline = .default();
            while (!self.released.load(.acquire) and waiting.on("the test to let the rest go")) testing.io.sleep(.fromMilliseconds(5), .awake) catch {};
            try out.writeAll(page.rest);
            return out.flush();
        }
        try out.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        try out.flush();
    }

    fn timesAsked(self: *Server, path: []const u8) u32 {
        for (&pages, &self.asked) |*page, *asked| if (std.mem.eql(u8, page.path, path)) return asked.load(.acquire);
        unreachable;
    }
};

/// Turn the Browser's loop until `script` says `want`.
fn until(browser: *Browser, script: []const u8, want: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    var last: [256]u8 = undefined;
    var said: []const u8 = "";
    while (waiting.on(script)) {
        if (browser.current_context.?.evaluateScriptToString(script, testing.allocator)) |got| {
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, want)) return;
            said = last[0..@min(got.len, last.len)];
            @memcpy(@constCast(said), got[0..said.len]);
        } else |_| {}
        _ = try browser.runEventLoopBlocking(5);
    }
    return testing.expectEqualStrings(want, said);
}

const Visit = struct {
    server: Server,
    browser: *Browser,

    fn open(self: *Visit, path: []const u8) !void {
        try self.server.start();
        errdefer self.server.stop();
        self.browser = try .init(testing.allocator, .{ .snapshot_path = "" });
        errdefer self.browser.deinit();
        var room: [64]u8 = undefined;
        try self.browser.navigate(try std.fmt.bufPrint(&room, "http://127.0.0.1:{d}/start", .{self.server.listener.port()}), .window);
        try until(self.browser, "document.title", "start");
        // (By the page: a navigation of the host waits for the whole of it.)
        const go = try std.fmt.bufPrint(&room, "location.href = '{s}'; ''", .{path});
        testing.allocator.free(try self.browser.current_context.?.evaluateScriptToString(go, testing.allocator));
    }

    fn close(self: *Visit) void {
        // (First, so that the server's thread is not in a page that waits.)
        self.server.released.store(true, .release);
        self.browser.deinit();
        self.server.stop();
    }
};

const p = "document.querySelector('#p')?.textContent ?? ''";
const q = "document.querySelector('#q')?.textContent ?? ''";
const seen = "document.characterSet + ': ' + window.seen";

test "ten letters, a wait and the rest: shown at once, right to the end, asked for once" {
    var visit: Visit = undefined;
    try visit.open("/ten");
    defer visit.close();
    try until(visit.browser, p, "Все люди рож");
    // The scripts of the first piece, the one in front of the text too, know the encoding.
    try until(visit.browser, seen, "windows-1251: windows-1251,windows-1251");
    visit.server.released.store(true, .release);
    try until(visit.browser, q, "Все люди рождаются свободными");
    try until(visit.browser, p, "Все люди рож");
    try until(visit.browser, seen, "windows-1251: windows-1251,windows-1251,windows-1251");
    try testing.expectEqual(1, visit.server.timesAsked("/ten"));
}

test "a sign, a wait and the text: the sign stays, the text is right, and a script in between saw the first encoding" {
    var visit: Visit = undefined;
    try visit.open("/sign");
    defer visit.close();
    try until(visit.browser, p, "© 2003");
    try until(visit.browser, seen, "windows-1252: windows-1252,windows-1252");
    visit.server.released.store(true, .release);
    try until(visit.browser, q, "Все люди рождаются свободными");
    try until(visit.browser, p, "© 2003");
    try until(visit.browser, seen, "windows-1251: windows-1252,windows-1252,windows-1251");
    try testing.expectEqual(1, visit.server.timesAsked("/sign"));
}

test "a script without a charset is read in the encoding that is guessed for its page" {
    var visit: Visit = undefined;
    try visit.open("/script");
    defer visit.close();
    try until(visit.browser, p, "Все люди рождаются свободными");
    try until(visit.browser, "window.words ?? ''", "Все");
}

test "a page of plain text is guessed too" {
    var visit: Visit = undefined;
    try visit.open("/plain");
    defer visit.close();
    try until(visit.browser, "document.contentType + ' ' + document.characterSet + ' ' + document.body?.textContent", "text/plain windows-1251 Все люди рождаются свободными");
}
