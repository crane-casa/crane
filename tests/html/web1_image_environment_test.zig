//! An img with `srcset`, or in a `picture`, follows the window: another width may bring another file (HTML 4.8.4.3.13, "reacting to environment changes"; GitHub #666).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dom = @import("dom");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");

const script =
    \\globalThis.said = []; let count = 0; document.body.innerHTML = '<iframe id=f style="width: 350px; height: 100px; border: 0"></iframe>'; globalThis.doc = f.contentDocument;
    \\const drawing = (w) => `data:image/svg+xml,<svg%20xmlns='http://www.w3.org/2000/svg'%20width='${w}'%20height='10'/>`;
    \\// A file that there is, by its name, and one that is no picture.
    \\globalThis.file = (name) => `${drawing(10)}#${name}`; globalThis.none = (name) => `data:,x#${name}`;
    \\const hear = (img) => { img.heard = []; img.onload = () => img.heard.push('load'); img.onerror = () => img.heard.push('error'); return img; };
    \\globalThis.make = (attributes) => { const img = hear(doc.createElement('img')); for (const [key, value] of Object.entries(attributes)) img.setAttribute(key, value); return img; };
    \\// A picture with a file for a wide window, and its img's own for any other.
    \\globalThis.within = (wide, own) => { const p = doc.createElement('picture'), s = doc.createElement('source'), img = hear(doc.createElement('img')); s.media = '(min-width: 300px)'; s.srcset = wide; img.src = own; p.append(s, img); return img; };
    \\globalThis.all = {}; globalThis.say = (what) => said.push(what + ': ' + Object.entries(all).map(([name, img]) => `${name} ${img.currentSrc.split('#')[1]} ${img.heard.splice(0).join('+') || '-'} ${img.complete}${img.says ? ' ' + img.naturalWidth : ''}`).join(', '));
;

fn follows() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    for ([_][2][]const u8{
        .{ "all.apart = within(file('wide'), file('narrow')); all.shown = within(file('wide'), file('narrow')); doc.body.append(all.shown.parentNode); all.bad = within(none('wide'), none('narrow')); all.goes = within(file('wide'), none('narrow')); all.comes = within(none('wide'), file('narrow')); all.same = within(file('one'), file('one'));", "say('wide')" },
        .{ "f.style.width = '250px'", "say('narrow')" },
        .{ "f.style.width = '350px'", "say('wide again')" },
        // By width, where the file that is there is large enough; by width, where it is not; and one alone, which counts for less.
        .{ "all = { w: make({ srcset: `${file('300w')} 300w, ${file('400w')} 400w, ${file('800w')} 800w`, sizes: '100vw' }), one: make({ srcset: `${file('only')} 100w`, sizes: '(min-width: 300px) 50px, 200px' }) }; all.one.says = true;", "say('by width')" },
        .{ "f.style.width = '250px'", "say('narrower')" },
        .{ "f.style.width = '600px'", "say('wider')" },
        // No source but for a wide window.
        .{ "f.style.width = '200px'; doc.body.offsetWidth; all = { none: within(file('wide'), '') };", "say('of no source')" },
        .{ "f.style.width = '350px'", "say('of one')" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try page.run(step[0]);
        try page.settle();
        try page.run(step[1]);
    }
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\wide: apart wide load true, shown wide load true, bad wide error true, goes wide load true, comes wide error true, same one load true
        \\narrow: apart narrow load true, shown narrow load true, bad narrow - true, goes wide - true, comes narrow load true, same one - true
        \\wide again: apart wide load true, shown wide load true, bad wide - true, goes wide - true, comes narrow - true, same one - true
        \\by width: w 400w load true, one only load true 5
        \\narrower: w 400w - true, one only - true 20
        \\wider: w 800w load true, one only - true 5
        \\of no source: none undefined error true
        \\of one: none wide load true
    , said);
}

test "an img follows the window to another file (GitHub #666)" {
    try helpers.onFreshThread(follows);
}

/// What a listener of a media query reads is of the same window; and a canvas draws the old image until the new one is there.
fn during() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("all.bad = within(none('wide'), none('narrow')); all.shown = within(file('wide'), file('narrow'));");
    try page.settle();
    try page.run(
        \\f.contentWindow.matchMedia('(min-width: 300px)').onchange = () => {
        \\  const ctx = document.createElement('canvas').getContext('2d'); let drawn; try { drawn = ctx.createPattern(all.shown, 'repeat') ? 'drawn' : 'nothing'; } catch (e) { drawn = e.name; }
        \\  said.push(`${all.bad.currentSrc.split('#')[1]} ${all.shown.currentSrc.split('#')[1]} ${drawn}`); };
        \\f.style.width = '250px';
    );
    try page.settle();
    const said = try page.evaluate("said.join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("narrow wide drawn", said);
}

test "while the other file is on its way the old image is there (GitHub #666)" {
    try helpers.onFreshThread(during);
}

/// Who watches the window for an image does not hold it: a thousand in no document go, and the window moves after the last of them.
fn letsGo() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("globalThis.links = []; for (let i = 0; i < 1000; i++) links.push(new WeakRef(within(file('wide'), file('narrow'))));");
    try page.settle();
    try page.run("collectNow();");
    try page.settle();
    try page.run("collectNow(); f.style.width = '250px';");
    try page.settle();
    // And among those in their places, one that is there.
    try page.run("all.here = within(file('wide'), file('narrow'));");
    try page.settle();
    try page.run("f.style.width = '350px'");
    try page.settle();
    try page.run("say(links.filter((link) => link.deref()).length)");
    const said = try page.evaluate("said.join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("0: here wide load+load true", said);
}

test "no image is held for the window that it follows (GitHub #666)" {
    try helpers.onFreshThread(letsGo);
}

/// The window moves ten times while the first file is on its way: each request that is given up is ended, and one image comes, the right one.
fn movesMeanwhile() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const drawing = "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'/>";
    const routes = [_]http.Route{
        .{ .path = "/page", .content_type = "text/html", .body = "<!doctype html><iframe id=f style='width: 350px; height: 100px; border: 0'></iframe>" },
        .{ .path = "/wide", .content_type = "image/svg+xml", .body = drawing, .held = true },
        .{ .path = "/narrow", .content_type = "image/svg+xml", .body = drawing, .held = true },
    };
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigateWithOptions("http://follows.test/page", .window, .{ .skip_load = false });
    const page: helpers.Page = .{ .browser = browser };
    try page.settle();
    try page.run(
        \\globalThis.heard = []; const doc = f.contentDocument, p = doc.createElement('picture'), s = doc.createElement('source'); globalThis.img = doc.createElement('img'); s.media = '(min-width: 300px)';
        \\s.srcset = 'http://follows.test/wide'; img.onload = () => heard.push('load'); img.onerror = () => heard.push('error'); img.src = 'http://follows.test/narrow'; p.append(s, img); doc.body.append(p);
    );
    const waiting: give_up.Deadline = .default();
    for (0..11) |move| {
        const is_wide = move % 2 == 0;
        if (move != 0) try page.run(if (is_wide) "f.style.width = '350px'" else "f.style.width = '250px'");
        const path = if (is_wide) "/wide" else "/narrow";
        while (server.count(path) <= move / 2) {
            if (!waiting.on("the file of the window is asked for")) return error.TimedOut;
            _ = try browser.runEventLoopBlocking(1);
        }
        try testing.expectEqual(@as(usize, 1), dom.agent_fetches.of(browser.getRealm().?).?.inFlight());
    }
    server.release("/wide");
    server.release("/narrow");
    try page.settle();
    const said = try page.evaluate("[heard.join(), img.currentSrc, img.complete, img.naturalWidth].join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("load http://follows.test/wide true 10", said);
    try testing.expectEqual([2]u32{ 6, 5 }, .{ server.count("/wide"), server.count("/narrow") });
}

test "an img whose window moves while its file is on its way ends the requests that it gives up (GitHub #666)" {
    try helpers.onFreshThread(movesMeanwhile);
}
