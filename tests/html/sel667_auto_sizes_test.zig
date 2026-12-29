//! `<img loading=lazy sizes=auto>` takes the file that is right for the width that it is laid out with (HTML 4.8.4.3.11, "parse a sizes attribute"; GitHub #2105): publishing systems write
//! `sizes="auto, ..."` on every lazy image. Crane had gone by the rest of the list, or by the window's width, and loaded larger files than the page needs.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");

const script =
    \\globalThis.said = []; let count = 0;
    \\const drawing = (w) => `data:image/svg+xml,<svg%20xmlns='http://www.w3.org/2000/svg'%20width='${w}'%20height='10'/>`;
    \\// Three files, for a width of 50, of 500 and of 5000.
    \\globalThis.set = () => { const own = ++count; return [50, 500, 5000].map((w) => `${drawing(w)}#${w}/${own} ${w}w`).join(', '); };
    \\globalThis.make = (id, sizes, style, more = {}) => {
    \\  const i = document.createElement('img'); i.id = id; i.loading = 'lazy'; i.sizes = sizes; i.style.cssText = 'display: block; height: 10px; ' + style; Object.assign(i, more);
    \\  i.loads = 0; i.onload = () => i.loads++; i.srcset = set(); document.body.append(i); return i;
    \\};
    \\// Which file it has, how often one came, and as how wide it counts.
    \\globalThis.say = (what, i) => said.push(`${what}: ${i.complete && i.loads ? i.currentSrc.split('#')[1].split('/')[0] : 'none'} ${i.loads} ${i.naturalWidth}`);
;

/// The first six rows are those of Chrome 160, Firefox 162 and Safari 27.3 (wpt-results/lanes/sel667/t2105). An image that gets narrower keeps the larger file that it has, as in Chrome;
/// Firefox and Safari load a smaller one then.
const expected =
    \\a: 50 1 50
    \\b: 500 1 400
    \\c: 50 1 40
    \\d: 50 1 40
    \\e: none 0 0
    \\as wide as the content: 500 1 380
    \\wider: 500 2 400
    \\narrower: 500 2 45
    \\wider than its file: 5000 3 600
    \\not shown: 5000 3 600
    \\another set, not shown: 5000 3
    \\shown again: 5000 4 600
    \\of a picture: 50 1 30
    \\by a source without sizes: 500 1 300
    \\not auto: 500 1 400
    \\of an empty sizes: 5000
    \\shown for the first time: 50 1 50
    \\out of the document and in again: 500 2 400
    \\no longer auto: 50 5 40
;

fn sizes() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    for ([_][2][]const u8{
        .{
            "document.body.style.margin = 0; make('a', 'auto', 'width: 50px'); make('b', 'AUTO, 100vw', 'width: 400px'); make('c', 'auto, 40px', 'width: 400px', { loading: 'eager' }); make('d', ' auto, 40px', 'width: 400px'); make('e', 'auto', 'width: 50px; display: none'); make('f', 'auto', 'box-sizing: border-box; padding: 0 10px; width: 400px');",
            "for (const i of [a, b, c, d, e]) say(i.id, i); say('as wide as the content', f);",
        },
        .{ "a.style.width = '400px';", "say('wider', a);" },
        .{ "a.style.width = '45px';", "say('narrower', a);" },
        .{ "a.style.width = '600px';", "say('wider than its file', a);" },
        .{ "a.style.display = 'none';", "say('not shown', a);" },
        // (It goes by the width that it had, and its file is lazy: it comes when the image is shown.)
        .{ "a.srcset = set();", "said.push(`another set, not shown: ${a.currentSrc.split('#')[1].split('/')[0]} ${a.loads}`);" },
        .{ "a.style.display = 'block';", "say('shown again', a);" },
        .{ "globalThis.picture = document.createElement('picture'); picture.innerHTML = `<source sizes=\"auto\" srcset=\"${set()}\"><img loading=lazy sizes=auto style='width: 30px; height: 10px'>`; globalThis.p = picture.lastChild; p.loads = 0; p.onload = () => p.loads++; document.body.append(picture);", "say('of a picture', p);" },
        // A source without `sizes` goes by those of the img (4.8.4.3.9 steps 5.7-9): all three where they are `auto`, Safari 27.3 for any others too.
        .{
            "globalThis.within = (source, more) => { const p = document.createElement('picture'); p.innerHTML = `<source ${source} srcset=\"${set()}\"><img ${more} style='height: 10px'>`; const i = p.lastChild; i.loads = 0; i.onload = () => i.loads++; document.body.append(p); return i; }; globalThis.g = within('', 'loading=lazy sizes=auto'); g.style.width = '300px'; globalThis.h = within('', 'sizes=400px'); globalThis.k = within('sizes', 'sizes=400px');",
            "say('by a source without sizes', g); say('not auto', h); said.push(`of an empty sizes: ${k.currentSrc.split('#')[1].split('/')[0]}`);",
        },
        .{ "e.style.display = 'block';", "say('shown for the first time', e);" },
        .{ "{ const i = e; i.remove(); i.style.width = '400px'; document.body.append(i); }", "say('out of the document and in again', e);" },
        .{ "a.sizes = '40px'; a.srcset = set();", "say('no longer auto', a);" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try page.run(step[0]);
        try page.settle();
        try page.run(step[1]);
    }
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

test "a lazy image with sizes=auto takes the file for the width that it is laid out with" {
    try helpers.onFreshThread(sizes);
}

/// What the parser asks for while a script holds it up is the file that the image takes then.
fn ahead() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const drawing = "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'/>";
    const routes = [_]http.Route{
        .{ .path = "/page", .content_type = "text/html", .body = "<!doctype html><script src=/script></script><picture><source srcset='/50 50w, /500 500w, /5000 5000w'><img sizes=400px></picture><script>1</script>" },
        .{ .path = "/script", .body = "1", .held = true },
        .{ .path = "/50", .content_type = "image/svg+xml", .body = drawing },
        .{ .path = "/500", .content_type = "image/svg+xml", .body = drawing },
        .{ .path = "/5000", .content_type = "image/svg+xml", .body = drawing },
    };
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigateWithOptions("http://sizes.test/page", .window, .{ .skip_load = false });
    const waiting: give_up.Deadline = .default();
    while (server.count("/50") + server.count("/500") + server.count("/5000") == 0) {
        if (!waiting.on("an image is asked for")) return error.TimedOut;
        _ = try browser.runEventLoopBlocking(1);
    }
    server.release("/script");
    const page: helpers.Page = .{ .browser = browser };
    while (true) {
        const answer = try page.evaluate("document.readyState");
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "complete")) break;
        if (!waiting.on("the page has loaded")) return error.TimedOut;
        _ = try browser.runEventLoopBlocking(1);
    }
    try testing.expectEqual([3]u32{ 0, 1, 0 }, .{ server.count("/50"), server.count("/500"), server.count("/5000") });
}

test "the parser asks ahead for the file that a source without sizes gives the image" {
    try helpers.onFreshThread(ahead);
}
