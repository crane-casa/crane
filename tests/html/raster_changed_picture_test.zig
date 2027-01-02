//! An img whose source is another now shows the picture that it had until the new one is there, and that as large as it was (HTML 4.8.4.3.5, "update the image data", steps 16 to 18 and 27: the new one is
//! the pending request, and the current request's is shown; GitHub #2700). Chrome 160, Firefox 162 and Safari 27.3 do so, but for an element that is taken out and put back, which has nothing in Chrome and
//! Safari. That a canvas takes nothing of the old one is in parse2_image_source_moved_test.zig.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const http = @import("module1_http_server.zig");

/// A bitmap file of one color, `side` by `side`: 24 bits, its rows from below.
fn bitmap(comptime side: u32, comptime color: u24) *const [54 + side * ((side * 3 + 3) & ~@as(u32, 3))]u8 {
    comptime {
        @setEvalBranchQuota(10_000);
        const row = (side * 3 + 3) & ~@as(u32, 3);
        var out: [54 + side * row]u8 = @splat(0);
        out[0..2].* = "BM".*;
        for ([_][2]u32{ .{ 2, out.len }, .{ 10, 54 }, .{ 14, 40 }, .{ 18, side }, .{ 22, side }, .{ 26, 24 << 16 | 1 }, .{ 34, side * row } }) |field| std.mem.writeInt(u32, out[field[0]..][0..4], field[1], .little);
        for (0..side) |y| for (0..side) |x| std.mem.writeInt(u24, out[54 + y * row + x * 3 ..][0..3], color, .little);
        const made = out;
        return &made;
    }
}

const old = 0x0000FF;
const new = 0x00FF00;
const white = 0xFFFFFF;

const Case = struct {
    /// What the page is, with the old picture in its corner; and what a script does to it, where `next` is the address of the new one.
    markup: []const u8 = "<img id=img src=/old.bmp>",
    change: []const u8,
    /// What is there while the new one is on its way, and after that.
    meanwhile: u24 = old,
    after: u24 = new,
    /// How wide the element is then.
    widths: [2]u32 = .{ 20, 10 },
    is_gone: bool = false,
};
const cases = [_]Case{
    .{ .change = "img.src = next" },
    .{ .change = "img.srcset = `${next} 1x`" },
    .{ .markup = "<picture><source srcset=/old.bmp><img id=img src=/old.bmp></picture>", .change = "document.querySelector('source').srcset = next" },
    .{ .markup = "<img id=img src=/old.bmp style='width: 30px; height: 30px'>", .change = "img.src = next", .widths = .{ 30, 30 } },
    .{ .markup = "<img id=img src=/old.bmp loading=lazy>", .change = "img.src = next" },
    .{ .change = "img.src = next; img.decode().catch(() => 0)" },
    // By way of one that nobody waits for.
    .{ .change = "img.src = '/never.bmp'; img.src = next" },
    // Taken out of the page, and put back.
    .{ .change = "img.src = next; const own = img; own.remove(); Promise.resolve().then(() => document.body.append(own))" },
    // Another width of the window.
    .{ .markup = "<iframe id=f style='position: absolute; left: 0; top: 0; width: 100px; height: 50px; border: 0' srcdoc='<body style=\"margin: 0\"><picture><source media=\"(max-width: 60px)\" srcset=/wide><img src=/old.bmp style=\"display: block\"></picture>'></iframe>", .change = "f.contentDocument.querySelector('source').srcset = next; f.style.width = '50px'" },
    // One that there is none of: what is instead of it is there when that is known, and here that is nothing.
    .{ .markup = "<img id=img src=/old.bmp alt=''>", .change = "img.src = next", .after = white, .widths = .{ 20, 0 }, .is_gone = true },
};
/// Without a source there is no picture, at once; and the same one again is no other.
const at_once = [_]struct { []const u8, u24 }{ .{ "img.src = img.src", old }, .{ "img.removeAttribute('src')", white }, .{ "img.src = ''", white } };

const routes = blk: {
    var out: [2 + cases.len]http.Route = undefined;
    out[0] = .{ .path = "/old.bmp", .content_type = "image/bmp", .body = bitmap(20, old) };
    out[1] = .{ .path = "/never.bmp", .content_type = "image/bmp", .body = bitmap(10, 0xFF0000), .held = true };
    for (cases, out[2..], 0..) |case, *route, n| route.* = .{ .path = std.fmt.comptimePrint("/next-{d}.bmp", .{n}), .content_type = if (case.is_gone) "text/plain" else "image/bmp", .body = if (case.is_gone) "" else bitmap(10, new), .held = true, .status = if (case.is_gone) 404 else 200 };
    const made = out;
    break :blk made;
};

const Pages = struct {
    browser: *browser_mod.Browser,

    fn says(self: Pages, source: []const u8) ![]u8 {
        return (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(source, testing.allocator);
    }

    fn run(self: Pages, source: []const u8) !void {
        const answer = try self.says(source);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings("undefined", answer);
    }

    fn until(self: Pages, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            const answer = try self.says(source);
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.ItNeverCame;
    }

    /// The page with `markup` on it, whose old picture is there.
    fn begin(self: Pages, markup: []const u8) !void {
        const source = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; void 0", .{markup});
        defer testing.allocator.free(source);
        try self.run(source);
        try self.until("String(pictures().length == 1 && pictures().every((img) => img.complete && img.naturalWidth == 20))");
        try testing.expectEqual(old, try self.seen());
    }

    /// The colour of the page's picture near its corner.
    fn seen(self: Pages) !u24 {
        const page = self.browser.current_context orelse return error.NoPage;
        const area: platform.Rect = .{ .width = 40, .height = 40 };
        var picture = (try html.page_picture.of(page.document_instance orelse return error.NoDocument, area, testing.allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        const pixels = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
        defer testing.allocator.free(pixels);
        const at = pixels[(5 * 40 + 5) * 4 ..][0..3];
        return std.mem.readInt(u24, at, .big);
    }

    fn expectWidth(self: Pages, width: u32) !void {
        const found = try self.says("pictures()[0].getBoundingClientRect().width");
        defer testing.allocator.free(found);
        try testing.expectEqual(width, try std.fmt.parseInt(u32, found, 10));
    }
};

fn check() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const url = "http://changed.test/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><style>body { margin: 0 } img { display: block }</style><body>", .{ .base_url = url });
    const pages: Pages = .{ .browser = browser };
    try pages.run("globalThis.pictures = () => [...document.images, ...[...document.querySelectorAll('iframe')].flatMap((f) => [...f.contentDocument.images])]; void 0");
    for (cases, routes[2..]) |case, route| {
        errdefer std.debug.print("{s}: {s}\n", .{ case.markup, case.change });
        try pages.begin(case.markup);
        const source = try std.fmt.allocPrint(testing.allocator, "{{ const next = '{s}'; {s}; }} void 0", .{ route.path, case.change });
        defer testing.allocator.free(source);
        try pages.run(source);
        // In the same turn, and when it was asked for.
        try testing.expectEqual(case.meanwhile, try pages.seen());
        const asked: give_up.Deadline = .default();
        while (server.count(route.path) == 0 and asked.on(route.path)) _ = try browser.runEventLoopBlocking(10);
        try testing.expectEqual(case.meanwhile, try pages.seen());
        try pages.expectWidth(case.widths[0]);
        server.release(route.path);
        try pages.until("String(pictures().every((img) => img.complete && !img.currentSrc.endsWith('old.bmp')))");
        try testing.expectEqual(case.after, try pages.seen());
        try pages.expectWidth(case.widths[1]);
    }
    for (at_once) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try pages.begin("<img id=img src=/old.bmp alt=''>");
        const source = try std.fmt.allocPrint(testing.allocator, "{s}; void 0", .{row[0]});
        defer testing.allocator.free(source);
        try pages.run(source);
        try testing.expectEqual(row[1], try pages.seen());
        for (0..5) |_| _ = try browser.runEventLoopBlocking(5);
        try testing.expectEqual(row[1], try pages.seen());
    }
}

test "an img shows the picture that it had until the one that is its source now is there (GitHub #2700)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try check();
}
