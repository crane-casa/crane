//! What a turn of the wheel scrolls (UI Events 3.5.4.3: a wheel's default action; CSSOM View 13; CSS Overscroll Behavior 1; GitHub
//! #989): the page under the pointer, a frame's before the one around it. The values are Chrome 160's.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn elementOf(document: *runtime.Instance, id: []const u8) !*runtime.Instance {
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

const Page = struct {
    page: helpers.Page,

    fn open(source: []const u8) !Page {
        const self: Page = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(source);
        return self;
    }

    fn document(self: Page) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    /// The document of `#f`'s page.
    fn inner(self: Page) !*runtime.Instance {
        return (try interfaces.HTMLIFrameElement.get_contentDocument(try elementOf(try self.document(), "f"))) orelse error.NoFrameDocument;
    }

    fn turn(self: Page, target: *runtime.Instance, x: f64, y: f64, modifiers: user_input.Modifiers) void {
        _ = self;
        var pointer: user_input.Pointer = .{};
        _ = user_input.wheel(&pointer, target, .{ .x = x, .y = y }, modifiers);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// A page of 3,000 by 5,016 px in a viewport of 1,024 by 768.
const tall = "document.body.style.margin = 0; document.body.innerHTML = `<div id=t style='width:3000px;height:5000px'><p id=c>c</p></div>`;";
const where = "scrollX + ' ' + scrollY";

fn pageScrolls() !void {
    const p = try Page.open(tall ++
        \\ globalThis.seen = []; for (const type of ['scroll', 'scrollend']) document.addEventListener(type, e => seen.push(type));
        \\ addEventListener('wheel', e => seen.push('wheel ' + scrollY));
    );
    defer p.page.close();
    const c = try elementOf(try p.document(), "c");
    p.turn(c, 0, 30, .{});
    p.turn(c, 5, 0, .{});
    // The event comes before what it does.
    try p.expect(where ++ " + ' ' + seen.splice(0).join()", "5 30 wheel 0,wheel 30");
    try p.page.settle();
    try p.expect("seen.splice(0).join()", "scroll,scrollend");
    p.turn(c, 0, -100, .{});
    try p.expect(where, "5 0");
    // To the page's end, and no further.
    p.turn(c, 9000, 9000, .{});
    try p.expect(where, "1976 4248");
    // A turn with Control held is one as any other: a zoom is the window's, not the page's.
    p.turn(c, 0, -30, .{ .ctrl = true });
    try p.expect(where, "1976 4218");
}

test "the wheel scrolls the page under the pointer by its deltas, up to its end" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pageScrolls);
}

fn cancelled() !void {
    const p = try Page.open(tall ++
        \\ globalThis.stop = e => e.preventDefault(); c.addEventListener('wheel', stop);
    );
    defer p.page.close();
    const c = try elementOf(try p.document(), "c");
    p.turn(c, 0, 30, .{});
    try p.expect(where, "0 0");
    try p.page.run("c.removeEventListener('wheel', stop); c.addEventListener('wheel', stop, { passive: true }); addEventListener('wheel', stop); document.addEventListener('wheel', stop); document.body.addEventListener('wheel', stop);");
    // A passive one cannot cancel it, as one of the window, the document or the body is where it does not say.
    p.turn(c, 0, 30, .{});
    try p.expect(where, "0 30");
    // A page that lets no one scroll it scrolls by script alone.
    try p.page.run("document.body.style.overflowY = 'hidden'");
    p.turn(c, 20, 30, .{});
    try p.expect(where, "20 30");
    try p.page.run("document.documentElement.style.overflow = 'clip'; document.body.style.overflow = ''");
    p.turn(c, 20, 30, .{});
    try p.expect(where, "20 30");
}

test "a wheel that is cancelled scrolls nothing, nor one over a page that is not to be scrolled" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(cancelled);
}

fn frames() !void {
    const p = try Page.open(tall ++
        \\ document.body.insertAdjacentHTML('afterbegin', '<iframe id=f style="width:200px;height:100px;border:0;display:block"></iframe>');
        \\ globalThis.root = f.contentDocument.documentElement; f.contentDocument.body.innerHTML = '<div id=in style="height:300px"></div>'; f.contentDocument.body.style.margin = 0;
        \\ globalThis.both = () => [f.contentWindow.scrollX, f.contentWindow.scrollY, scrollX, scrollY].join(' ');
    );
    defer p.page.close();
    const in = try elementOf(try p.inner(), "in");
    p.turn(in, 0, 30, .{});
    try p.expect("both()", "0 30 0 0");
    // What is left of a turn at the frame page's end is its own: a turn goes to one page.
    p.turn(in, 0, 500, .{});
    try p.expect("both()", "0 200 0 0");
    p.turn(in, 0, 40, .{});
    try p.expect("both()", "0 200 0 40");
    // Across, the frame's page has nowhere to go.
    p.turn(in, 7, 0, .{});
    try p.expect("both()", "0 200 7 40");
    // It keeps what it cannot use where it says so of either axis of the turn.
    try p.page.run("root.style.overscrollBehaviorY = 'contain'");
    p.turn(in, 7, 40, .{});
    try p.expect("both()", "0 200 7 40");
    p.turn(in, 7, 0, .{});
    try p.expect("both()", "0 200 14 40");
    p.turn(in, 0, -500, .{});
    try p.expect("both()", "0 0 14 40");
}

test "at a frame's end the wheel scrolls the page around it, as overscroll-behavior lets it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(frames);
}
