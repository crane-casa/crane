//! A page with a `:has()` in a boundary of an `@scope` has an element that comes or goes style itself, and not every element of the page (GitHub #2271).
//!
//! `@scope ([data-mode=dark]:has(.visual)) { }` once in the sheets of a page had each change of its tree taken for one of all its styles: a script or a `<meta>` that
//! came into the head of a recorded page of a note-taking service had 2,144 styles made again, five times until shortly after its load event. What is counted is
//! the styles that are made. (That each change reaches what it has to: sites2_has_anchors_test.zig, whose random pages have such scopes too.)
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn stylesMade(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx);
}

const Step = struct { what: []const u8, most: u64, script: []const u8, check: []const u8 };

const steps = [_]Step{
    .{ .what = "something comes into the head", .most = 4, .script = "document.head.append(document.createElement('meta'))", .check = "color('#in p') === red && color('#out p') !== red" },
    .{ .what = "an element comes that no argument names", .most = 6, .script = "q('#in').append(document.createElement('u'))", .check = "color('#in p') === red" },
    .{ .what = "a scope ends to be one", .most = 40, .script = "q('.visual').remove()", .check = "color('#in p') !== red" },
    .{ .what = "and is one again", .most = 40, .script = "{ const i = document.createElement('i'); i.className = 'visual'; q('#in').append(i); }", .check = "color('#in p') === red" },
    .{ .what = "another begins", .most = 40, .script = "q('#out i').className = 'visual'", .check = "color('#out p') === red && color('main p') !== red" },
    .{ .what = "a limit begins", .most = 40, .script = "q('#out section').append(document.createElement('hr'))", .check = "color('#out p') !== red" },
};

fn itsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>@scope (div:has(.visual)) to (section:has(> hr)) { p { color: rgb(200, 0, 0) } }</style>'; globalThis.q = (s) => document.querySelector(s); globalThis.color = (s) => getComputedStyle(q(s)).color; globalThis.red = 'rgb(200, 0, 0)'; " ++
        "document.body.innerHTML = '<div id=in><i class=visual></i><section>' + '<p>x</p>'.repeat(10) + '</section></div><div id=out><i></i><section>' + '<p>x</p>'.repeat(10) + '</section></div><main>' + '<p>x</p>'.repeat(400) + '</main>'; " ++
        "globalThis.readAll = () => { for (const e of document.querySelectorAll('*')) getComputedStyle(e).color; document.body.offsetHeight; }; readAll();");
    var failed: usize = 0;
    for (steps) |step| {
        const before = try stylesMade(page);
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "{s}; readAll();", .{step.script}));
        const made = try stylesMade(page) - before - 1;
        try page.run(try std.fmt.bufPrint(&buffer, "if (!({s})) throw new Error('{s}: another style');", .{ step.check, step.what }));
        if (made <= step.most) continue;
        failed += 1;
        std.debug.print("{s}: {d} styles of 430 elements, of at most {d}\n", .{ step.what, made, step.most });
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

test "a change of the tree of a page with a :has() in a boundary of a scope has the elements of that scope alone styled again" {
    try helpers.onFreshThread(itsOwn);
}
