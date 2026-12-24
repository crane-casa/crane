//! A finger that moves over the page scrolls it (GitHub #1028): the touches of a client that
//! drives a phone's page, Input.dispatchTouchEvent. What the page hears and how far it goes is
//! Chrome 160's, asked with the same commands (wpt-results/lanes/str652/720-evidence/
//! touchpan.txt to touchpan5.txt), but where a test says that it is not.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{
    .{
        "/swipe",
        \\<!doctype html><title>swipe</title>
        \\<style>
        \\* { margin: 0 } div { height: 100px } #tall { height: 4000px; width: 3000px }
        \\.s { width: 200px; height: 100px; overflow: auto; position: absolute; left: 300px } .s > p { height: 500px; width: 200px }
        \\#none { touch-action: none } #x { touch-action: pan-x } #y, #up { touch-action: pan-y } #under { touch-action: pan-x; height: 100px }
        \\</style>
        \\<div id=a>plain</div><div id=none>none</div><div id=x>x</div><div id=y>y</div><div id=up><p id=under>both</p></div>
        \\<div id=list class=s style="top: 0"><p>list</p></div>
        \\<div id=keeps class=s style="top: 120px; overscroll-behavior: contain"><p>keeps</p></div>
        \\<div id=hidden class=s style="top: 240px; overflow: hidden"><p>hidden</p></div><div id=tall></div>
        \\<script>
        \\said = [];
        \\for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'lostpointercapture', 'pointerout', 'touchstart', 'touchmove', 'touchend', 'click'])
        \\  addEventListener(type, e => said.push(type + (e.changedTouches ? ' ' + e.changedTouches[0].clientX + ',' + e.changedTouches[0].clientY + (e.cancelable ? '' : ' at last') : type === 'pointermove' ? ' ' + e.clientX + ',' + e.clientY : '')), { capture: true, passive: false });
        \\heard = () => said.splice(0).join('; ');
        \\at = () => Math.round(scrollX) + ',' + Math.round(scrollY) + [list, keeps, hidden].map(e => e.scrollTop ? ' ' + e.id + ' ' + Math.round(e.scrollTop) : '').join('');
        \\</script>
        ,
        "",
    },
    .{ "/framed", "<!doctype html><title>framed</title><style>* { margin: 0 }</style><iframe src=/inner style='width: 200px; height: 300px; border: 0'></iframe><div style='height: 3000px'></div>", "" },
    .{ "/inner", "<!doctype html><style>* { margin: 0 }</style><p style='height: 900px'>in", "" },
};

const Point = [2]i32;

fn touch(f: *Fixture, what: []const u8, points: []const Point) !void {
    const arena = f.arena_state.allocator();
    var list: std.ArrayList(u8) = .empty;
    for (points, 0..) |point, i| try list.print(arena, "{s}{{\"x\":{d},\"y\":{d},\"id\":{d}}}", .{ if (i == 0) "" else ",", point[0], point[1], i });
    _ = try f.call("Input.dispatchTouchEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"{s}\",\"touchPoints\":[{s}]}}", .{ what, list.items }));
}

/// A page of its own, `before` run in it: a finger goes down at the first of `points` and over the
/// others. Where the page is at each, and with `heard` what it heard until the finger has lifted.
const Swipe = struct { before: []const u8 = "0", points: []const Point, at: []const []const u8, heard: ?[]const u8 = null };

fn follow(f: *Fixture, swipe: Swipe) !void {
    errdefer std.debug.print("{s} over {any}\n", .{ swipe.before, swipe.points });
    try f.navigate("/swipe");
    _ = try f.evaluate(swipe.before);
    try touch(f, "touchStart", swipe.points[0..1]);
    for (swipe.points[1..], swipe.at) |point, at| {
        try touch(f, "touchMove", &.{point});
        try testing.expectEqualStrings(at, try f.evaluate("at()"));
    }
    try touch(f, "touchEnd", &.{});
    if (swipe.heard) |heard| try testing.expectEqualStrings(heard, try f.evaluate("heard()"));
    // Nothing goes on by itself; Chrome's page does where the finger lifts at speed.
    try testing.expectEqualStrings(swipe.at[swipe.at.len - 1], try f.evaluate("at()"));
}

fn followAll(swipes: []const Swipe) !void {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    for (swipes) |swipe| try follow(&f, swipe);
}

const taken = "pointercancel; lostpointercapture; pointerout; ";

test "a finger scrolls the page by its way, less the slop, and the pointer's events end where that begins" {
    try followAll(&.{
        .{
            .points = &.{ .{ 50, 50 }, .{ 50, 45 }, .{ 50, 35 }, .{ 50, 34 }, .{ 50, 24 } },
            .at = &.{ "0,0", "0,0", "0,1", "0,11" },
            .heard = "pointerdown; touchstart 50,50; pointermove 50,45; pointermove 50,35; pointermove 50,34; touchmove 50,34; " ++ taken ++ "touchmove 50,24 at last; touchend 50,24 at last",
        },
        .{ .points = &.{ .{ 50, 50 }, .{ 50, -50 } }, .at = &.{"0,85"} },
        .{ .points = &.{ .{ 250, 50 }, .{ 220, 50 }, .{ 190, 50 } }, .at = &.{ "15,0", "45,0" } },
        // Back at the top it holds the page still.
        .{ .points = &.{ .{ 50, 50 }, .{ 50, 80 }, .{ 50, 110 }, .{ 50, 60 }, .{ 50, 10 } }, .at = &.{ "0,0", "0,0", "0,50", "0,100" } },
        .{ .before = "document.documentElement.style.overflow = 'hidden'", .points = &.{ .{ 50, 50 }, .{ 50, 20 } }, .at = &.{"0,0"}, .heard = "pointerdown; touchstart 50,50; pointermove 50,20; touchmove 50,20; " ++ taken ++ "touchend 50,20 at last" },
    });
}

test "a finger that goes nearly straight scrolls straight, and one that goes aslant both ways" {
    const there = "scrollTo(300, 1000)";
    try followAll(&.{
        .{ .before = there, .points = &.{ .{ 400, 400 }, .{ 380, 370 }, .{ 360, 340 } }, .at = &.{ "300,1018", "300,1048" } },
        .{ .before = there, .points = &.{ .{ 400, 400 }, .{ 375, 370 }, .{ 350, 340 } }, .at = &.{ "315,1018", "340,1048" } },
        .{ .before = there, .points = &.{ .{ 400, 400 }, .{ 370, 380 }, .{ 340, 360 } }, .at = &.{ "318,1000", "348,1000" } },
        .{ .before = there, .points = &.{ .{ 400, 400 }, .{ 400, 360 }, .{ 400, 320 }, .{ 360, 320 }, .{ 320, 320 } }, .at = &.{ "300,1025", "300,1065", "300,1065", "340,1065" } },
        .{ .before = there, .points = &.{ .{ 400, 400 }, .{ 400, 360 }, .{ 370, 330 }, .{ 340, 300 }, .{ 310, 270 } }, .at = &.{ "300,1025", "300,1055", "300,1085", "330,1115" } },
    });
}

test "touch-action keeps the ways that it does not name, up to the box that scrolls" {
    const kept = "pointerdown; touchstart 190,190; pointermove 190,160; touchmove 190,160; pointermove 190,130; touchmove 190,130 at last; pointerup; lostpointercapture; pointerout; touchend 190,130 at last";
    try followAll(&.{
        .{ .points = &.{ .{ 190, 190 }, .{ 190, 160 }, .{ 190, 130 } }, .at = &.{ "0,0", "0,0" }, .heard = kept },
        // The first way decides, whatever the finger does then.
        .{ .points = &.{ .{ 190, 290 }, .{ 190, 250 }, .{ 100, 250 } }, .at = &.{ "0,0", "0,0" } },
        .{ .points = &.{ .{ 190, 250 }, .{ 160, 250 } }, .at = &.{"15,0"} },
        .{ .points = &.{ .{ 50, 390 }, .{ 50, 360 } }, .at = &.{"0,15"} },
        .{ .points = &.{ .{ 190, 350 }, .{ 160, 350 } }, .at = &.{"0,0"} },
        // What is allowed goes on where the finger goes aslant.
        .{ .points = &.{ .{ 190, 390 }, .{ 170, 360 }, .{ 150, 330 } }, .at = &.{ "0,18", "0,48" } },
        .{ .points = &.{ .{ 50, 490 }, .{ 50, 460 } }, .at = &.{"0,0"} },
        .{ .before = "document.body.style.touchAction = 'none'", .points = &.{ .{ 350, 75 }, .{ 350, 55 } }, .at = &.{"0,0 list 5"} },
        // It counts as it was when the finger came down.
        .{ .before = "a.addEventListener('pointerdown', () => a.style.touchAction = 'none')", .points = &.{ .{ 50, 50 }, .{ 50, 30 } }, .at = &.{"0,5"} },
        .{ .before = "none.addEventListener('pointerdown', () => none.style.touchAction = 'auto')", .points = &.{ .{ 50, 190 }, .{ 50, 170 } }, .at = &.{"0,0"} },
        // The way is the finger's, whatever turns the box.
        .{ .before = "a.innerHTML = '<div style=\"width: 90px; height: 90px; touch-action: pan-x; transform: rotate(90deg)\">turned</div>'", .points = &.{ .{ 40, 80 }, .{ 40, 60 } }, .at = &.{"0,0"} },
        .{ .before = "a.innerHTML = '<div style=\"width: 90px; height: 90px; touch-action: pan-x; transform: rotate(90deg)\">turned</div>'", .points = &.{ .{ 80, 40 }, .{ 60, 40 } }, .at = &.{"5,0"} },
    });
}

test "touch-action is a property of boxes: no words in a line, no row of a table and no part of a drawing has one" {
    const upward: []const Point = &.{ .{ 20, 50 }, .{ 20, 30 } };
    const scrolls: []const []const u8 = &.{"0,5"};
    const stays: []const []const u8 = &.{"0,0"};
    try followAll(&.{
        .{ .before = "a.innerHTML = '<span style=\"touch-action: none; font-size: 60px\">wide words</span>'", .points = upward, .at = scrolls },
        .{ .before = "a.innerHTML = '<img style=\"touch-action: none; width: 90px; height: 90px\">'", .points = upward, .at = stays },
        .{ .before = "a.innerHTML = '<table><tr style=\"touch-action: none\"><td style=\"width: 90px; height: 90px\">cell</table>'", .points = upward, .at = scrolls },
        .{ .before = "a.innerHTML = '<table><tr><td style=\"width: 90px; height: 90px; touch-action: none\">cell</table>'", .points = upward, .at = stays },
        .{ .before = "a.innerHTML = '<svg width=90 height=90><rect width=90 height=90 style=\"touch-action: none\"/></svg>'", .points = upward, .at = scrolls },
        .{ .before = "a.innerHTML = '<svg width=90 height=90 style=\"touch-action: none\"><rect width=90 height=90 /></svg>'", .points = upward, .at = stays },
        .{ .before = "a.innerHTML = '<div style=\"display: contents; touch-action: none\"><p style=\"height: 90px\">in it</p></div>'", .points = upward, .at = scrolls },
        // And it goes by the tree that is shown.
        .{ .before = "a.innerHTML = '<div id=host><p style=\"height: 90px\">in it</p></div>', host.attachShadow({ mode: 'open' }).innerHTML = '<div style=\"touch-action: none\"><slot></slot></div>'", .points = upward, .at = stays },
        .{ .before = "a.innerHTML = '<input style=\"width: 180px; height: 60px\" value=words>'", .points = upward, .at = scrolls },
    });
}

test "a page that cancels touchstart keeps the gesture, and one that cancels a touchmove puts it off" {
    try followAll(&.{
        .{
            .before = "addEventListener('touchstart', e => e.preventDefault(), { passive: false })",
            .points = &.{ .{ 50, 50 }, .{ 50, 45 }, .{ 50, 20 } },
            .at = &.{ "0,0", "0,0" },
            .heard = "pointerdown; touchstart 50,50; pointermove 50,45; touchmove 50,45; pointermove 50,20; touchmove 50,20; pointerup; lostpointercapture; pointerout; touchend 50,20",
        },
        .{
            .before = "addEventListener('touchmove', e => e.preventDefault(), { passive: false, once: true })",
            .points = &.{ .{ 50, 50 }, .{ 50, 45 }, .{ 50, 30 }, .{ 50, 25 }, .{ 50, 20 } },
            .at = &.{ "0,0", "0,0", "0,5", "0,10" },
            .heard = "pointerdown; touchstart 50,50; pointermove 50,45; pointermove 50,30; touchmove 50,30; pointermove 50,25; touchmove 50,25; " ++ taken ++ "touchmove 50,20 at last; touchend 50,20 at last",
        },
        .{ .before = "addEventListener('touchmove', e => e.preventDefault(), { passive: false })", .points = &.{ .{ 50, 50 }, .{ 50, 20 }, .{ 50, -20 } }, .at = &.{ "0,0", "0,0" } },
        // Too late, and no part of it.
        .{ .before = "n = 0, addEventListener('touchmove', e => { if (++n == 2) e.preventDefault() }, { passive: false })", .points = &.{ .{ 50, 50 }, .{ 50, 20 }, .{ 50, 0 } }, .at = &.{ "0,15", "0,35" } },
        .{ .before = "addEventListener('pointerdown', e => e.preventDefault())", .points = &.{ .{ 50, 50 }, .{ 50, 20 } }, .at = &.{"0,15"} },
    });
}

test "a finger scrolls the box that it began in until it lifts: a list, or what is around one at its end" {
    try followAll(&.{
        .{ .points = &.{ .{ 350, 75 }, .{ 350, 55 }, .{ 350, 35 } }, .at = &.{ "0,0 list 5", "0,0 list 25" } },
        .{ .before = "list.scrollTop = 390", .points = &.{ .{ 350, 75 }, .{ 350, 55 }, .{ 350, 35 }, .{ 350, 15 } }, .at = &.{ "0,0 list 395", "0,0 list 400", "0,0 list 400" } },
        .{ .before = "list.scrollTop = 1000", .points = &.{ .{ 350, 75 }, .{ 350, 45 }, .{ 350, 25 }, .{ 350, 60 }, .{ 350, 95 } }, .at = &.{ "0,15 list 400", "0,35 list 400", "0,0 list 400", "0,0 list 400" } },
        .{ .before = "keeps.scrollTop = 1000", .points = &.{ .{ 350, 200 }, .{ 350, 180 }, .{ 350, 160 } }, .at = &.{ "0,0 keeps 400", "0,0 keeps 400" } },
        .{ .points = &.{ .{ 350, 330 }, .{ 350, 310 } }, .at = &.{"0,5"} },
        // Neither has any way to go down: it is the page that goes up then.
        .{ .points = &.{ .{ 350, 20 }, .{ 350, 60 }, .{ 350, 80 }, .{ 350, 30 } }, .at = &.{ "0,0", "0,0", "0,50" } },
        .{ .before = "addEventListener('pointercancel', () => list.firstChild.remove())", .points = &.{ .{ 350, 75 }, .{ 350, 55 }, .{ 350, 35 } }, .at = &.{ "0,0", "0,0" } },
    });
}

test "two fingers scroll nothing, and a second one ends no scroll" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/swipe");
    try touch(&f, "touchStart", &.{ .{ 50, 50 }, .{ 150, 50 } });
    try touch(&f, "touchMove", &.{ .{ 50, 10 }, .{ 150, 10 } });
    try testing.expectEqualStrings("0,0", try f.evaluate("at()"));
    try touch(&f, "touchEnd", &.{});
    try f.navigate("/swipe");
    try touch(&f, "touchStart", &.{.{ 50, 350 }});
    try touch(&f, "touchMove", &.{.{ 50, 320 }});
    try touch(&f, "touchMove", &.{ .{ 50, 290 }, .{ 150, 290 } });
    try touch(&f, "touchMove", &.{ .{ 50, 260 }, .{ 150, 260 } });
    try testing.expectEqualStrings("0,75", try f.evaluate("at()"));
    try touch(&f, "touchEnd", &.{});
}

test "a finger over a frame scrolls its page, and the page around it from its end" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/framed");
    const at = "scrollY + ' ' + frames[0].scrollY";
    for ([_][]const u8{ "0 15", "0 45" }, [_]Point{ .{ 50, 170 }, .{ 50, 140 } }, 0..) |expected, point, i| {
        if (i == 0) try touch(&f, "touchStart", &.{.{ 50, 200 }});
        try touch(&f, "touchMove", &.{point});
        try testing.expectEqualStrings(expected, try f.evaluate(at));
    }
    try touch(&f, "touchEnd", &.{});
    _ = try f.evaluate("frames[0].scrollTo(0, 5000)");
    try touch(&f, "touchStart", &.{.{ 50, 200 }});
    try touch(&f, "touchMove", &.{.{ 50, 170 }});
    try testing.expectEqualStrings("15 600", try f.evaluate(at));
}

/// A range control 200 pixels long at the top of the page, and what it says of its value.
fn slider(comptime style: []const u8, comptime more: []const u8) []const u8 {
    return "a.innerHTML = '<input id=r type=range style=\"margin: 0; width: 200px; height: 60px; " ++ style ++ "\">'; for (const type of ['input', 'change']) r.addEventListener(type, () => said.push(type + ' ' + r.value)); " ++ more ++ "; 0";
}

const lifted = "pointerup; lostpointercapture; pointerout; ";

test "a finger that slides along a range control moves its value, and one that goes across it scrolls the page (GitHub #1083)" {
    const still: []const []const u8 = &.{ "0,0", "0,0" };
    const along: []const Point = &.{ .{ 20, 30 }, .{ 40, 30 }, .{ 60, 30 } };
    // Chrome 160's and Firefox 162's, but that in Firefox no finger that is on one scrolls
    // (wpt-results/lanes/str652/720-evidence/fingerslide.txt, fingerslide2.txt).
    try followAll(&.{
        .{ .before = slider("", ""), .points = along, .at = still, .heard = "pointerdown; touchstart 20,30; input 7; pointermove 40,30; touchmove 40,30; input 17; pointermove 60,30; touchmove 60,30; input 28; " ++ lifted ++ "touchend 60,30; change 28" },
        .{ .before = slider("", ""), .points = &.{ .{ 50, 50 }, .{ 50, 20 }, .{ 50, 5 } }, .at = &.{ "0,15", "0,30" }, .heard = "pointerdown; touchstart 50,50; input 23; pointermove 50,20; touchmove 50,20; " ++ taken ++ "touchmove 50,5 at last; touchend 50,5 at last; change 23" },
        // It is the slider's from its first way on.
        .{ .before = slider("", ""), .points = &.{ .{ 20, 50 }, .{ 40, 50 }, .{ 40, 20 }, .{ 60, 20 } }, .at = &.{ "0,0", "0,0", "0,0" }, .heard = "pointerdown; touchstart 20,50; input 7; pointermove 40,50; touchmove 40,50; input 17; pointermove 40,20; touchmove 40,20; pointermove 60,20; touchmove 60,20; input 28; " ++ lifted ++ "touchend 60,20; change 28" },
        // From its thumb, and back to where it was.
        .{ .before = slider("", ""), .points = &.{ .{ 100, 30 }, .{ 130, 30 }, .{ 100, 30 } }, .at = still, .heard = "pointerdown; touchstart 100,30; pointermove 130,30; touchmove 130,30; input 66; pointermove 100,30; touchmove 100,30; input 50; " ++ lifted ++ "touchend 100,30" },
        // A tap, which makes no click.
        .{ .before = slider("", ""), .points = &.{ .{ 150, 30 }, .{ 151, 30 } }, .at = &.{"0,0"}, .heard = "pointerdown; touchstart 150,30; input 77; pointermove 151,30; " ++ lifted ++ "touchend 151,30; change 77" },
        .{ .before = slider("writing-mode: vertical-lr; width: 60px; height: 90px", ""), .points = &.{ .{ 30, 20 }, .{ 30, 50 }, .{ 30, 80 } }, .at = still, .heard = "pointerdown; touchstart 30,20; input 16; pointermove 30,50; touchmove 30,50; input 57; pointermove 30,80; touchmove 30,80; input 97; " ++ lifted ++ "touchend 30,80; change 97" },
        .{ .before = slider("direction: rtl", ""), .points = &.{ .{ 20, 30 }, .{ 40, 30 } }, .at = &.{"0,0"}, .heard = "pointerdown; touchstart 20,30; input 93; pointermove 40,30; touchmove 40,30; input 83; " ++ lifted ++ "touchend 40,30; change 83" },
        .{ .before = slider("", "r.disabled = true"), .points = along, .at = still, .heard = "pointerdown; touchstart 20,30; pointermove 40,30; touchmove 40,30; pointermove 60,30; touchmove 60,30 at last; " ++ lifted ++ "touchend 60,30 at last" },
        // What the page cancels: all of it, one move, the end.
        .{ .before = slider("", "r.addEventListener('touchstart', e => e.preventDefault(), { passive: false })"), .points = along, .at = still, .heard = "pointerdown; touchstart 20,30; pointermove 40,30; touchmove 40,30; pointermove 60,30; touchmove 60,30; " ++ lifted ++ "touchend 60,30" },
        .{ .before = slider("", "r.addEventListener('touchmove', e => e.preventDefault(), { passive: false, once: true })"), .points = along, .at = still, .heard = "pointerdown; touchstart 20,30; input 7; pointermove 40,30; touchmove 40,30; pointermove 60,30; touchmove 60,30; input 28; " ++ lifted ++ "touchend 60,30; change 28" },
        .{ .before = slider("", "r.addEventListener('touchend', e => e.preventDefault(), { passive: false })"), .points = along, .at = still, .heard = "pointerdown; touchstart 20,30; input 7; pointermove 40,30; touchmove 40,30; input 17; pointermove 60,30; touchmove 60,30; input 28; " ++ lifted ++ "touchend 60,30" },
        .{ .before = slider("", "r.addEventListener('pointerdown', e => e.preventDefault())"), .points = &.{ .{ 20, 30 }, .{ 40, 30 } }, .at = &.{"0,0"}, .heard = "pointerdown; touchstart 20,30; input 7; pointermove 40,30; touchmove 40,30; input 17; " ++ lifted ++ "touchend 40,30; change 17" },
    });
}

test "two fingers slide two range controls at once, and one that is cancelled commits to nothing" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/swipe");
    _ = try f.evaluate("for (const at of [a, x]) at.innerHTML = '<input type=range style=\"margin: 0; width: 200px; height: 60px\">'; 0");
    try touch(&f, "touchStart", &.{ .{ 20, 30 }, .{ 20, 230 } });
    try touch(&f, "touchMove", &.{ .{ 60, 30 }, .{ 80, 230 } });
    try touch(&f, "touchEnd", &.{});
    try testing.expectEqualStrings("28 39", try f.evaluate("a.firstChild.value + ' ' + x.firstChild.value"));
    // A touch that is cancelled leaves the value where it is, and commits to nothing.
    _ = try f.evaluate("a.addEventListener('change', () => said.push('change')); heard()");
    try touch(&f, "touchStart", &.{.{ 80, 30 }});
    try touch(&f, "touchMove", &.{.{ 20, 30 }});
    try touch(&f, "touchCancel", &.{});
    try testing.expectEqualStrings("7 pointerdown; touchstart 80,30; pointermove 20,30; touchmove 20,30; pointercancel; lostpointercapture; pointerout", try f.evaluate("a.firstChild.value + ' ' + heard()"));
}
