//! What the user agent's own style sheet declares important stands before a transition (GitHub #1775). A script can take a transition that runs and give it keyframes
//! of any other property; nothing that the browser itself relies on may change by that: a hidden input stays hidden.
//!
//! "Transitions less important in cascade than UA !important rules, still more important than user !important rules" (the CSS Working Group's resolution,
//! w3c/csswg-drafts#14697, for every level of CSS Cascading; the drafts have the older order still). Chrome 160 and Firefox 162 and WebKit 27.2 were asked for each row
//! on Linux on December 26, 2026, and have it; of `overlay` Chrome alone, which is the only one that has the property, and has one row otherwise (below).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

/// The element `a`, whose colour is in a transition; what is done then; the keyframes that the transition is given, and the property that is asked: at once, and after
/// a rendering.
const Row = struct { []const u8, []const u8, []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "<input id=a>", "a.type = 'hidden'", "{ display: 'inline-block' }", "display", "none" },
    .{ "<marquee id=a>x</marquee>", "", "{ overflow: 'visible' }", "overflow", "hidden" },
    // Nobody but the user agent says what is on top. (Chrome 160 takes what is there off the top, with `none`.)
    .{ "<div id=a>x</div>", "", "{ overlay: 'auto' }", "overlay", "none" },
    .{ "<div id=a popover style='display: block'>x</div>", "a.showPopover()", "{ overlay: 'none' }", "overlay", "auto" },
    // The page's own important declarations are below a transition as before: a change of one of them would show nothing of its transition otherwise.
    .{ "<div id=a style='width: 10px !important'>x</div>", "", "{ width: '50px' }", "width", "50px" },
    // ... and so is what the user agent says without that word.
    .{ "<div id=a>x</div>", "", "{ display: 'inline-block' }", "display", "inline-block" },
};

fn keepsItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.current_context.?.realm orelse return error.NoRealm;
    var wrong: usize = 0;
    for (rows) |row| {
        const markup, const then, const frame, const property, const expected = row;
        var buffer: [1024]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer,
            \\document.body.innerHTML = `{s}`; globalThis.a = document.getElementById('a'); a.style.transition = 'color 100s'; a.style.color = 'red'; getComputedStyle(a).color;
            \\a.style.color = 'green'; globalThis.t = a.getAnimations()[0]; t.effect.setKeyframes([{s}, {s}]); {s};
            \\globalThis.had = [getComputedStyle(a).{s}];
            \\requestAnimationFrame(() => requestAnimationFrame(() => had.push(getComputedStyle(a).{s})));
        , .{ markup, frame, frame, then, property, property }));
        // (A transition of 100 seconds runs, so the page is not idle before its end.)
        try loop_settle.waitForAnswer(page.browser, realm, "String(had.length)", "2");
        const got = try page.evaluate("had.join(', ')");
        defer testing.allocator.free(got);
        const wanted = try std.fmt.bufPrint(&buffer, "{s}, {s}", .{ expected, expected });
        if (std.mem.eql(u8, got, wanted)) continue;
        wrong += 1;
        std.debug.print("{s}, {s}: {s}, and not {s}\n", .{ markup, property, got, wanted });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "an important declaration of the user agent's own style sheet stands before a transition's (GitHub #1775)" {
    try helpers.onFreshThread(keepsItsOwn);
}

/// A popover that closes stays on top for as long as its `overlay` is in a transition (CSS Position 4 3.4), as in Chrome 160.
fn closingPopover() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>#p { transition: overlay 100s allow-discrete, display 100s allow-discrete }</style><div id=p popover>x</div>';
        \\globalThis.p = document.getElementById('p'); p.showPopover(); getComputedStyle(p).overlay;
    );
    try page.settle();
    try page.run("p.hidePopover();");
    const got = try page.evaluate("[getComputedStyle(p).overlay, getComputedStyle(p).display, p.getAnimations().length].join(' ')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("auto block 2", got);
}

test "a transition of overlay itself keeps a closing popover on top (GitHub #1775)" {
    try helpers.onFreshThread(closingPopover);
}

/// ... and one that opens is not on top before its `overlay` says so, though the user agent's important declaration has it there from the beginning (CSS Position 4 3.4:
/// "authors do have the ability to affect when overlay changes its value, by setting a transition on the property"). That goes for the element whose transition it is, and
/// for the keyframes that it was made with. Of each moment: the popover's `overlay`, another element's, and how many transitions there are; at once and after a rendering.
const its_own = [_][3][]const u8{
    .{ "opening", "p.showPopover()", "none none 1, none none 1" },
    .{ "opened", "t().finish()", "auto none 0, auto none 0" },
    .{ "closing", "p.hidePopover()", "auto none 1, auto none 1" },
    .{ "given another element", "t().effect.target = o", "none none 0, none none 0" },
    .{ "closing again", "p.style.transition = 'none'; say(); p.style.transition = ''; p.showPopover(); t().finish(); p.hidePopover()", "auto none 1, auto none 1" },
    .{ "given other keyframes", "t().effect.setKeyframes([{ overlay: 'none' }, { overlay: 'none' }])", "none none 1, none none 1" },
};

fn itsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.current_context.?.realm orelse return error.NoRealm;
    try page.run(
        \\document.body.innerHTML = '<style>#p { display: block; transition: overlay 100s step-end allow-discrete }</style><div id=p popover>x</div><div id=o style="position: absolute">o</div>';
        \\globalThis.p = document.getElementById('p'); globalThis.o = document.getElementById('o'); globalThis.t = () => p.getAnimations()[0];
        \\globalThis.say = () => getComputedStyle(p).overlay + ' ' + getComputedStyle(o).overlay + ' ' + p.getAnimations().length; say();
    );
    var wrong: usize = 0;
    for (its_own) |row| {
        const moment, const does, const expected = row;
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "{s}; globalThis.had = [say()]; requestAnimationFrame(() => requestAnimationFrame(() => had.push(say())));", .{does}));
        try loop_settle.waitForAnswer(page.browser, realm, "String(had.length)", "2");
        const got = try page.evaluate("had.join(', ')");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, expected)) continue;
        wrong += 1;
        std.debug.print("{s}: {s}, and not {s}\n", .{ moment, got, expected });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a transition of overlay itself says when a popover is on top, as it opens and as it closes, and only for its own element (GitHub #1775)" {
    try helpers.onFreshThread(itsOwn);
}
