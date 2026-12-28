//! Page.printToPDF (GitHub #717): how many sheets there are, how large, and what is on them, by the text that a reader finds; and what is refused, in Chrome 160's words, which was asked each of these.
//! Firefox and Safari have no DevTools protocol of their own; how their sheets and Chrome's look beside Crane's is in the module comment of kit/html_layout/sheets_test.zig.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// Three sheets of 9.6 inches at 96 px each, whatever the letters are: the second begins with a heading.
const markup = "<!doctype html><html lang=en><title>A page</title><style>body{margin:0;font:20px serif}@media print{#screen{display:none}}@media screen{#print{display:none}}</style>" ++
    "<body><h1 id=one>First</h1><p id=screen>on a screen</p><p id=print>on paper</p><a href='#two'>to the second</a> <a href='https://example.com/'>out</a>" ++
    "<h1 id=two style='break-before:page'>Second</h1><p style='break-before:page'>third</p>" ++
    "<script>said=[];for(const t of ['beforeprint','afterprint'])addEventListener(t,()=>said.push(t+matchMedia('print').matches));matchMedia('print').onchange=e=>said.push('change'+e.matches)</script>";
const pages = [_]events.Page{.{ "/page", markup, "" }};

fn start(fx: *events.Fixture) !Tab {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try fx.start(.{}, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    try page.go("/page");
    return page;
}

/// The file, OWNED.
fn file(page: Tab, params: anytype) ![]u8 {
    const answer = try page.ok("Page.printToPDF", params);
    return decoded(cdp.stringAt(answer, "data").?);
}

fn decoded(data: []const u8) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const out = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    errdefer testing.allocator.free(out);
    try decoder.decode(out, data);
    return out;
}

fn count(in: []const u8, what: []const u8) usize {
    return std.mem.count(u8, in, what);
}

test "a page is as many sheets as its breaks make, of the size that is asked for" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    {
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        try testing.expect(std.mem.startsWith(u8, pdf, "%PDF-"));
        try testing.expectEqual(3, count(pdf, "/Type/Page/"));
        try testing.expectEqual(3, count(pdf, "/MediaBox[0 0 612 792 ]"));
        try testing.expectEqual(1, count(pdf, "/URI(https://example.com/)"));
        // The other link leads to a place in the document itself.
        try testing.expectEqual(1, count(pdf, "/URI("));
        try testing.expectEqual(1, count(pdf, "/Dest(two)"));
        // (No client has asked for the table of contents.)
        try testing.expectEqual(0, count(pdf, "/Outlines"));
    }
    // The page heard of it in this order, as in Chrome 160, and is on a screen again. (In Firefox 161 its media are still those of paper at `afterprint`; Safari 27.3 has the first two so, and was not
    // asked for the others.)
    try page.run("if(!'beforeprintfalse,changetrue,afterprintfalse,changefalse'.startsWith(said.join())||said.length<3)throw Error(said.join());if(matchMedia('print').matches||innerWidth<300)throw Error('on paper')");
    {
        const pdf = try file(page, .{ .landscape = true, .paperWidth = 5, .paperHeight = 7, .pageRanges = "2-", .generateDocumentOutline = true });
        defer testing.allocator.free(pdf);
        try testing.expectEqual(2, count(pdf, "/MediaBox[0 0 504 360 ]"));
        try testing.expectEqual(1, count(pdf, "/Type/Outlines"));
    }
}

test "the file is a stream for a client that asks for one" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    const answer = try page.ok("Page.printToPDF", .{ .transferMode = "ReturnAsStream" });
    try testing.expectEqualStrings("", cdp.stringAt(answer, "data").?);
    const handle = cdp.stringAt(answer, "stream").?;
    const chunk = try page.ok("IO.read", .{ .handle = handle });
    const pdf = try decoded(cdp.stringAt(chunk, "data").?);
    defer testing.allocator.free(pdf);
    try testing.expect(std.mem.startsWith(u8, pdf, "%PDF-"));
}

test "what cannot be printed is refused" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    const bad = -32602;
    const method = "Page.printToPDF";
    try page.refused(method, .{ .paperWidth = 0 }, bad, "paper width is zero or negative");
    try page.refused(method, .{ .paperHeight = -1 }, bad, "paper height is zero or negative");
    try page.refused(method, .{ .marginTop = -1 }, bad, "top margin is negative");
    try page.refused(method, .{ .marginLeft = 4.5, .marginRight = 4.5 }, bad, "invalid print parameters: content area is empty");
    try page.refused(method, .{ .scale = 3 }, bad, "scale is outside of [0.1 - 2] range");
    try page.refused(method, .{ .pageRanges = "5-2" }, -32000, "Page range is invalid (start > end)");
    try page.refused(method, .{ .pageRanges = "x" }, -32000, "Page range syntax error");
    try page.refused(method, .{ .pageRanges = "99" }, -32000, "Page range exceeds page count");
    try page.refused(method, .{ .paperWidth = 1000 }, -32000, "Printing failed");
}
