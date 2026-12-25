//! What a page hears, and what is :hover in it, when it moves under a client's mouse that stands still (GitHub #1030): nothing came
//! until the mouse moved, and an element that a script took out and put back under it was not :hover at its next move either.
//!
//! Pointer Events 4, 3.1.4 "Boundary events caused by layout changes": "the user agent MUST fire certain boundary events after a layout
//! change that affected the hit test target for the pointer". The rows are Firefox 162's on Linux, and Chrome 160's where it looks: after
//! a scroll and after the element under the mouse is gone (wpt-results/lanes/str652/1030-evidence/still.txt).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const events = @import("page_events.zig");
const give_up = @import("give_up");

const style = "<style>* { margin: 0; padding: 0 } #list div { height: 20px; width: 200px } #list div:hover { color: red } .gone { display: none } iframe { border: 0; display: block; width: 200px; height: 40px }</style>";

/// `heard()`: what the page heard since, and what is :hover.
const heard = "<script>globalThis.said = []; const show = n => n === document ? 'document' : n.id || n.localName;" ++
    "for (const n of ['pointerover', 'pointerout', 'pointerenter', 'pointerleave', 'pointermove', 'mouseover', 'mouseout', 'mouseenter', 'mouseleave', 'mousemove', 'scroll', 'mousedown', 'mouseup', 'click'])" ++
    " document.addEventListener(n, e => { said.push(n + ' ' + show(e.target) + (/(over|out|enter|leave)$/.test(n) ? '(' + (e.relatedTarget ? show(e.relatedTarget) : '-') + ')' : '')); }, true);" ++
    "globalThis.heard = () => [...document.querySelectorAll(':hover')].map(show).join(' ') + ' | ' + said.splice(0).join('; ');</script>";

const pages = [_]events.Page{
    .{ "/rows", "<!doctype html><title>rows</title>" ++ style ++ "<div id=list><div id=r1>row 1</div><div id=r2>row 2</div><div id=r3>row 3</div><div id=r4>row 4</div></div><div id=tall style='height: 3000px'></div>" ++ heard, "" },
    .{ "/frame", "<!doctype html><title>frame</title>" ++ style ++ "<div id=top style='height: 20px'></div><iframe id=frame src=/inner></iframe><div id=list><div id=r1>row 1</div><div id=r2>row 2</div></div><div style='height: 3000px'></div>" ++ heard, "" },
    .{ "/inner", "<!doctype html><title>inner</title>" ++ style ++ "<div id=list><div id=i1>inner 1</div><div id=i2>inner 2</div><div id=i3>inner 3</div></div>" ++ heard, "" },
};

const Mouse = struct {
    f: *events.Fixture,

    fn send(self: Mouse, kind: []const u8, more: []const u8) !void {
        _ = try self.f.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(self.f.arena_state.allocator(), "{{\"type\":\"{s}\",\"x\":5,\"y\":30{s}}}", .{ kind, more }));
    }

    fn click(self: Mouse) !void {
        for ([_][]const u8{ "mouseMoved", "mousePressed", "mouseReleased" }) |kind| try self.send(kind, ",\"button\":\"left\",\"clickCount\":1");
    }

    /// What `source` comes to, once it is `expected`: nobody else asks the page for a frame meanwhile.
    fn await(self: Mouse, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        // The page says it once, so what has come so far is kept.
        const arena = self.f.arena_state.allocator();
        var said: []const u8 = "";
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the page to hear what is under the mouse")) {
            const now = try self.f.evaluate(source);
            const at = std.mem.indexOf(u8, now, " | ") orelse return error.NothingSaid;
            const more = now[at + 3 ..];
            if (more.len > 0) said = if (said.len == 0) more else try std.fmt.allocPrint(arena, "{s}; {s}", .{ said, more });
            const whole = try std.fmt.allocPrint(arena, "{s} | {s}", .{ now[0..at], said });
            if (std.mem.eql(u8, whole, expected)) break;
            if (said.len > expected.len) return testing.expectEqualStrings(expected, whole);
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        } else {
            const now = try self.f.evaluate(source);
            return testing.expectEqualStrings(expected, try std.fmt.allocPrint(arena, "{s} | {s}", .{ now[0..std.mem.indexOf(u8, now, " | ").?], said }));
        }
        // And no more than that, in two frames that the test asks for.
        try frames(self.f);
        const after = try self.f.evaluate(source);
        try testing.expectEqualStrings("", after[std.mem.indexOf(u8, after, " | ").? + 3 ..]);
    }
};

/// The page has had two frames.
fn frames(f: *events.Fixture) !void {
    _ = try f.call("Runtime.evaluate", "{\"expression\":\"new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))\",\"awaitPromise\":true}");
}

/// The boundary events of the pointer and then the mouse's, from one element to another in one list.
fn goes(comptime from: []const u8, comptime to: []const u8) []const u8 {
    return "pointerout " ++ from ++ "(" ++ to ++ "); pointerleave " ++ from ++ "(" ++ to ++ "); pointerover " ++ to ++ "(" ++ from ++ "); pointerenter " ++ to ++ "(" ++ from ++ "); " ++
        "mouseout " ++ from ++ "(" ++ to ++ "); mouseleave " ++ from ++ "(" ++ to ++ "); mouseover " ++ to ++ "(" ++ from ++ "); mouseenter " ++ to ++ "(" ++ from ++ ")";
}

/// ... onto one from what was around the element that is gone, which hears of no out.
fn comes(comptime to: []const u8, comptime from: []const u8) []const u8 {
    return "pointerover " ++ to ++ "(" ++ from ++ "); pointerenter " ++ to ++ "(" ++ from ++ "); mouseover " ++ to ++ "(" ++ from ++ "); mouseenter " ++ to ++ "(" ++ from ++ ")";
}

const Row = struct { []const u8, []const u8 };

const rows = [_]Row{
    .{ "scrollTo(0, 20)", "html body list r3 | scroll document; " ++ goes("r2", "r3") },
    // The same element is under it.
    .{ "scrollTo(0, 5)", "html body list r2 | scroll document" },
    .{ "r2.textContent = 'other'", "html body list r2 | " },
    // The layout changes, which Chrome looks at when the mouse moves.
    .{ "list.insertAdjacentHTML('afterbegin', '<div id=new>new</div>')", "html body list r1 | " ++ goes("r2", "r1") },
    .{ "r2.className = 'gone'", "html body list r3 | " ++ goes("r2", "r3") },
    .{ "r1.style.height = '40px'", "html body list r1 | " ++ goes("r2", "r1") },
    .{
        "document.body.insertAdjacentHTML('beforeend', '<div id=over style=\"position: fixed; top: 0; left: 0; width: 300px; height: 300px\"></div>')",
        "html body over | pointerout r2(over); pointerleave r2(over); pointerleave list(over); pointerover over(r2); pointerenter over(r2); mouseout r2(over); mouseleave r2(over); mouseleave list(over); mouseover over(r2); mouseenter over(r2)",
    },
    .{ "r2.innerHTML = '<b id=b style=\"display: block; height: 20px\">b</b>'", "html body list r2 b | pointerout r2(b); pointerover b(r2); pointerenter b(r2); mouseout r2(b); mouseover b(r2); mouseenter b(r2)" },
    // The element under the mouse is gone, or was: "update the previousTarget to the nearest still connected parent ... and set the
    // needsOverEvent flag to true" (Pointer Events 4, 3.1.3).
    .{ "r2.remove()", "html body list r3 | " ++ comes("r3", "list") },
    .{ "list.insertBefore(r2, r3)", "html body list r2 | " ++ comes("r2", "list") },
    .{ "list.innerHTML = ''", "html body tall | pointerleave list(tall); pointerover tall(list); pointerenter tall(list); mouseleave list(tall); mouseover tall(list); mouseenter tall(list)" },
    .{ "list.remove()", "html body tall | " ++ comes("tall", "body") },
};

test "a page hears which element is under a mouse that stands still, when it scrolls and when its boxes move" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const mouse: Mouse = .{ .f = &f };
    for (rows) |row| {
        errdefer std.debug.print("after {s}\n", .{row[0]});
        try f.navigate("/rows");
        try mouse.send("mouseMoved", "");
        _ = try f.evaluate("heard()");
        _ = try f.evaluate(row[0]);
        try mouse.await("heard()", row[1]);
        // What is there is what a click goes to.
        try mouse.click();
        const under = row[1][0..std.mem.indexOf(u8, row[1], " | ").?];
        const last = under[std.mem.lastIndexOfScalar(u8, under, ' ').? + 1 ..];
        const arena = f.arena_state.allocator();
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} | pointermove {s}; mousemove {s}; mousedown {s}; mouseup {s}; click {s}", .{ under, last, last, last, last, last }), try f.evaluate("heard()"));
    }
}

test "a page that scrolls under a wheel or a held button hears of what comes under the mouse, and one under a drag does not" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const mouse: Mouse = .{ .f = &f };
    try f.navigate("/rows");
    try mouse.send("mouseMoved", "");
    _ = try f.evaluate("heard()");
    try mouse.send("mouseWheel", ",\"deltaX\":0,\"deltaY\":40");
    try mouse.await("heard()", comptime "html body list r4 | scroll document; " ++ goes("r2", "r4"));
    try f.navigate("/rows");
    try mouse.send("mouseMoved", "");
    try mouse.send("mousePressed", ",\"button\":\"left\",\"clickCount\":1");
    _ = try f.evaluate("heard()");
    _ = try f.evaluate("scrollTo(0, 20)");
    try mouse.await("heard()", comptime "html body list r3 | scroll document; " ++ goes("r2", "r3"));
    try mouse.send("mouseReleased", ",\"button\":\"left\",\"clickCount\":1");
    try testing.expectEqualStrings("html body list r3 | mouseup r3; click list", try f.evaluate("heard()"));
    // The page hears of the drag, and of the mouse when that is over.
    try f.navigate("/rows");
    _ = try f.evaluate("r2.draggable = true");
    try mouse.send("mouseMoved", "");
    try mouse.send("mousePressed", ",\"button\":\"left\",\"clickCount\":1");
    _ = try f.call("Input.dispatchMouseEvent", "{\"type\":\"mouseMoved\",\"x\":25,\"y\":31,\"button\":\"left\",\"buttons\":1}");
    _ = try f.evaluate("heard()");
    _ = try f.evaluate("scrollTo(0, 20)");
    try mouse.await("heard().replace(/^.* [|]/, 'dragged |')", "dragged | scroll document");
}

test "an element that the mouse over it takes away comes and goes once, and not with every frame" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const mouse: Mouse = .{ .f = &f };
    for ([_][]const u8{
        "document.head.insertAdjacentHTML('beforeend', '<style>#r2:hover { display: none }</style>')",
        "r2.addEventListener('mouseover', () => r2.className = 'gone'); r3.addEventListener('mouseover', () => r2.className = '')",
    }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        try f.navigate("/rows");
        _ = try f.evaluate(script);
        // The frames that the page has as it loads are over, and nobody asks for another one.
        try frames(&f);
        _ = try f.evaluate("heard()");
        try mouse.send("mouseMoved", "");
        // Onto the row, which goes, and onto the one that is there then.
        const onto = "pointerover r2(-); pointerenter html(-); pointerenter body(-); pointerenter list(-); pointerenter r2(-); mouseover r2(-); mouseenter html(-); mouseenter body(-); mouseenter list(-); mouseenter r2(-); pointermove r2; mousemove r2";
        try mouse.await("heard()", comptime "html body list r3 | " ++ onto ++ "; " ++ goes("r2", "r3"));
    }
}

test "the pages around a frame and in it hear of a mouse that stands still over it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const mouse: Mouse = .{ .f = &f };
    try f.navigate("/frame");
    try mouse.send("mouseMoved", "");
    _ = try f.evaluate("heard(), frame.contentWindow.heard()");
    const inner = "frame.contentWindow.heard()";
    _ = try f.evaluate("frame.contentWindow.scrollTo(0, 20)");
    try mouse.await(inner, comptime "html body list i2 | scroll document; " ++ goes("i1", "i2"));
    try testing.expectEqualStrings("html body frame | ", try f.evaluate("heard()"));
    // The frame goes from under it, and comes back.
    _ = try f.evaluate("scrollTo(0, 40)");
    const away = "pointerout frame(r1); pointerleave frame(r1); pointerover r1(frame); pointerenter list(frame); pointerenter r1(frame); mouseout frame(r1); mouseleave frame(r1); mouseover r1(frame); mouseenter list(frame); mouseenter r1(frame)";
    try mouse.await("heard()", "html body list r1 | scroll document; " ++ away);
    try mouse.await(inner, " | pointerout i2(-); pointerleave i2(-); pointerleave list(-); pointerleave body(-); pointerleave html(-); mouseout i2(-); mouseleave i2(-); mouseleave list(-); mouseleave body(-); mouseleave html(-)");
    _ = try f.evaluate("scrollTo(0, 0)");
    try mouse.await(inner, "html body list i2 | pointerover i2(-); pointerenter html(-); pointerenter body(-); pointerenter list(-); pointerenter i2(-); mouseover i2(-); mouseenter html(-); mouseenter body(-); mouseenter list(-); mouseenter i2(-)");
    _ = try f.evaluate("heard()");
    // It is taken out of the page.
    _ = try f.evaluate("frame.remove()");
    try mouse.await("heard()", "html body list r1 | pointerover r1(body); pointerenter list(body); pointerenter r1(body); mouseover r1(body); mouseenter list(body); mouseenter r1(body)");
}
