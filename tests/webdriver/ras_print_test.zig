//! Print Page (18.1; GitHub #717): what the page shows on paper alone is loaded first, and the frame that it has coming is run; a session that ends meanwhile leaves nothing. What is on the sheets is asked
//! of Page.printToPDF (tests/devtools/ras_print_test.zig).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const h = @import("harness.zig");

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

fn times(comptime text: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ text;
    return out;
}

fn refusesTooLong() !void {
    var harness = try h.Harness.startWithPictures("<!doctype html><title>A page</title><div style='position:fixed;top:0'>" ++ comptime times("abcdefghij", 20) ++ "</div><div id=long style='height:480000px'></div>", 250_000);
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
