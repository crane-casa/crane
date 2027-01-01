//! What a select with `appearance: base-select` looks like (HTML 15.5.16, CSS Forms 1 4.1 and 4.3; GitHub #2447): the text of the option that is taken and ::picker-icon in its button, a ::checkmark
//! before each option, and ::picker(select) with a border and a ground of its own below the button. Each had a computed style and no box.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const width = 220;
const height = 160;

/// The colour of a pixel of the page's picture, by its first letter: '-' for white, '?' for any other.
const Seen = struct {
    pixels: []u8,

    fn of(page: helpers.Page) !Seen {
        const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const area: platform.Rect = .{ .width = width, .height = height };
        var picture = (try html.page_picture.of(document, area, testing.allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        return .{ .pixels = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator) };
    }

    fn deinit(self: Seen) void {
        testing.allocator.free(self.pixels);
    }

    fn at(self: Seen, x: usize, y: usize) u8 {
        const own = self.pixels[4 * (y * width + x) ..][0..3];
        const names = [_]struct { u8, [3]u8 }{ .{ '-', .{ 255, 255, 255 } }, .{ 'r', .{ 255, 0, 0 } }, .{ 'g', .{ 0, 255, 0 } }, .{ 'b', .{ 0, 0, 255 } }, .{ 'k', .{ 0, 0, 0 } } };
        return for (names) |name| {
            if (std.mem.eql(u8, own, &name[1])) break name[0];
        } else '?';
    }

    fn expect(self: Seen, comptime places: []const [2]usize, expected: *const [places.len]u8) !void {
        var got: [places.len]u8 = undefined;
        for (places, &got) |place, *letter| letter.* = self.at(place[0], place[1]);
        try testing.expectEqualStrings(expected, &got);
    }

    /// Whether anything is written in the first `end` px of the button.
    fn isWritten(self: Seen, end: usize) bool {
        for (0..30) |y| for (0..end) |x| if (self.at(x, y) != '-') return true;
        return false;
    }
};

fn drawn() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>
        \\  body { margin: 0; background: #fff }
        \\  select, ::picker(select) { appearance: base-select; color: #000 }
        \\  select { box-sizing: border-box; width: 200px; height: 30px; border: 0; border-radius: 0; padding: 5px; background: #fff !important; align-items: center }
        \\  select::picker-icon { content: ''; width: 10px; height: 10px; background: #00f }
        \\  ::picker(select) { border: 4px solid #000; background: #0f0 }
        \\  option { height: 30px; padding: 0 5px; gap: 5px; background: none !important }
        \\  option::checkmark { content: ''; width: 10px; height: 10px; background: #f00 }
        \\</style>`;
        \\document.body.innerHTML = '<div style="height: 30px; overflow: hidden; contain: paint"><select id=s><option>one<option selected>twenty<option>three</select></div>';
        \\const size = (e) => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(); };
    );
    {
        const closed = try Seen.of(page);
        defer closed.deinit();
        // The icon stands at the end of the button, and the text at its start.
        try closed.expect(&.{ .{ 184, 15 }, .{ 185, 15 }, .{ 194, 15 }, .{ 195, 15 }, .{ 190, 9 }, .{ 190, 40 } }, "-bb---");
        try testing.expect(closed.isWritten(60));
    }
    // Nothing is taken: the button says nothing, and is as high.
    try page.run("s.selectedIndex = -1; if (size(s) !== '0,0,200,30') throw size(s)");
    {
        const none = try Seen.of(page);
        defer none.deinit();
        try testing.expect(!none.isWritten(180));
    }
    try page.run("s.selectedIndex = 1; s.focus()");
    const select = try page.evaluate("s.options[1].text");
    testing.allocator.free(select);
    try open(page);
    try page.settle();
    const places = try page.evaluate("[...s.options].map(size).join(' ')");
    defer testing.allocator.free(places);
    try testing.expectEqualStrings("4,34,192,30 4,64,192,30 4,94,192,30", places);
    const opened = try Seen.of(page);
    defer opened.deinit();
    // Below the button, out of what clips it: the border, the ground, and the mark of the second option alone.
    try opened.expect(&.{ .{ 2, 32 }, .{ 198, 60 }, .{ 100, 126 }, .{ 201, 60 }, .{ 190, 50 }, .{ 14, 49 }, .{ 14, 79 }, .{ 8, 79 }, .{ 19, 79 }, .{ 14, 109 } }, "kkk-ggrggg");
}

/// The icon and the mark of the user agent's own sheet are letters, and nothing is counted for them on the page.
fn itsOwn() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>body { margin: 0; background: #fff; font: 16px sans-serif } .own, .own::picker(select) { appearance: base-select }</style>`;
        \\document.body.innerHTML = '<select id=s class=own><option>one<option selected>twenty<option>three</select><br><span id=t>twenty</span>';
        \\const wide = (e) => e.getBoundingClientRect().width;
    );
    // The text, half an em, and a triangle, in a padding of half an em and a border of a pixel: more than without the triangle, and no lower than 24 pixels.
    const said = try page.evaluate("[wide(s) > wide(t) + 26 + 5, wide(s) < wide(t) + 26 + 16, s.getBoundingClientRect().height >= 24].join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true,true,true", said);
    try open(page);
    try page.settle();
    // Before each text there is as much room as the mark has, whether it is seen or not.
    const marks = try page.evaluate(
        \\const at = (o) => { const r = document.createRange(); r.selectNodeContents(o.firstChild); return r.getBoundingClientRect().x - o.getBoundingClientRect().x; };
        \\const each = [...s.options].map(at); [each[0] > 8 + 8 + 5, each[0] === each[1], each[1] === each[2]].join()
    );
    defer testing.allocator.free(marks);
    try testing.expectEqualStrings("true,true,true", marks);
    // A group's label is a line over its options.
    const group = try page.evaluate(
        \\const y = (e) => e.getBoundingClientRect().y, was = y(s.options[1]) - y(s.options[0]);
        \\s.options[1].outerHTML = '<optgroup label=G><option>twenty<option>other</optgroup>'; const now = y(s.options[1]) - y(s.options[0]);
        \\[was, now > was + 14, now < was + 24, y(s.options[2]) - y(s.options[1])].join()
    );
    defer testing.allocator.free(group);
    try testing.expectEqualStrings("24,true,true,24", group);
}

test "the arrow and the mark of a select that the page draws are the browser's own letters where the page says no others" {
    try helpers.onFreshThread(itsOwn);
}

/// Space, which opens it.
fn open(page: helpers.Page) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const select = try @import("interfaces").Document.call_querySelector(document, @import("runtime").DOMString.initInterned("select")) orelse return error.NoSelect;
    try html.forms.select_picker.show(select);
}

test "a select that the page draws shows what is taken, its icon, and in its popup a mark before that option" {
    try helpers.onFreshThread(drawn);
}
