//! focus() brings the selection of a field into view, and not its box alone, of which the page may show a part (HTML 6.6.6 focus() step 4; WPT
//! html/interaction/focus/processing-model/textarea-scroll-selection.html): whoever comes back to a long text is where he was in it. The places
//! are Chrome's, which has the caret's line in the middle where nothing of it was seen (Blink's TextControlElement::UpdateSelectionOnFocus
//! and FrameSelection::RevealSelection).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// area(lines, height): `t`, a text area with that many lines of 20 px, in `o`, which shows 300 by 100 px of it; its caret is at the end.
const script =
    \\document.head.innerHTML = '<style>body { margin: 0 } #t { display: block; box-sizing: content-box; border: 0; padding: 0; margin: 0; width: 200px; resize: none; font: 10px/20px Ahem }</style>';
    \\globalThis.put = markup => { scrollTo(0, 0); document.body.innerHTML = markup; globalThis.t = document.getElementById('t'); globalThis.o = document.getElementById('o'); };
    \\globalThis.lines = count => Array.from({ length: count }, (_, i) => 'line ' + i).join('\n');
    \\globalThis.area = (count, height) => { put(`<div id=o style="width:300px;height:100px;overflow:auto"><textarea id=t style="height:${height}px"></textarea><div style="height:1000px"></div></div>`); t.value = lines(count); };
    \\globalThis.at = () => [t.scrollTop, o.scrollTop, o.scrollLeft].join(' ');
    \\globalThis.caret = offset => t.setSelectionRange(offset, offset);
    \\globalThis.read = f => { try { f(); return at(); } catch (e) { return 'throws ' + e; } };
;

fn places() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for ([_][2][]const u8{
        // The field scrolls to its last line first, and the box around it goes on.
        .{ "area(22, 200); t.focus()", "240 140 0" },
        // One that has room for all of its lines: a line out of sight below, one that is seen, one of which a half is, and the first, out of sight above.
        .{ "area(20, 400); caret(70); t.focus()", "0 160 0" },
        .{ "area(20, 400); caret(28); t.focus()", "0 0 0" },
        .{ "area(20, 400); caret(35); o.scrollTop = 10; t.focus()", "0 20 0" },
        .{ "area(20, 400); caret(0); o.scrollTop = 150; t.focus()", "0 0 0" },
        // More than there is room for fills it, and stays.
        .{ "area(20, 400); t.select(); o.scrollTop = 150; t.focus()", "0 150 0" },
        // Two lines that are selected, backwards.
        .{ "area(20, 400); t.setSelectionRange(63, 72, 'backward'); t.focus()", "0 150 0" },
        .{ "area(20, 400); caret(70); t.focus({ preventScroll: true })", "0 0 0" },
        // Sideways.
        .{ "area(1, 20); t.outerHTML = '<input id=t style=\"width:600px;height:20px\">'; t = document.getElementById('t'); t.value = 'x'.repeat(50); caret(40); t.focus()", "0 0 250" },
        // A frame's page, and the page around it.
        .{ "area(1, 20); t.outerHTML = '<iframe id=t style=\"width:200px;height:400px;border:0\"></iframe>'; t = document.getElementById('t'); const d = t.contentDocument; d.body.style.margin = 0; d.body.innerHTML = `<textarea style=\"display:block;box-sizing:content-box;border:0;padding:0;margin:0;height:400px;font:10px/20px Ahem\">${lines(20)}</textarea>`; const own = d.body.firstChild; own.setSelectionRange(70, 70); own.focus()", "0 160 0" },
    }) |case| {
        const source, const expected = case;
        const code = try std.fmt.allocPrint(testing.allocator, "read(() => {{ {s} }})", .{source});
        defer testing.allocator.free(code);
        const got = try page.evaluate(code);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    // The window itself.
    try page.run("put(`<div id=o style=\"height:2000px\"></div><textarea id=t style=\"height:1500px\">${lines(75)}</textarea><div style=\"height:2000px\"></div>`); t.setSelectionRange(9999, 9999); t.focus();");
    const got = try page.evaluate("scrollY - (3490 - innerHeight / 2) + ' ' + t.scrollTop");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("0 0", got);
    try testing.expectEqual(0, failures);
}

test "focus() shows the selection of a text area that is larger than what the page shows of it" {
    try helpers.onFreshThread(places);
}
