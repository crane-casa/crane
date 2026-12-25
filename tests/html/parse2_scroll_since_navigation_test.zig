//! A transition that the page takes over (`intercept()`) ends with the scroll position of the entry that was gone back to (HTML 7.2.6.10.4
//! "process scroll behavior", 7.4.6.5 "restore scroll position data"), unless the user, or the page itself, has gone somewhere since it began.
const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const user_input = @import("html").user_input;
const helpers = @import("edges_node_holders_helpers.zig");

const markup =
    \\<!doctype html><link rel=icon href=data:,><style>body, p { margin: 0 } div { height: 2000px }</style><div id=first></div><p id=frag>x</p><div></div><button id=last>x</button><div></div>
;

/// `back(f)`: 100 px down the page, on to #frag, which is 2,000 px down, and back again; `f` is what the page does meanwhile.
const script =
    \\let handler;
    \\navigation.onnavigate = e => { if (e.navigationType === 'traverse' && handler) e.intercept({ handler: () => handler(e) }); };
    \\globalThis.ended = []; globalThis.failed = '';
    \\globalThis.back = async f => {
    \\  scrollTo(0, 100);
    \\  await navigation.navigate('#frag').finished;
    \\  handler = f;
    \\  await navigation.back().finished;
    \\  ended.push(scrollY);
    \\};
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    const context = page.browser.current_context orelse return error.NoPage;
    try context.loadHTML(markup, .{ .base_url = "http://example.test/page" });
    try page.settle();
    try page.run(script);
    return page;
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

fn byThePage() !void {
    const page = try open();
    defer page.close();
    try page.run(
        \\(async () => {
        \\  await back(async () => {});
        \\  // It scrolled: that is where it wants to be.
        \\  await back(async () => scrollTo(0, 50));
        \\  await back(async () => { document.documentElement.scrollTop = 60; });
        \\  await back(async () => scrollBy(0, -10));
        \\  await back(async () => first.scrollIntoView());
        \\  // What the focus or the size of the page moves is no such wish.
        \\  await back(async () => last.focus());
        \\  await back(async () => { document.body.style.display = 'none'; const gone = document.documentElement.scrollHeight + ' ' + scrollY; document.body.style.display = ''; if (!gone.endsWith(' 0')) failed += gone; });
        \\  // scroll() asks for the place of the entry, whatever the page did before; what it does after that stays.
        \\  await back(async e => { scrollTo(0, 50); e.scroll(); });
        \\  await back(async e => { e.scroll(); scrollTo(0, 50); });
        \\  // One that nobody takes over, and a page that goes on as soon as it is there: the entry that it left has no say any more.
        \\  const turn = () => new Promise(go => setTimeout(go));
        \\  await back(null); await turn(); ended.push(scrollY);
        \\  await back(null); await navigation.navigate('#frag').finished; await turn(); ended.push(scrollY);
        \\})().catch(e => failed = String(e));
    );
    try page.settle();
    // (Such a one is settled before the page is put back.)
    try expect(page, "ended.join() + failed", "100,50,60,1990,0,100,100,100,50,2000,100,2000,2000");
}

test "a page that scrolled while it went back stays where it scrolled to" {
    try helpers.onFreshThread(byThePage);
}

fn byTheUser() !void {
    const page = try open();
    defer page.close();
    const context = page.browser.current_context orelse return error.NoPage;
    for ([_][]const u8{ "", "e.scroll()" }) |last| {
        const source = try std.fmt.allocPrint(testing.allocator, "back(e => new Promise(go => globalThis.go = () => {{ {s}; go(); }})).catch(e => failed = String(e));", .{last});
        defer testing.allocator.free(source);
        try page.run(source);
        try page.settle();
        const document = context.document_instance orelse return error.NoDocument;
        const over = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("frag"))) orelse return error.NoElement;
        var pointer: user_input.Pointer = .{};
        _ = user_input.wheel(&pointer, over, .{ .x = 0, .y = 30 }, .{});
        try page.settle();
        try page.run("go()");
        try page.settle();
    }
    // The next one begins anew.
    try page.run("back(async () => {}).catch(e => failed = String(e));");
    try page.settle();
    try expect(page, "ended.join() + failed", "2030,2030,100");
}

test "a page that its user scrolled while it went back is where the user left it" {
    try helpers.onFreshThread(byTheUser);
}
