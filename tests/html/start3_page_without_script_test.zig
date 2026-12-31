//! A page without a script has no context of the engine's (GitHub #1981).
//!
//! - Guarded: a page with style sheets, pictures, a form, details, a dialog, a table and headings, and no script, is loaded, dumped and left without one.
//! - Guarded: a page has one from its first script on, whatever came before it, and finds everything of the page.
//! - Guarded: the fonts of its style sheets, read before there is one, are its fonts after it, through collections.
//! - Guarded: so are the files that its user chose in it before.
//! - Guarded: a frame without a script has none, in a page that has.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const dom = @import("dom");
const html_steps = @import("html");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

fn contexts() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "window_contexts_made")) return c.value;
    return error.CounterMissing;
}

/// What nothing keeps goes, and the engine has said so.
fn collect(browser: *Browser) !void {
    const Collect = struct {
        fn steps(data: ?*anyopaque) void {
            for (0..2) |_| engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
        }
    };
    const realm = browser.current_context.?.document_instance.?.ctx;
    try engine.performMicrotaskCheckpoint(realm.agent.?);
    try engine.runInRealm(realm, Collect.steps, realm.agent.?);
    _ = try browser.runEventLoopUntilIdle(60_000);
}

fn load(browser: *Browser, html: []const u8) !void {
    try open(browser, html);
    _ = try browser.runEventLoopUntilIdle(60_000);
}

fn open(browser: *Browser, html: []const u8) !void {
    const page = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><title>t</title><link rel=icon href='data:,'>", html });
    defer testing.allocator.free(page);
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://example.test/" });
}

test "a page of text has no context" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser, "<p>one<p>two");
    try testing.expectEqual(before, try contexts());
}

test "nor has one with style sheets and pictures" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser,
        \\<link rel=stylesheet href="data:text/css,p%7Bcolor:red%7D">
        \\<style>h1 { color: blue } @media print { p { color: black } }</style>
        \\<h1>one</h1><p style="font-weight: bold">two
        \\<img alt=a src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
        \\<img loading=lazy src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
    );
    try testing.expectEqual(before, try contexts());
}

test "nor has one with forms, tables and what opens" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser,
        \\<form action=/a><label>a <input name=a value=1 autofocus></label><select name=b><option>1<option selected>2</select>
        \\<textarea>x</textarea><input type=checkbox checked><input type=radio name=r><button>go</button></form>
        \\<details open><summary>s</summary>d</details><details name=n><summary>s</summary>d</details>
        \\<dialog open>x</dialog><div popover id=p>y</div><button popovertarget=p>z</button>
        \\<table><b>moved</b><tr><td>1<td>2</table><p><b><i>one</b>two</i>
        \\<template><p>t</p></template><svg><use href="#a"/><g id=a></g></svg><video controls></video>
    );
    try testing.expectEqual(before, try contexts());
}

test "nor has one with a font of its own, which a script that comes later finds loaded or failed" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser,
        \\<style>@font-face { font-family: f; src: url(data:font/woff2,x) } p { font-family: f }</style><p>one
    );
    try testing.expectEqual(before, try contexts());
    const page = browser.current_context.?;
    const said = try page.evaluateScriptToString(
        \\globalThis.said = '';
        \\const ready = document.fonts.ready;
        \\ready.then((set) => { said += (set === document.fonts) + ' ' + set.status + ' ' + [...set].map((f) => f.family + ' ' + f.status); });
        \\ready === document.fonts.ready
    , testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true", said);
    _ = try browser.runEventLoopUntilIdle(60_000);
    const later = try page.evaluateScriptToString("said", testing.allocator);
    defer testing.allocator.free(later);
    try testing.expectEqualStrings("true loaded f error", later);
}

test "the fonts of a page's sheets are there after its first script and a collection" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser,
        \\<style>
        \\@font-face { font-family: a; src: url(data:font/woff2,x) } @font-face { font-family: b; src: url(data:font/woff2,x) }
        \\@font-face { font-family: c; src: url(data:font/woff2,x) } @font-face { font-family: d; src: url(data:font/woff2,x) }
        \\p { font-family: c }</style><p>one
    );
    try testing.expectEqual(before, try contexts());
    const page = browser.current_context.?;
    for (0..2) |_| {
        const size = try page.evaluateScriptToString("document.fonts.size", testing.allocator);
        defer testing.allocator.free(size);
        try testing.expectEqualStrings("4", size);
        try collect(browser);
    }
    const said = try page.evaluateScriptToString("[...document.fonts].map((f) => f.family + ' ' + f.status).join()", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("a unloaded,b unloaded,c error,d unloaded", said);
}

test "and so are the files that its user chose before" {
    var chosen = testing.tmpDir(.{});
    defer chosen.cleanup();
    var room: [3][std.Io.Dir.max_path_bytes]u8 = undefined;
    var paths: [3][]const u8 = undefined;
    for (&room, &paths, [_][]const u8{ "a.txt", "b.txt", "c.txt" }) |*buffer, *path, name| {
        try chosen.dir.writeFile(testing.io, .{ .sub_path = name, .data = name });
        path.* = buffer[0..try chosen.dir.realPathFile(testing.io, name, buffer)];
    }
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<form><input type=file name=f multiple></form>");
    const page = browser.current_context.?;
    const input = (try dom.selector_matching.querySelector(page.document_instance.?, "input")) orelse return error.NoElement;
    try html_steps.file_selection.setFilesFromPaths(input, &paths);
    _ = try browser.runEventLoopUntilIdle(60_000);
    for (0..2) |_| {
        const said = try page.evaluateScriptToString("[...document.querySelector('input').files].map((f) => f && f.name).join() + ' ' + new FormData(document.forms[0]).getAll('f').length", testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings("a.txt,b.txt,c.txt 3", said);
        try collect(browser);
    }
}

test "nor has one whose styles animate it, and a script that comes later finds the animations" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try open(browser,
        \\<style>
        \\@keyframes k { from { opacity: 0 } to { opacity: 1 } }
        \\.for-ever { animation: k 1s infinite } .short { animation: k 10ms } .held { animation: k 1s paused }
        \\</style><p class=for-ever id=a>one<p class=short>two<p class=held id=c>three
    );
    // One of them never ends, and the page never rests. Each frame in which it goes on moves the values: forty of them, in which the short one is over.
    const animations = dom.animations.registry.of(browser.current_context.?.document_instance.?.ctx) orelse return error.NoAnimations;
    const values = animations.values_revision;
    const waiting: give_up.Deadline = .default();
    while (animations.values_revision < values + 40) {
        if (!waiting.on("forty frames of an animation")) return error.NoFrames;
        _ = try browser.runEventLoopBlocking(5);
    }
    try testing.expectEqual(before, try contexts());
    const page = browser.current_context.?;
    const said = try page.evaluateScriptToString(
        \\document.getAnimations().map((a) => a.animationName + ' ' + a.playState + ' of ' + a.effect.target.id).sort().join() + ' ' +
        \\  (document.getAnimations()[0] === document.getElementById('a').getAnimations()[0]) + ' ' + (document.getAnimations()[0].timeline === document.timeline)
    , testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("k paused of c,k running of a true true", said);
}

test "nor has one that another without a script follows" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    for (0..3) |_| try load(browser, "<p>one<p>two");
    try testing.expectEqual(before, try contexts());
}

test "a page has one from its first script on, and it finds the page" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context.?;
    const before = try contexts();
    try load(browser,
        \\<style>p { color: rgb(1, 2, 3) }</style><p id=p>one
        \\<script>document.body.append(getComputedStyle(p).color, ' ', document.styleSheets.length, ' ', document.readyState)</script>
        \\<p>two
    );
    try testing.expectEqual(before + 1, try contexts());
    const said = try page.evaluateScriptToString("document.body.textContent.replace(/\\s+/g, ' ')", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("one document.body.append(getComputedStyle(p).color, ' ', document.styleSheets.length, ' ', document.readyState) rgb(1, 2, 3) 1 loadingtwo", said);
}

test "nor has a frame without a script, in a page without one" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try load(browser, "<p>one<iframe srcdoc='<p>two'></iframe><iframe></iframe>");
    try testing.expectEqual(before, try contexts());
}

test "nor has a frame without a script, when its page changes the storage of their site" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context.?;
    const before = try contexts();
    // The first change meets the frame's initial about:blank, the later one its document.
    try load(browser, "<iframe srcdoc='<p>two'></iframe><script>localStorage.first = 1; sessionStorage.first = 1</script>");
    testing.allocator.free(try page.evaluateScriptToString("for (let i = 0; i < 100; i++) localStorage.second = i; sessionStorage.second = 2; localStorage.clear()", testing.allocator));
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(before + 1, try contexts());
}

test "a frame whose body asks for the storage's events hears of a change, script or none before it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context.?;
    try load(browser, "<iframe srcdoc='<body onstorage=\"parent.said = event.key + event.newValue + (event.storageArea === localStorage)\">two'></iframe><script>said = 0</script>");
    testing.allocator.free(try page.evaluateScriptToString("localStorage.second = 2", testing.allocator));
    _ = try browser.runEventLoopUntilIdle(60_000);
    const said = try page.evaluateScriptToString("said", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("second2true", said);
}

/// A site on this machine: a page, its style sheet, two pictures of it and the page of a frame.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    const page = "<!doctype html><title>t</title><link rel=icon href='data:,'><link rel=stylesheet href=s.css><p>one<img src=a.gif><img src=b.gif><iframe src=frame.html></iframe>";

    fn start() !*Site {
        const self = try testing.allocator.create(Site);
        errdefer testing.allocator.destroy(self);
        self.listener = try LoopbackListener.open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        testing.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            answer(stream) catch {};
        }
    }

    fn answer(stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const asked = reader.interface.buffered();
        const kind, const body = if (std.mem.startsWith(u8, asked, "GET /s.css "))
            .{ "text/css", "p { color: rgb(1, 2, 3) }" }
        else if (std.mem.startsWith(u8, asked, "GET /frame.html "))
            .{ "text/html", "<!doctype html><title>f</title><link rel=stylesheet href=s.css><p>two" }
        else if (std.mem.startsWith(u8, asked, "GET / "))
            .{ "text/html", page }
        else
            .{ "image/gif", "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;" };
        var output: [1024]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ kind, body.len, body });
        try writer.interface.flush();
    }
};

test "nor has a page of a site, whose resources are in its timeline for a script that asks" {
    const site = try Site.start();
    defer site.stop();
    var address: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&address, "http://127.0.0.1:{d}/", .{site.listener.port()});
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try contexts();
    try browser.navigate(url, .window);
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(before, try contexts());

    const page = browser.current_context.?;
    const said = try page.evaluateScriptToString(
        \\const at = performance.getEntriesByType('resource');
        \\at.map((e) => e.name.replace(/.*\//, '') + ' ' + e.initiatorType).sort().join() + ' ' +
        \\  (at[0] === performance.getEntriesByType('resource')[0]) + ' ' + at.every((e, n) => e.duration >= 0 && (n === 0 || e.startTime >= at[n - 1].startTime)) + ' ' +
        \\  performance.getEntriesByType('navigation')[0].name.replace(/.*:\d+/, '') + ' ' + getComputedStyle(document.querySelector('p')).color + ' ' +
        \\  document.images[0].naturalWidth + ' ' + frames[0].document.title + ' ' + frames[0].performance.getEntriesByType('resource').length
    , testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("a.gif img,b.gif img,frame.html iframe,s.css link true true / rgb(1, 2, 3) 1 f 1", said);
    // The page's own and its frame's.
    try testing.expectEqual(before + 2, try contexts());
}
