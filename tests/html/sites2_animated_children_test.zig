//! An animation of a property that nothing inherits has the animated element alone styled again for each of its frames (GitHub #2272).
//!
//! What is below an element is styled again where its style comes out as another for its children. One with an effect of an animation was always another one: in
//! a recorded news page 194 styles of elements whose `opacity` or `transform` moved had 3,647 below them made again between two changes, 3,638 of which came
//! out as they were. What is counted is the styles that are made.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn stylesMade(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx);
}

const page_of_boxes =
    \\document.head.innerHTML = `<style>
    \\  @property --own { syntax: '<number>'; inherits: false; initial-value: 0 } @property --theirs { syntax: '<number>'; inherits: true; initial-value: 0 }
    \\  @keyframes fade { from { opacity: 0; transform: translateX(0px); --own: 0 } to { opacity: 1; transform: translateX(100px); --own: 100 } }
    \\  @keyframes tint { from { color: rgb(0, 0, 0) } to { color: rgb(100, 0, 0) } } @keyframes count { from { --theirs: 0 } to { --theirs: 100 } }
    \\  @keyframes show { from { display: block } to { display: flex } }
    \\  .fade { animation: fade 100s linear paused } .tint { animation: tint 100s linear paused } .count { animation: count 100s linear paused } .show { animation: show 100s linear paused }
    \\  .moves { transition: opacity 100s linear, color 100s linear } .eases { transition: color 100s linear, opacity 100s linear } .pale { opacity: 0.5 } .red { color: rgb(200, 0, 0) }
    \\  .takes { opacity: inherit } .counted { z-index: calc(var(--theirs)) } i { display: inline }
    \\</style>`;
    \\document.body.innerHTML = '<div id=box><section>' + '<p>x</p>'.repeat(300) + '</section><p id=takes>x</p><p id=counted class=counted>x</p><i id=item>x</i></div>';
    \\globalThis.box = document.querySelector('#box'); globalThis.last = box.querySelector('section').lastChild; globalThis.all = [...document.querySelectorAll('*')];
    \\globalThis.read = () => { for (const e of all) getComputedStyle(e).color; document.body.offsetHeight; };
    \\globalThis.at = (time) => { for (const a of box.getAnimations()) a.currentTime = time; };
    \\globalThis.is = (what, want) => { if (String(what) !== String(want)) throw new Error(what + ', not ' + want); };
    \\read();
;

const Step = struct { what: []const u8, script: []const u8, most: ?u64 = null, least: u64 = 0, check: []const u8 };

const steps = [_]Step{
    .{ .what = "an animation of opacity and transform begins", .most = 4, .script = "box.className = 'fade'; at(0)", .check = "is(getComputedStyle(box).opacity, 0)" },
    .{ .what = "its next frame", .most = 2, .script = "at(10000)", .check = "is(getComputedStyle(box).opacity, 0.1); is(getComputedStyle(box).transform, 'matrix(1, 0, 0, 1, 10, 0)')" },
    .{ .what = "one more", .most = 2, .script = "at(20000)", .check = "is(getComputedStyle(box).opacity, 0.2); is(getComputedStyle(box).getPropertyValue('--own'), 20)" },
    .{ .what = "its end", .most = 4, .script = "box.className = ''", .check = "is(getComputedStyle(box).opacity, 1)" },
    // A child that says `inherit` has each frame.
    .{ .what = "a child that takes the opacity", .script = "takes.className = 'takes'; box.className = 'fade'; at(10000)", .check = "is(getComputedStyle(takes).opacity, 0.1)" },
    .{ .what = "its next frame", .script = "at(20000)", .check = "is(getComputedStyle(takes).opacity, 0.2)" },
    .{ .what = "its end", .script = "box.className = ''", .check = "is(getComputedStyle(takes).opacity, 1); takes.className = ''" },
    // What is inherited is every element's.
    .{ .what = "a color", .least = 300, .script = "box.className = 'tint'; at(10000)", .check = "is(getComputedStyle(last).color, 'rgb(10, 0, 0)')" },
    .{ .what = "its next frame", .least = 300, .script = "at(20000)", .check = "is(getComputedStyle(last).color, 'rgb(20, 0, 0)')" },
    .{ .what = "a custom property that is inherited", .script = "box.className = 'count'; at(10000)", .check = "is(getComputedStyle(last).color, 'rgb(0, 0, 0)'); is(getComputedStyle(counted).zIndex, 10)" },
    .{ .what = "its next frame", .script = "at(20000)", .check = "is(getComputedStyle(counted).zIndex, 20)" },
    .{ .what = "a display that makes blocks of the children", .script = "box.className = 'show'; at(0)", .check = "is(getComputedStyle(item).display, 'inline')" },
    .{ .what = "its other half", .script = "at(60000)", .check = "is(getComputedStyle(item).display, 'block')" },
    .{ .what = "its end", .script = "box.className = ''", .check = "is(getComputedStyle(item).display, 'inline')" },
    // An element with a transition below one that is animated: a frame above begins none, and what its own rules say does (CSS Transitions 1, 3).
    .{ .what = "a color above an element with a transition", .script = "box.className = 'tint'; at(0); read(); counted.className = 'counted eases'; read(); at(30000)", .check = "is(counted.getAnimations().length, 0); is(getComputedStyle(counted).color, 'rgb(30, 0, 0)')" },
    .{ .what = "its next frame", .script = "at(40000)", .check = "is(counted.getAnimations().length, 0); is(getComputedStyle(counted).color, 'rgb(40, 0, 0)')" },
    .{ .what = "an opacity above it", .script = "box.className = 'fade'; at(10000); read(); counted.className = 'counted eases'", .check = "is(counted.getAnimations().filter((a) => a.transitionProperty === 'opacity').length, 0)" },
    .{ .what = "its own begins between two frames", .most = 4, .script = "counted.className = 'counted eases pale'; read(); at(20000)", .check = "is(counted.getAnimations().filter((a) => a.transitionProperty === 'opacity').length, 1); is(getComputedStyle(counted).opacity, 1); is(getComputedStyle(box).opacity, 0.2)" },
    .{ .what = "its end", .script = "box.className = ''; counted.className = 'counted'; read(); for (const a of document.getAnimations()) a.cancel()", .check = "is(getComputedStyle(counted).opacity, 1); is(getComputedStyle(counted).color, 'rgb(0, 0, 0)')" },
    // Transitions: one of what nothing inherits, and one beside it of what everything does.
    .{ .what = "transitions are declared", .script = "box.className = 'moves'", .check = "is(document.getAnimations().length, 0)" },
    .{ .what = "a transition of opacity begins", .most = 4, .script = "box.className = 'moves pale'", .check = "is(box.getAnimations().length, 1); is(getComputedStyle(box).opacity, 1)" },
    .{ .what = "its middle", .most = 2, .script = "at(50000)", .check = "is(getComputedStyle(box).opacity, 0.75)" },
    .{ .what = "a color that changes beside it", .least = 300, .script = "box.className = 'moves pale red'", .check = "is(box.getAnimations().length, 2); is(getComputedStyle(last).color, 'rgb(0, 0, 0)')" },
    .{ .what = "the middle of both", .script = "for (const a of document.getAnimations()) a.currentTime = 50000", .check = "is(getComputedStyle(box).color, 'rgb(100, 0, 0)'); is(getComputedStyle(last).color, 'rgb(100, 0, 0)')" },
    .{ .what = "their end", .script = "for (const a of document.getAnimations()) a.finish()", .check = "is(getComputedStyle(last).color, 'rgb(200, 0, 0)'); is(getComputedStyle(box).opacity, 0.5)" },
};

fn framesOfOne() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_boxes);
    var failed: usize = 0;
    for (steps) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before = try stylesMade(page);
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "{{ {s}; }} read();", .{step.script}));
        const made = try stylesMade(page) - before - 1;
        try page.run(try std.fmt.bufPrint(&buffer, "{{ {s}; }}", .{step.check}));
        if (made <= step.most orelse made and made >= step.least) continue;
        failed += 1;
        std.debug.print("{s}: {d} styles, of {d} at most and {d} at least\n", .{ step.what, made, step.most orelse made, step.least });
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

/// A rule for the elements in one with a style asks for a value that nothing inherits.
fn askedByAQuery() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = `<style>@property --own { syntax: '<number>'; inherits: false; initial-value: 0 } @keyframes own { from { --own: 0 } to { --own: 100 } } #box { animation: own 100s linear paused } @container style(--own: 20) { p { z-index: 7 } }</style>`; " ++
        "document.body.innerHTML = '<div id=box><p>x</p></div>'; const box = document.querySelector('#box'), p = box.firstChild, at = (time) => { box.getAnimations()[0].currentTime = time; return getComputedStyle(p).zIndex; }; " ++
        "const said = [at(0), at(10000), at(20000), at(30000)].join(); if (said !== 'auto,auto,7,auto') throw new Error(said);");
}

test "a frame of an animation reaches the elements whose @container query asks for its value" {
    try helpers.onFreshThread(askedByAQuery);
}

test "the frames of an animation that nothing inherits style no element below the animated one" {
    try helpers.onFreshThread(framesOfOne);
}
