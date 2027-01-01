//! The corner of a text area, and of any box that scrolls and has `resize`, makes it larger and smaller (GitHub #1729): a mouse that pressed it only moved the focus and selected text.
//! What Chrome 160.0.8195.19 and Firefox 162.0.1 do with each box: wpt-results/lanes/cmds1/t65-client/evidence/corner.mjs; src/html/size_corner.zig says where they differ, and what Safari 27.3 does.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><style>body { margin: 0; font: 16px/20px monospace } #box { width: 200px; height: 100px; display: block; margin: 0 }</style><input id=first style='position: absolute; top: 500px'><main></main><script>" ++
    "const main = document.querySelector('main'); let heard; const show = (html) => { getSelection().empty(); main.innerHTML = html; first.focus(); heard = []; for (const type of ['mousedown', 'mouseup', 'click']) box.addEventListener(type, () => heard.push(type)); };" ++
    "const said = () => { const { width, height } = box.getBoundingClientRect(); return [width + 'x' + height, box.style.width + ' ' + box.style.height, document.activeElement.id, getSelection() + ''].join('|'); };</script>", "" }};

const Row = struct {
    html: []const u8,
    /// Where the mouse goes down, from the right and the bottom of the box, and how far it goes.
    at: [2]f64 = .{ 5, 5 },
    by: [2]f64 = .{ 50, 30 },
    says: []const u8,
};

const rows = [_]Row{
    .{ .html = "<textarea id=box></textarea>", .says = "256x136|250px 130px|first|" },
    .{ .html = "<textarea id=box></textarea>", .by = .{ -120, -60 }, .says = "86x46|80px 40px|first|" },
    // As small as the corner, and no smaller.
    .{ .html = "<textarea id=box></textarea>", .by = .{ -200, -100 }, .says = "15x15|9px 9px|first|" },
    // A larger least of the page's holds, whatever the user has asked for.
    .{ .html = "<textarea id=box style='min-width: 150px; min-height: 40px'></textarea>", .by = .{ -200, -100 }, .says = "156x46|9px 9px|first|" },
    .{ .html = "<textarea id=box></textarea>", .by = .{ 0, 30 }, .says = "206x136| 130px|first|" },
    .{ .html = "<textarea id=box style='resize: vertical'></textarea>", .says = "206x136| 130px|first|" },
    .{ .html = "<textarea id=box style='resize: horizontal'></textarea>", .says = "256x106|250px |first|" },
    .{ .html = "<textarea id=box style='resize: block'></textarea>", .says = "206x136| 130px|first|" },
    .{ .html = "<textarea id=box style='resize: inline; writing-mode: vertical-rl'></textarea>", .says = "206x136| 130px|first|" },
    .{ .html = "<textarea id=box style='resize: none'></textarea>", .says = "206x106| |box|" },
    .{ .html = "<textarea id=box disabled></textarea>", .says = "256x136|250px 130px|first|" },
    // On its border, and before the corner.
    .{ .html = "<textarea id=box style='border: 10px solid'></textarea>", .says = "224x124| |box|" },
    .{ .html = "<textarea id=box></textarea>", .at = .{ 17, 5 }, .says = "206x106| |box|" },
    .{ .html = "<textarea id=box></textarea>", .at = .{ 16, 16 }, .says = "256x136|250px 130px|first|" },
    // By what `box-sizing` counts, in the box's own pixels, and within its least and its most.
    .{ .html = "<textarea id=box style='box-sizing: border-box; border: 10px solid; padding: 7px'></textarea>", .at = .{ 12, 12 }, .says = "250x130|250px 130px|first|" },
    .{ .html = "<textarea id=box style='border: 10px solid; padding: 7px'></textarea>", .at = .{ 12, 12 }, .says = "284x164|250px 130px|first|" },
    .{ .html = "<textarea id=box style='max-width: 220px; min-height: 90px'></textarea>", .by = .{ 50, -30 }, .says = "226x96|250px 70px|first|" },
    .{ .html = "<textarea id=box style='transform: scale(2); transform-origin: 0 0'></textarea>", .says = "462x242|225px 115px|first|" },
    .{ .html = "<textarea id=box style='zoom: 2'></textarea>", .says = "462x242|225px 115px|first|" },
    .{ .html = "<textarea id=box style='width: 200px !important'></textarea>", .says = "256x136|250px 130px|first|" },
    // At the left where the text goes from right to left.
    .{ .html = "<textarea id=box dir=rtl></textarea>", .says = "206x106| |box|" },
    .{ .html = "<textarea id=box dir=rtl></textarea>", .at = .{ 201, 5 }, .by = .{ -4, 30 }, .says = "210x136|204px 130px|first|" },
    // Any box that scrolls, whatever is in its corner.
    .{ .html = "<div id=box style='resize: both; overflow: auto'></div>", .says = "250x130|250px 130px|first|" },
    .{ .html = "<div id=box style='resize: both; overflow: hidden'><p style='margin: 0; height: 100px'>some text of it</div>", .says = "250x130|250px 130px|first|" },
    .{ .html = "<div id=box style='resize: both'></div>", .says = "200x100| ||" },
    .{ .html = "<div id=box style='resize: both; overflow: clip'></div>", .says = "200x100| ||" },
    // The page keeps the press for itself.
    .{ .html = "<textarea id=box onmousedown='event.preventDefault()'></textarea>", .says = "206x106| |first|" },
    // A box in a box: the one whose corner it is.
    .{ .html = "<div style='resize: both; overflow: auto; width: 300px; height: 300px'><textarea id=box></textarea></div>", .says = "256x136|250px 130px|first|" },
};

const Back = struct { style: []const u8, by: []const [2]f64, says: []const u8 };

const back = [_]Back{
    .{ .style = "width: 50%; height: 50%", .by = &.{.{ 0, 0 }}, .says = "200x100|50% 50%||false" },
    .{ .style = "width: 50%; height: 50%", .by = &.{ .{ 20, 20 }, .{ 0, 0 } }, .says = "200x100|50% 50%||true" },
    .{ .style = "width: 50%; height: 50%", .by = &.{ .{ 20, 20 }, .{ 0, 10 } }, .says = "200x110|50% 110px||true" },
    .{ .style = "width: 50% !important; height: 50%", .by = &.{ .{ 20, 0 }, .{ 0, 0 } }, .says = "200x100|50% 50%|important|true" },
    .{ .style = "height: 50%", .by = &.{ .{ 20, 0 }, .{ 0, 0 } }, .says = "200x100| 50%||true" },
    // As small as it gets already.
    .{ .style = "width: 3.75%; height: 7.5%", .by = &.{.{ -100, -100 }}, .says = "15x15|3.75% 7.5%||false" },
    // Too long to keep: it has the size.
    .{ .style = "width: max(50%, 1em, 1rem, 1vw, 1vh, 1ch, 1ex, 1vmin, 1vmax, 1svw, 1svh, 1lvw, 1lvh); height: 50%", .by = &.{ .{ 20, 0 }, .{ 0, 0 } }, .says = "200x100|200px 50%||true" },
};

fn mouse(page: Tab, kind: []const u8, x: f64, y: f64, button: []const u8) !void {
    const is_move = std.mem.eql(u8, kind, "mouseMoved");
    _ = try page.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = x, .y = y, .button = button, .buttons = @as(i64, if (std.mem.eql(u8, button, "none") or std.mem.eql(u8, kind, "mouseReleased")) 0 else 1), .clickCount = @as(i64, if (is_move) 0 else 1) });
}

test "the corner of a box that may be resized changes its size, and nothing else" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        for (rows) |row| {
            errdefer std.debug.print("{s}, from {any} by {any}\n", .{ row.html, row.at, row.by });
            try page.run(try page.format("show({f})", .{std.json.fmt(row.html, .{})}));
            const corner = try page.says("(({ right, bottom }) => right + ' ' + bottom)(box.getBoundingClientRect())");
            var sides = std.mem.splitScalar(u8, corner, ' ');
            const x = try std.fmt.parseFloat(f64, sides.next().?) - row.at[0];
            const y = try std.fmt.parseFloat(f64, sides.next().?) - row.at[1];
            try mouse(page, "mouseMoved", x, y, "none");
            try mouse(page, "mousePressed", x, y, "left");
            try mouse(page, "mouseMoved", x + row.by[0] / 2, y + row.by[1] / 2, "left");
            try mouse(page, "mouseMoved", x + row.by[0], y + row.by[1], "left");
            try mouse(page, "mouseReleased", x + row.by[0], y + row.by[1], "left");
            // It is let go of.
            try mouse(page, "mouseMoved", x, y, "none");
            try page.expect(row.says, "said()");
        }
        // A size that the box has is not written, whatever its style says, and one that it has again is what its style said (GitHub #2425).
        for (back) |row| {
            errdefer std.debug.print("{s}, by {any}\n", .{ row.style, row.by });
            try page.run(try page.format("show('<div style=\"width: 400px; height: 200px\"><div id=box style=\"overflow: hidden; resize: both; {s}\"></div></div>'); window.wrote = 0; new MutationObserver(() => wrote++).observe(box, {{ attributes: true }})", .{row.style}));
            const corner = try page.says("(({ right, bottom }) => right + ' ' + bottom)(box.getBoundingClientRect())");
            var sides = std.mem.splitScalar(u8, corner, ' ');
            const x = try std.fmt.parseFloat(f64, sides.next().?) - 5;
            const y = try std.fmt.parseFloat(f64, sides.next().?) - 5;
            try mouse(page, "mouseMoved", x, y, "none");
            try mouse(page, "mousePressed", x, y, "left");
            for (row.by) |by| try mouse(page, "mouseMoved", x + by[0], y + by[1], "left");
            try mouse(page, "mouseReleased", x + row.by[row.by.len - 1][0], y + row.by[row.by.len - 1][1], "left");
            try page.expect(row.says, "[said().split('|').slice(0, 2).join('|'), box.style.getPropertyPriority('width'), wrote > 0].join('|')");
        }
        // One that the page has written meanwhile is the page's.
        try page.run("show('<div id=box style=\"overflow: hidden; resize: both; width: 50%\"></div>')");
        try mouse(page, "mouseMoved", 195, 95, "none");
        const right = try std.fmt.parseFloat(f64, try page.says("String(box.getBoundingClientRect().right - 5)"));
        try mouse(page, "mouseMoved", right, 95, "none");
        try mouse(page, "mousePressed", right, 95, "left");
        try mouse(page, "mouseMoved", right + 20, 95, "left");
        try page.run("box.style.width = '70%'");
        try mouse(page, "mouseMoved", right, 95, "left");
        try mouse(page, "mouseReleased", right, 95, "left");
        try page.expect("70%", "box.style.width");
        // The page hears of the press and the release as of any other.
        try page.run("show('<textarea id=box></textarea>')");
        try mouse(page, "mouseMoved", 201, 101, "none");
        try mouse(page, "mousePressed", 201, 101, "left");
        try mouse(page, "mouseReleased", 201, 101, "left");
        try page.expect("mousedown mouseup click", "heard.join(' ')");
        try page.expect("206x106| |first|", "said()");
    }
}
