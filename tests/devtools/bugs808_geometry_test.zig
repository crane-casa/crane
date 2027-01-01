//! Where CDP says that a node is (GitHub #719): each edge of its box, what an inline box and a text show, the element at a point of the
//! page, how far the page is scrolled and how large it is, and a node scrolled into view. The values are Chrome 159's, asked over its
//! own protocol for this page; a text's are its rectangle's, whose size is the font's.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const platform = @import("platform");

const markup =
    \\<!doctype html><style>body{margin:0;font:10px/12px monospace}
    \\#t{width:100px;height:50px;margin:10px 20px 30px 40px;border:solid;border-width:1px 2px 3px 4px;padding:5px 6px 7px 8px}
    \\#s{padding:3px;margin:0 5px;border:2px solid}i{display:inline-block;width:20px;height:10px}
    \\#over{position:absolute;left:0;top:0;width:30px;height:30px;pointer-events:none}
    \\#f{position:absolute;left:200px;top:100px;border:3px solid;padding:2px;width:100px;height:80px}
    \\#far{height:20px;width:1200px;margin-top:900px}</style>
    \\<div id=t>text</div><p style="margin:0"><span id=s><i></i><i id=second></i></span></p><div id=over></div>
    \\<iframe id=f></iframe><div id=none hidden>x</div><div id=pass style="display:contents"><i id=held></i></div><div id=far></div>
;

const Size = struct { width: u32, height: u32 };

/// A page session on the fixture's tab, at the page above.
const Tab = struct {
    allocator: std.mem.Allocator,
    rec: *replay.Recorder,
    session: []u8,
    arena: std.heap.ArenaAllocator,

    /// `size`: what the client sets the viewport to; null leaves it as it is.
    fn open(allocator: std.mem.Allocator, rec: *replay.Recorder, size: ?Size) !Tab {
        _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
        const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
        var tab: Tab = .{ .allocator = allocator, .rec = rec, .session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId"), .arena = .init(allocator) };
        errdefer tab.close();
        inline for (.{ "Runtime.enable", "DOM.enable", "Page.enable" }) |method| _ = try tab.call(method, "{}", .{});
        if (size) |s| try tab.resize(s);
        _ = try tab.run("document.open(); document.write({f}); document.close(); f.contentDocument.body.innerHTML = '<div id=in style=\"width:40px;height:20px\"></div>'; f.contentDocument.body.style.margin = 0; 1", .{std.json.fmt(markup, .{})});
        return tab;
    }

    fn close(self: *Tab) void {
        self.arena.deinit();
        self.allocator.free(self.session);
    }

    fn resize(self: *Tab, size: Size) !void {
        _ = try self.call("Emulation.setDeviceMetricsOverride", "{{\"width\":{d},\"height\":{d},\"deviceScaleFactor\":1,\"mobile\":false}}", .{ size.width, size.height });
    }

    fn call(self: *Tab, comptime method: []const u8, comptime format: []const u8, args: anytype) !std.json.Value {
        const params = if (comptime std.mem.eql(u8, format, "{}")) format else try std.fmt.allocPrint(self.arena.allocator(), format, args);
        return self.rec.result(try self.rec.send(method, params, self.session));
    }

    /// What `script` gives, by value or as an object.
    fn run(self: *Tab, comptime script: []const u8, args: anytype) !std.json.Value {
        const source = try std.fmt.allocPrint(self.arena.allocator(), script, args);
        return self.call("Runtime.evaluate", "{{\"expression\":{f}}}", .{std.json.fmt(source, .{})});
    }

    fn object(self: *Tab, expression: []const u8) ![]const u8 {
        const got = try self.run("{s}", .{expression});
        return self.arena.allocator().dupe(u8, (cdp.at(got, "result.objectId") orelse return error.NoObject).string);
    }

    /// The numbers at `path` of the answer of `method` for a node, as text; or what it fails with.
    fn asked(self: *Tab, comptime method: []const u8, node: []const u8, comptime paths: []const []const u8) ![]const u8 {
        const params = try std.fmt.allocPrint(self.arena.allocator(), "{{\"objectId\":\"{s}\"}}", .{try self.object(node)});
        const id = try self.rec.send(method, params, self.session);
        if (try self.rec.errorCode(id) != null) return "an error";
        const got = try self.rec.result(id);
        var out: std.Io.Writer.Allocating = .init(self.arena.allocator());
        inline for (paths, 0..) |path, i| {
            if (i != 0) try out.writer.writeAll(" | ");
            try write(&out.writer, cdp.at(got, path) orelse return error.NoValue);
        }
        return out.written();
    }

    fn write(out: *std.Io.Writer, value: std.json.Value) !void {
        switch (value) {
            .array => |list| for (list.items, 0..) |item, i| {
                if (i != 0) try out.writeAll(if (item == .array) "; " else " ");
                try write(out, item);
            },
            .integer => |n| try out.print("{d}", .{n}),
            .float => |n| try out.print("{d}", .{@round(n * 100) / 100}),
            else => return error.NotANumber,
        }
    }
};

fn onPage(comptime test_: fn (tab: *Tab) anyerror!void) !void {
    return onPageOf(.{ .width = 800, .height = 600 }, test_);
}

fn onPageOf(size: ?Size, comptime test_: fn (tab: *Tab) anyerror!void) !void {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const fx = try replay.Fixture.start(gpa.allocator());
    defer fx.stop();
    var tab: Tab = try .open(gpa.allocator(), &fx.rec, size);
    defer tab.close();
    try test_(&tab);
}

const model = &[_][]const u8{ "model.content", "model.padding", "model.border", "model.margin", "model.width", "model.height" };

fn edges(tab: *Tab) !void {
    try testing.expectEqualStrings("52 16 152 16 152 66 52 66 | 44 11 158 11 158 73 44 73 | 40 10 160 10 160 76 40 76 | 0 0 180 0 180 106 0 106 | 120 | 66", try tab.asked("DOM.getBoxModel", "t", model));
    // The two inline blocks in a border of 2 and a padding of 3, from where the span's margin ends; none above and below.
    const span = try tab.asked("DOM.getBoxModel", "s", &.{ "model.border", "model.margin", "model.width" });
    try testing.expectStringStartsWith(span, "5 ");
    try testing.expectStringEndsWith(span, "| 50");
    // A frame's content is in its border and padding, and what is in the frame has the page's coordinates.
    try testing.expectEqualStrings("205 105 305 105 305 185 205 185 | 110 | 90", try tab.asked("DOM.getBoxModel", "f", &.{ "model.content", "model.width", "model.height" }));
    try testing.expectEqualStrings("205 105 245 105 245 125 205 125", try tab.asked("DOM.getContentQuads", "f.contentDocument.getElementById('in')", &.{"quads"}));
    try testing.expectEqualStrings("205 105 245 105 245 125 205 125 | 40 | 20", try tab.asked("DOM.getBoxModel", "f.contentDocument.getElementById('in')", &.{ "model.margin", "model.width", "model.height" }));
    try testing.expectEqualStrings("0 0 800 0 800 600 0 600", try tab.asked("DOM.getContentQuads", "document", &.{"quads"}));
    // Nothing shown: no box model, and no quad.
    try testing.expectEqualStrings("an error", try tab.asked("DOM.getBoxModel", "none", model));
    try testing.expectEqualStrings("", try tab.asked("DOM.getContentQuads", "none", &.{"quads"}));
    // All of it moves with the page's scroll.
    _ = try tab.run("scrollTo(7, 40)", .{});
    try testing.expectEqualStrings("33 -30 153 -30 153 36 33 36", try tab.asked("DOM.getContentQuads", "t", &.{"quads"}));
    try testing.expectEqualStrings("198 65 238 65 238 85 198 85", try tab.asked("DOM.getContentQuads", "f.contentDocument.getElementById('in')", &.{"quads"}));
}

test "DOM.getBoxModel gives each edge of a box, where the page's viewport has it" {
    try onPage(edges);
}

fn shown(tab: *Tab) !void {
    // What an inline box holds, one quad each, and not its own; the same of an element with no box of its own.
    const each = try tab.asked("DOM.getContentQuads", "s", &.{"quads"});
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, each, "; "));
    try testing.expectStringStartsWith(each, "10 ");
    try testing.expectEqualStrings(try tab.asked("DOM.getContentQuads", "second", &.{"quads"}), each[std.mem.indexOf(u8, each, "; ").? + 2 ..]);
    try testing.expectEqualStrings(try tab.asked("DOM.getContentQuads", "held", &.{"quads"}), try tab.asked("DOM.getContentQuads", "pass", &.{"quads"}));
    // A text's rectangle, the one its range has.
    const text = try tab.asked("DOM.getContentQuads", "t.firstChild", &.{"quads"});
    try testing.expectStringStartsWith(text, "52 ");
    try testing.expectEqualStrings(text, try tab.asked("DOM.getBoxModel", "t.firstChild", &.{"model.content"}));
    try testing.expectEqualStrings(text, try tab.asked("DOM.getBoxModel", "t.firstChild", &.{"model.margin"}));
}

test "DOM.getContentQuads gives what an inline box and a text show" {
    try onPage(shown);
}

fn inColumns(tab: *Tab) !void {
    _ = try tab.run("document.body.innerHTML = '<div style=\"columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto\"><div style=\"height:40px\"></div>' + " ++
        "'<div id=b style=\"height:40px;padding:5px 3px;border:1px solid;margin:2px 4px\"></div></div>'", .{});
    // A quad for each piece, the first one's for a click to go to. (Chrome 160, whose protocol this is.)
    try testing.expectEqualStrings("4 42 96 42 96 50 4 50; 114 0 206 0 206 44 114 44", try tab.asked("DOM.getContentQuads", "b", &.{"quads"}));
    // Its edges are as if it were in one column, from where it begins; its size is that of the rectangle around the pieces.
    try testing.expectEqualStrings("8 48 92 48 92 88 8 88 | 5 43 95 43 95 93 5 93 | 4 42 96 42 96 94 4 94 | 0 40 100 40 100 96 0 96 | 202 | 50", try tab.asked("DOM.getBoxModel", "b", model));
    // A click on the second piece is on the box, and says how far that is from the corner of the first.
    _ = try tab.run("said = ''; addEventListener('mousedown', e => said = e.target.id + ' ' + e.offsetX + ' ' + e.offsetY)", .{});
    _ = try tab.call("Input.dispatchMouseEvent", "{{\"type\":\"mousePressed\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"clickCount\":1}}", .{ 120, 10 });
    try testing.expectEqualStrings("b 115 -33", (cdp.at(try tab.run("said", .{}), "result.value") orelse return error.NoValue).string);
}

test "a box in several columns has a quad for each of its pieces, and is clicked at one (GitHub #1372)" {
    try onPage(inColumns);
}

fn atPoints(tab: *Tab) !void {
    _ = try tab.call("DOM.getDocument", "{}", .{});
    const Case = struct { x: i64, y: i64, all: bool = false, id: []const u8 };
    const At = struct {
        fn expect(t: *Tab, cases: []const Case) !void {
            for (cases) |case| {
                errdefer std.debug.print("at {d},{d}: {s}\n", .{ case.x, case.y, case.id });
                const params = try std.fmt.allocPrint(t.arena.allocator(), "{{\"x\":{d},\"y\":{d},\"ignorePointerEventsNone\":{}}}", .{ case.x, case.y, case.all });
                const id = try t.rec.send("DOM.getNodeForLocation", params, t.session);
                if (try t.rec.errorCode(id) != null) {
                    try testing.expectEqualStrings("", case.id);
                    continue;
                }
                const got = try t.rec.result(id);
                const backend = (cdp.at(got, "backendNodeId") orelse return error.NoNode).integer;
                try testing.expect((cdp.at(got, "nodeId") orelse return error.NoNodeId).integer != 0);
                try testing.expect((cdp.at(got, "frameId") orelse return error.NoFrame).string.len != 0);
                const node = try t.call("DOM.describeNode", "{{\"backendNodeId\":{d}}}", .{backend});
                const attributes = (cdp.at(node, "node.attributes") orelse return error.NotAnElement).array.items;
                try testing.expectEqualStrings(case.id, if (attributes.len > 1) attributes[1].string else (cdp.at(node, "node.localName") orelse return error.NoName).string);
            }
        }
    };
    try At.expect(tab, &.{
        .{ .x = 60, .y = 20, .id = "t" },
        // A box that a pointer passes through, and what is under it.
        .{ .x = 5, .y = 5, .id = "html" },
        .{ .x = 5, .y = 5, .all = true, .id = "over" },
        // In the frame, and on its border.
        .{ .x = 210, .y = 110, .id = "in" },
        .{ .x = 201, .y = 110, .id = "f" },
        // Outside the viewport.
        .{ .x = 10, .y = 950, .id = "" },
        .{ .x = -5, .y = -5, .id = "" },
    });
    // The point is the document's.
    _ = try tab.run("scrollTo(7, 40)", .{});
    try At.expect(tab, &.{
        .{ .x = 60, .y = 45, .id = "t" },
        .{ .x = 60, .y = 20, .id = "" },
        .{ .x = 210, .y = 110, .id = "in" },
    });
}

test "DOM.getNodeForLocation gives the element at a point of the document, and the one in a frame" {
    try onPage(atPoints);
}

fn metrics(tab: *Tab) !void {
    _ = try tab.run("scrollTo(7, 40)", .{});
    const got = try tab.call("Page.getLayoutMetrics", "{}", .{});
    const height = (cdp.at(try tab.run("document.documentElement.scrollHeight", .{}), "result.value") orelse return error.NoValue).integer;
    inline for (.{ "layoutViewport", "cssLayoutViewport", "visualViewport", "cssVisualViewport" }) |name| {
        inline for (.{ .{ "pageX", 7 }, .{ "pageY", 40 }, .{ "clientWidth", 800 }, .{ "clientHeight", 600 } }) |part| try expectNumber(part[1], cdp.at(got, name ++ "." ++ part[0]));
    }
    inline for (.{ "contentSize", "cssContentSize" }) |name| {
        try expectNumber(1200, cdp.at(got, name ++ ".width"));
        try expectNumber(@floatFromInt(height), cdp.at(got, name ++ ".height"));
    }
    try testing.expect(height > 1000);
}

fn expectNumber(expected: f64, value: ?std.json.Value) !void {
    try testing.expectEqual(expected, try number(value));
}

test "Page.getLayoutMetrics says how far the page is scrolled and how large it is" {
    try onPage(metrics);
}

fn viewports(tab: *Tab) !void {
    _ = try tab.run("scrollTo(7, 40)", .{});
    // Before the client has given it a size, with one, and after that is taken back, by either way to say so: Chrome 159 answers what the
    // page says of itself each time.
    const Step = union(enum) { as_made, size: Size, taken_back };
    for ([_]Step{ .as_made, .{ .size = .{ .width = 700, .height = 500 } }, .taken_back, .{ .size = .{ .width = 650, .height = 450 } }, .{ .size = .{ .width = 0, .height = 0 } } }) |step| {
        errdefer std.debug.print("{any}\n", .{step});
        switch (step) {
            .as_made => {},
            .size => |size| try tab.resize(size),
            .taken_back => _ = try tab.call("Emulation.clearDeviceMetricsOverride", "{}", .{}),
        }
        const got = try tab.call("Page.getLayoutMetrics", "{}", .{});
        inline for (.{ .{ "clientWidth", "innerWidth" }, .{ "clientHeight", "innerHeight" }, .{ "pageX", "scrollX" }, .{ "pageY", "scrollY" } }) |part| {
            const says = try number(cdp.at(try tab.run(part[1], .{}), "result.value"));
            try testing.expect(says > 0);
            inline for (.{ "layoutViewport", "cssLayoutViewport", "visualViewport", "cssVisualViewport" }) |name| try expectNumber(says, cdp.at(got, name ++ "." ++ part[0]));
        }
        try testing.expect(try number(cdp.at(got, "cssContentSize.width")) >= 1200);
    }
}

fn number(value: ?std.json.Value) !f64 {
    return switch (value orelse return error.NoValue) {
        .integer => |n| @floatFromInt(n),
        .float => |n| n,
        else => error.NotANumber,
    };
}

test "Page.getLayoutMetrics says how large the viewport is, whether a client has set it or not (GitHub #1098)" {
    try onPageOf(null, viewports);
}

fn intoView(tab: *Tab) !void {
    const Reveal = struct {
        fn expect(t: *Tab, expression: []const u8, comptime rect: []const u8, position: []const u8) !void {
            errdefer std.debug.print("{s} {s}\n", .{ expression, rect });
            const params = try std.fmt.allocPrint(t.arena.allocator(), "{{\"objectId\":\"{s}\"" ++ rect ++ "}}", .{try t.object(expression)});
            _ = try t.rec.result(try t.rec.send("DOM.scrollIntoViewIfNeeded", params, t.session));
            try testing.expectEqualStrings(position, (cdp.at(try t.run("scrollX + ' ' + scrollY", .{}), "result.value") orelse return error.NoValue).string);
        }
    };
    // In view: nothing moves.
    try Reveal.expect(tab, "t", "", "0 0");
    _ = try tab.run("spacer = document.body.appendChild(document.createElement('div')); spacer.style.height = '2000px'; far.style.marginTop = (1000 - far.getBoundingClientRect().top + 900) + 'px'", .{});
    // Out of view: to the middle, 1,000 less half of what 20 px leave of 600. Across, 800 px of its 1,200 are enough.
    try Reveal.expect(tab, "far", "", "0 710");
    // A part of a node, out of view across: its middle is at 1,105.
    try Reveal.expect(tab, "far", ",\"rect\":{{\"x\":1100,\"y\":0,\"width\":10,\"height\":10}}", "400 710");
    // A part in view: to the nearest edge.
    _ = try tab.run("scrollTo(0, 30)", .{});
    try Reveal.expect(tab, "t", "", "0 10");
    // A text, and a node of a frame.
    _ = try tab.run("scrollTo(0, 1500)", .{});
    try Reveal.expect(tab, "t.firstChild", "", "0 0");
    _ = try tab.run("scrollTo(0, 1500)", .{});
    try Reveal.expect(tab, "f.contentDocument.getElementById('in')", "", "0 0");
    const id = try tab.rec.send("DOM.scrollIntoViewIfNeeded", try std.fmt.allocPrint(tab.arena.allocator(), "{{\"objectId\":\"{s}\"}}", .{try tab.object("none")}), tab.session);
    try testing.expect((try tab.rec.errorCode(id)) != null);
    // At once, whatever the style of the page says: who sends it clicks there next (Chrome 160 too; GitHub #1406).
    _ = try tab.run("document.documentElement.style.scrollBehavior = 'smooth'; scrollTo({{ left: 0, top: 0, behavior: 'instant' }})", .{});
    try Reveal.expect(tab, "far", "", "0 710");
}

test "DOM.scrollIntoViewIfNeeded scrolls the page to a node that is not in view, and to a part of one" {
    try onPage(intoView);
}

fn intoViewOfElements(tab: *Tab) !void {
    _ = try tab.run("{s}", .{
        \\document.querySelector('style').remove(); document.body.style.cssText = 'margin:0;height:3000px';
        \\document.body.innerHTML = `<div id=o style="width:300px;height:300px;overflow:auto"><div style="height:1000px"></div><div id=i style="width:100px;height:100px;overflow:hidden"><div style="height:400px;width:400px"></div><div id=t style="width:30px;height:20px;margin-left:300px"></div><div style="height:400px"></div></div><div style="height:1000px"></div></div>`;
        \\globalThis.at = () => [i.scrollLeft, i.scrollTop, o.scrollLeft, o.scrollTop, scrollX, scrollY].join(); 1
    });
    const Reveal = struct {
        fn expect(t: *Tab, before: []const u8, comptime rect: []const u8, position: []const u8) !void {
            errdefer std.debug.print("{s} {s}\n", .{ before, rect });
            _ = try t.run("{s}; 1", .{before});
            const params = try std.fmt.allocPrint(t.arena.allocator(), "{{\"objectId\":\"{s}\"" ++ rect ++ "}}", .{try t.object("t")});
            _ = try t.rec.result(try t.rec.send("DOM.scrollIntoViewIfNeeded", params, t.session));
            try testing.expectEqualStrings(position, (cdp.at(try t.run("at()", .{}), "result.value") orelse return error.NoValue).string);
        }
    };
    // To the middle of each, also of one that the user cannot scroll.
    try Reveal.expect(tab, "", "", "265,360,0,900,0,0");
    try Reveal.expect(tab, "i.scrollTop = 395", "", "265,395,0,900,0,0");
    try Reveal.expect(tab, "i.scrollTop = i.scrollLeft = o.scrollTop = 0", ",\"rect\":{{\"x\":0,\"y\":100,\"width\":10,\"height\":10}}", "255,455,0,900,0,0");
    try Reveal.expect(tab, "scrollTo(0, 500)", "", "255,360,0,900,0,0");
}

test "DOM.scrollIntoViewIfNeeded scrolls the scroll containers around a node too (GitHub #640)" {
    try onPage(intoViewOfElements);
}

fn turned(tab: *Tab) !void {
    _ = try tab.run("{s}", .{"addEventListener('wheel', event => { got = event.deltaY; if (event.shiftKey) event.preventDefault(); }, { passive: false })"});
    const At = struct {
        fn expect(t: *Tab, modifiers: u8, position: []const u8) !void {
            _ = try t.call("Input.dispatchMouseEvent", "{{\"type\":\"mouseWheel\",\"x\":60,\"y\":20,\"deltaX\":0,\"deltaY\":120,\"modifiers\":{d}}}", .{modifiers});
            try testing.expectEqualStrings(position, (cdp.at(try t.run("got + ' ' + scrollX + ' ' + scrollY", .{}), "result.value") orelse return error.NoValue).string);
        }
    };
    try At.expect(tab, 0, "120 0 120");
    // The page cancels it (8: the shift key).
    try At.expect(tab, 8, "120 0 120");
    try At.expect(tab, 0, "120 0 240");
}

test "a turn of the mouse wheel scrolls the page, and one that the page cancels does not (GitHub #989)" {
    try onPage(turned);
}

fn pressedInFrames(tab: *Tab) !void {
    // A button in a frame in a frame, borders, paddings and scrolled pages on the way.
    _ = try tab.run("{s}", .{
        \\const outer = f.contentDocument; outer.body.style.height = '900px';
        \\outer.body.innerHTML = '<iframe id=g style="position:absolute;left:10px;top:60px;border:2px solid;padding:1px;width:80px;height:60px"></iframe>';
        \\const inner = outer.getElementById('g').contentDocument; inner.body.style.margin = 0;
        \\inner.body.innerHTML = '<button id=b style="position:absolute;left:5px;top:90px;width:30px;height:20px;padding:0;border:0"></button><div style="height:900px"></div>';
        \\globalThis.button = inner.getElementById('b'); globalThis.clicked = [];
        \\button.onclick = e => clicked.push(e.clientX + ' ' + e.clientY + ' ' + e.isTrusted);
        \\scrollTo(0, 20); f.contentWindow.scrollTo(0, 30); inner.defaultView.scrollTo(0, 70); 1
    });
    // Across: 205, 10 and 3, 5. Down: 105 less 20, 60 less 30 and 3, 90 less 70.
    try testing.expectEqualStrings("223 138 253 138 253 158 223 158", try tab.asked("DOM.getContentQuads", "button", &.{"quads"}));
    const at = try tab.call("DOM.getNodeForLocation", "{{\"x\":{d},\"y\":{d}}}", .{ 238, 148 + 20 });
    const named = try tab.call("DOM.describeNode", "{{\"backendNodeId\":{d}}}", .{(cdp.at(at, "backendNodeId") orelse return error.NoNode).integer});
    try testing.expectEqualStrings("button", (cdp.at(named, "node.localName") orelse return error.NoName).string);
    inline for (.{ "mousePressed", "mouseReleased" }) |kind| {
        _ = try tab.call("Input.dispatchMouseEvent", "{{\"type\":\"" ++ kind ++ "\",\"x\":238,\"y\":148,\"button\":\"left\",\"clickCount\":1}}", .{});
    }
    try testing.expectEqualStrings("20 30 true", (cdp.at(try tab.run("clicked.join()", .{}), "result.value") orelse return error.NoValue).string);
}

test "a press at the middle of an element's quad reaches it in a frame in a frame, each of them scrolled (GitHub #994)" {
    try onPage(pressedInFrames);
}

fn inTopLayer(tab: *Tab) !void {
    _ = try tab.run("document.body.innerHTML = '<div id=cover style=\"position:absolute;left:0;top:0;width:400px;height:400px;z-index:99\"></div><div style=\"overflow:hidden;width:5px;height:5px\"><button id=menu popover style=\"margin:0;inset:auto;left:20px;top:20px;width:50px;height:50px\">menu</button></div>'; clicked = []; document.onclick = e => clicked.push(e.target.id); document.getElementById('menu').showPopover(); scrollTo(0, 0)", .{});
    const at = try tab.call("DOM.getNodeForLocation", "{{\"x\":30,\"y\":30}}", .{});
    const named = try tab.call("DOM.describeNode", "{{\"backendNodeId\":{d}}}", .{(cdp.at(at, "backendNodeId") orelse return error.NoNode).integer});
    try testing.expectEqualStrings("button", (cdp.at(named, "node.localName") orelse return error.NoName).string);
    inline for (.{ "mousePressed", "mouseReleased" }) |kind| {
        _ = try tab.call("Input.dispatchMouseEvent", "{{\"type\":\"" ++ kind ++ "\",\"x\":30,\"y\":30,\"button\":\"left\",\"clickCount\":1}}", .{});
    }
    try testing.expectEqualStrings("menu", (cdp.at(try tab.run("clicked.join()", .{}), "result.value") orelse return error.NoValue).string);
}

test "a popover is what a client finds and clicks above what it covers, whatever is around it (GitHub #1048)" {
    try onPage(inTopLayer);
}
