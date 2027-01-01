//! Print Page (18.1; GitHub #717): what the page shows on paper alone is loaded first, and the frame that it has coming is run; a session that ends meanwhile leaves nothing. What is on the sheets is asked
//! of Page.printToPDF (tests/devtools/ras_print_test.zig).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const platform = @import("platform");
const h = @import("harness.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const pixel = "data:image/gif;base64,R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw==";
const page = "<!doctype html><style>@media print{p{background:url(" ++ pixel ++ ")}}</style><title>A page</title><p>printed";

fn prints() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    const asked = try harness.eval("requestAnimationFrame(() => { document.title = 'drawn' }); return document.title;");
    defer testing.allocator.free(asked);
    const answer = try harness.send(.print_page, "{\"background\":true,\"page\":{\"width\":10,\"height\":12}}");
    defer answer.deinit();
    const text = try answer.data();
    const decoder = std.base64.standard.Decoder;
    const data = text[1 .. text.len - 1];
    const pdf = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    defer testing.allocator.free(pdf);
    try decoder.decode(pdf, data);
    try testing.expectStringStartsWith(pdf, "%PDF-");
    try testing.expectEqual(1, std.mem.count(u8, pdf, "/Type/Page/"));
    try testing.expectEqual(1, std.mem.count(u8, pdf, "/Subtype/Image"));
    try testing.expectEqual(1, std.mem.count(u8, pdf, "/Title(drawn)"));

    for ([_][]const u8{ "{\"scale\":9}", "{\"pageRanges\":[\"7\"]}", "{\"margin\":{\"left\":11,\"right\":11}}" }) |wrong| {
        const refused = try harness.send(.print_page, wrong);
        defer refused.deinit();
        try testing.expect(refused == .failure);
    }
}

/// How often a command was answered, and whether by an error.
const Heard = struct {
    times: u32 = 0,
    failed: bool = false,

    fn done(context: *anyopaque, answer: h.webdriver.remote_end.Answer) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.times += 1;
        self.failed = answer == .failure;
    }
};

fn endsMeanwhile() !void {
    var heard: Heard = .{};
    {
        var harness = try h.Harness.start(page);
        defer harness.deinit();
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"pageRanges\":[\"1-2\"]}", .{});
        defer parsed.deinit();
        const asked = try harness.eval("requestAnimationFrame(() => {}); return 1;");
        defer testing.allocator.free(asked);
        harness.remote.run(.{ .command = .print_page, .parameters = parsed.value }, .{ .context = &heard, .done = Heard.done });
        try testing.expectEqual(0, heard.times);
    }
    try testing.expectEqual(Heard{ .times = 1, .failed = true }, heard);
}

test "a print that waits is answered when its session ends" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(endsMeanwhile);
}

test "Print Page is of the frame that the page has coming, with what it has on paper alone (18.1)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(prints);
}

/// A page whose address takes requests and answers none.
fn neverAnswered(comptime script: []const u8, comptime check: fn (harness: *h.Harness) anyerror!void) !void {
    var listener: LoopbackListener = try .open(.{});
    var is_open = true;
    defer if (is_open) listener.close();
    var url: [64]u8 = undefined;
    var harness = try h.Harness.startAt("<!doctype html><title>A page</title><p>printed", try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/", .{listener.port()}));
    defer harness.deinit();
    testing.allocator.free(try harness.eval(script));
    try check(&harness);
    listener.close();
    is_open = false;
}

fn printedAtOnce(harness: *h.Harness) !void {
    var heard: Heard = .{};
    harness.remote.run(.{ .command = .print_page, .parameters = .{ .object = .empty } }, .{ .context = &heard, .done = Heard.done });
    try testing.expectEqual(Heard{ .times = 1 }, heard);
}

/// (For two seconds at the most, as Chrome 160 waits. No test holds a clock to that.)
fn isAwaited(harness: *h.Harness) !void {
    // The frame that the page has coming holds a print up too. (The page is never idle: its request is open.)
    for (0..4) |_| _ = try harness.browser.runEventLoopUntilIdle(25);
    var heard: Heard = .{};
    harness.remote.run(.{ .command = .print_page, .parameters = .{ .object = .empty } }, .{ .context = &heard, .done = Heard.done });
    try testing.expectEqual(0, heard.times);
    // Its end answers it.
    harness.remote.destroy();
    harness.remote = try h.RemoteEnd.create(testing.allocator, harness.browser);
    try testing.expectEqual(1, heard.times);
}

fn heldByNoScript() !void {
    try neverAnswered("void fetch('/open'); const asked = new XMLHttpRequest(); asked.open('GET', '/one-more'); asked.send();", printedAtOnce);
}

fn heldByWhatIsShown() !void {
    try neverAnswered("document.body.append(Object.assign(new Image(), { src: '/picture' }));", isAwaited);
    try neverAnswered("const font = new FontFace('never', 'url(/font)'); document.fonts.add(font); void font.load();", isAwaited);
    try neverAnswered("document.head.insertAdjacentHTML('beforeend', '<link rel=stylesheet href=/sheet>');", isAwaited);
}

// (GitHub #2584. A page with a long poll has a request open always.)
test "what a script of the page fetches holds no print up" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(heldByNoScript);
}

test "a picture, a font or a sheet that is on its way holds a print up" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(heldByWhatIsShown);
}

fn times(comptime text: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ text;
    return out;
}

fn refusesTooLong() !void {
    var harness = try h.Harness.startWithPictures("<!doctype html><title>A page</title><div style='position:fixed;top:0'>" ++ comptime times("abcdefghij", 100) ++ "</div><div id=long style='height:480000px'></div>", 250_000);
    defer harness.deinit();
    {
        const refused = try harness.send(.print_page, "{}");
        defer refused.deinit();
        try testing.expectEqual(h.ErrorCode.unknown_error, try refused.errorCode());
        try testing.expectEqualStrings("The page is too long to print", refused.failure.message);
    }
    // The session and its page go on.
    const title = try harness.eval("document.getElementById('long').remove(); return document.title;");
    defer testing.allocator.free(title);
    try testing.expectEqualStrings("\"A page\"", title);
    const printed = try harness.send(.print_page, "{}");
    defer printed.deinit();
    _ = try printed.data();
}

test "a page that is more than a print may have is refused by an error that says so, and its session goes on (18.1)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(refusesTooLong);
}

/// Nobody waits for the file any more from the moment that `most` bytes of it are there.
const Leaves = struct {
    most: usize,
    len: usize = 0,
    has_left: std.atomic.Value(bool) = .init(false),
    writer: std.Io.Writer = .{ .vtable = &.{ .drain = drain }, .buffer = &.{} },

    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *Leaves = @alignCast(@fieldParentPtr("writer", writer));
        var count: usize = 0;
        for (data, 0..) |bytes, i| count += bytes.len * if (i + 1 == data.len) splat else 1;
        self.len += count;
        if (self.len >= self.most) self.has_left.store(true, .monotonic);
        return count;
    }
};

fn endsWithWhoAsked() !void {
    // 200 sheets or so, each with another line of its own, and a text on all.
    var harness = try h.Harness.start("<!doctype html><title>A page</title><div style='position:fixed;top:0'>on all of them</div><script>for (let i = 0; i < 200; i++) document.write(`<p style='break-after:page'>${i}`)</script>");
    defer harness.deinit();
    const before = try harness.eval("return document.title + innerWidth;");
    defer testing.allocator.free(before);
    const id = harness.browser.hostTraversableId().?;
    var whole: Leaves = .{ .most = std.math.maxInt(usize) };
    try browser_mod.page_print.write(harness.browser, id, testing.allocator, .{}, &whole.writer, .{ .given_up = &whole.has_left });
    for ([_]usize{ 1, whole.len / 2 }) |most| {
        var leaves: Leaves = .{ .most = most };
        try testing.expectError(error.GivenUp, browser_mod.page_print.write(harness.browser, id, testing.allocator, .{}, &leaves.writer, .{ .given_up = &leaves.has_left }));
        // (What was being written is written to its end: no sheet has so much. The fonts are behind all of them.)
        try testing.expect(leaves.len < most + 4096);
    }
    var none: Leaves = .{ .most = 0 };
    none.has_left.store(true, .monotonic);
    try testing.expectError(error.GivenUp, browser_mod.page_print.write(harness.browser, id, testing.allocator, .{}, &none.writer, .{ .given_up = &none.has_left }));
    // (The first line of every file.)
    try testing.expect(none.len < 64);
    // The page is as it was.
    const after = try harness.eval("return document.title + innerWidth;");
    defer testing.allocator.free(after);
    try testing.expectEqualStrings(before, after);
}

test "a print that nobody waits for any more ends with the sheet that it is at (GitHub #2487)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(endsWithWhoAsked);
}
