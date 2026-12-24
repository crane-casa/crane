//! A frame's Window hears that its viewport changed when the page around it gives the frame another size, with nothing else asking
//! for an animation frame (GitHub #974).
//!
//! HTML 8.1.7.3 "update the rendering" runs the resize steps for each document (step 8: "if doc's viewport has had its width or
//! height changed ... since the last time these steps were run, fire an event named resize at the Window object associated with
//! doc") and evaluates its media queries (step 10). A frame's viewport is a box of the page, so a change of the page's layout
//! needs an update when somebody in the frame listens for that. Chrome 160 and Firefox 162 send one `resize`, one `change` and one
//! `transitionend` for each case here; Crane sent them with the next frame that something else asked for.
//!
//! No page here calls requestAnimationFrame(), and none reads a box after its change.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

/// How many times the rendering of `page`'s tab was updated.
fn updates(page: Page) !u64 {
    const clocks = page.browser.event_loop.?.frame_clocks.items;
    try testing.expectEqual(@as(usize, 1), clocks.len);
    return clocks[0].frame_number;
}

const markup =
    \\document.body.innerHTML = '<style>iframe { border: 0; width: 200px; height: 100px } .wide { width: 300px !important }</style><div id=around><iframe id=frame></iframe></div><p id=text>x</p>';
    \\globalThis.own = frame.contentWindow;
    \\frame.contentDocument.body.innerHTML = '<p>in the frame</p>';
    \\globalThis.heard = [];
;

/// What gives the frame another size, and the width it then has.
const changes = [_]struct { []const u8, []const u8 }{
    .{ "frame.style.width = '300px'", "300" },
    .{ "frame.removeAttribute('style')", "200" },
    .{ "frame.className = 'wide'", "300" },
    .{ "frame.className = ''", "200" },
    .{ "document.styleSheets[0].cssRules[0].style.width = '260px'", "260" },
    .{ "document.styleSheets[0].cssRules[0].style.width = '50%'; around.style.width = '640px'", "320" },
    .{ "around.style.width = '480px'", "240" },
};

fn resizes(comptime listen: []const u8) !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ listen);
    try page.settle();
    try expect(page, "heard.join()", "");
    inline for (changes) |change| {
        try page.run("heard.length = 0; setTimeout(() => { " ++ change[0] ++ "; }, 0);");
        try page.settle();
        errdefer std.debug.print("after: {s}\n", .{change[0]});
        try expect(page, "heard.join()", change[1]);
    }
    // A change that leaves the frame its size is told to nobody.
    try page.run("heard.length = 0; setTimeout(() => { text.textContent = 'another'; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "");
}

fn byAListener() !void {
    try resizes("own.addEventListener('resize', () => heard.push(own.innerWidth));");
}

fn byAHandler() !void {
    try resizes("own.onresize = () => heard.push(own.innerWidth);");
}

test "parse2 frame viewport: a frame's window hears resize when the page changes the frame's size" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(byAListener);
    try helpers.onFreshThread(byAHandler);
}

fn byAMediaQueryList() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++
        \\globalThis.lists = [own.matchMedia('(min-width: 250px)'), own.matchMedia('(min-width: 250px)')];
        \\lists[0].addEventListener('change', (e) => heard.push('listener ' + e.matches));
        \\lists[1].onchange = (e) => heard.push('handler ' + e.matches);
    );
    try page.settle();
    try page.run("setTimeout(() => { frame.className = 'wide'; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "listener true,handler true");
    try page.run("heard.length = 0; setTimeout(() => { frame.className = ''; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "listener false,handler false");
    // Two hundred and sixty is on the same side of the query as three hundred.
    try page.run("frame.className = 'wide';");
    try page.settle();
    try page.run("heard.length = 0; setTimeout(() => { frame.style.setProperty('width', '260px', 'important'); }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "");
}

test "parse2 frame viewport: a frame's media query lists report the change" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(byAMediaQueryList);
}

fn byATransition() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++
        \\{ const its = frame.contentDocument;
        \\  its.head.innerHTML = '<style>p { transition: margin-left 1ms; margin-left: 0px } @media (min-width: 250px) { p { margin-left: 9px } }</style>';
        \\  its.addEventListener('transitionend', (e) => heard.push(e.propertyName));
        \\  own.getComputedStyle(its.querySelector('p')).marginLeft; }
    );
    try page.settle();
    try page.run("setTimeout(() => { frame.className = 'wide'; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "margin-left");
}

test "parse2 frame viewport: a transition that a media rule of the frame starts runs" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(byATransition);
}

fn inAFrameOfAFrame() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++
        \\frame.contentDocument.body.innerHTML = '<iframe id=inner style="border: 0; width: 50%; height: 50px"></iframe>';
        \\frame.contentDocument.body.style.margin = '0px';
        \\globalThis.innermost = frame.contentDocument.getElementById('inner').contentWindow;
        \\innermost.addEventListener('resize', () => heard.push(innermost.innerWidth));
    );
    try page.settle();
    try page.run("setTimeout(() => { frame.className = 'wide'; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "150");
}

test "parse2 frame viewport: so does the window of a frame in the frame" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(inAFrameOfAFrame);
}

fn nobodyListens() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ "own.addEventListener('message', () => heard.push('message')); addEventListener('resize', () => heard.push('of the page'));");
    try page.settle();
    const before = try updates(page);
    inline for (changes) |change| {
        try page.run("setTimeout(() => { " ++ change[0] ++ "; }, 0);");
        try page.settle();
    }
    try testing.expectEqual(before, try updates(page));
    // Nor when the one who did is gone.
    try page.run("globalThis.once = () => heard.push('once'); own.addEventListener('resize', once); own.removeEventListener('resize', once);");
    try page.settle();
    const after = try updates(page);
    inline for (changes[0..2]) |change| {
        try page.run("setTimeout(() => { " ++ change[0] ++ "; }, 0);");
        try page.settle();
    }
    try testing.expectEqual(after, try updates(page));
    try expect(page, "heard.join()", "");
}

test "parse2 frame viewport: a page whose frame listens for nothing of it gets no update for the frame's size" {
    try helpers.onFreshThread(nobodyListens);
}
