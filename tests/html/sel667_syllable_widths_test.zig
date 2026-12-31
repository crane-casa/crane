//! A syllable of the scripts of India is as wide as its font has it, and that is bounded as the width of a letter is (GitHub #2316).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const a = testing.allocator;

const sizes = [_][]const u8{ "100%", "200%", "100000000%", "10000000000%", "1e30%", "1e300%", "0%" };

fn grows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/noto/NotoSansDevanagari-Regular.ttf", a, .limited(1 << 20));
    defer a.free(font);
    const room = try a.alloc(u8, std.base64.standard.Encoder.calcSize(font.len));
    defer a.free(room);
    const source = try std.fmt.allocPrint(a, "globalThis.file = 'data:font/ttf;base64,{s}';", .{std.base64.standard.Encoder.encode(room, font)});
    defer a.free(source);
    try page.run(source);
    try page.run("globalThis.wide = (family) => { const s = document.body.appendChild(document.createElement('span')); s.style.cssText = `font: 100px ${family}; position: absolute; white-space: nowrap`; s.textContent = 'क्षिते हिन्दी'; const r = document.createRange(); r.setStart(s.firstChild, 2); r.setEnd(s.firstChild, 6); r.getBoundingClientRect(); return s.getBoundingClientRect().width; };");
    var widths: [sizes.len]f64 = undefined;
    for (sizes, &widths, 0..) |size, *width, i| {
        errdefer std.debug.print("{s}\n", .{size});
        const script = try std.fmt.allocPrint(a, "globalThis.said = null; {{ const rule = document.head.appendChild(document.createElement('style')); rule.textContent = `@font-face {{ font-family: f{d}; src: url(${{file}}); size-adjust: {s}; }}`; }} document.fonts.load('100px f{d}', 'क').then((faces) => {{ said = faces.length === 1 ? String(wide('f{d}')) : faces.length + ' faces'; }}, (x) => {{ said = 'threw ' + x; }});", .{ i, size, i, i });
        defer a.free(script);
        try page.run(script);
        const give: give_up.Deadline = .default();
        while (true) {
            const ready = try page.evaluate("String(said !== null)");
            defer a.free(ready);
            if (std.mem.eql(u8, ready, "true")) break;
            try give.check("the font");
            try page.turn();
        }
        const said = try page.evaluate("said");
        defer a.free(said);
        width.* = std.fmt.parseFloat(f64, said) catch return testing.expectEqualStrings("a number", said);
        try testing.expect(!std.math.isNan(width.*));
    }
    errdefer std.debug.print("{any}\n", .{widths});
    try testing.expect(widths[0] > 100);
    try testing.expectApproxEqAbs(2 * widths[0], widths[1], 1);
    for (widths[2..6]) |width| try testing.expect(width > widths[1]);
    try testing.expectEqual(0, widths[6]);
}

test "a word of Hindi has a width as one of letters has" {
    try helpers.onFreshThread(grows);
}
