//! The styles in a frame as the focus leaves the frame and comes back to it.
//!
//! What was focused in the frame stays its document's focused area, and activeElement there names it;
//! but no element in the frame is :focus or :focus-within while the page around it has the focus (HTML
//! 4.16.3, "the current focus chain of the top-level traversable"). A style is kept by what is
//! designated in its own document, which did not move, so nothing said that it is another.

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\document.body.innerHTML = '<input id=outside><iframe id=frame style="width: 300px; height: 200px"></iframe>';
    \\globalThis.D = frame.contentDocument;
    \\D.head.innerHTML = `<style>* { margin: 0; border: 0; padding: 0 } .box { height: 5px }
    \\  #around:focus-within { padding-top: 1px } input:focus + #next { height: 6px } #around:has(:focus) + #has { height: 7px } #host:focus { padding-top: 2px }</style>`;
    \\D.body.innerHTML = '<div id=around><input id=inside><p id=next class=box></p></div><p id=has class=box></p><div id=host></div>';
    \\globalThis.own = D.getElementById('host').attachShadow({ mode: 'open' }); own.innerHTML = '<input id=deep>';
    \\globalThis.read = (id, name) => frame.contentWindow.getComputedStyle(D.getElementById(id))[name];
    \\// The elements whose styles are those of the focus.
    \\globalThis.focused = () => [['around', 'paddingTop', '1px'], ['next', 'height', '6px'], ['has', 'height', '7px'], ['host', 'paddingTop', '2px']].filter(([id, name, value]) => read(id, name) === value).map(([id]) => id).join();
    \\globalThis.boxes = () => ['next', 'has'].map(id => D.getElementById(id).getBoundingClientRect().height).join();
;

fn expect(page: helpers.Page, question: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(question);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, expected, got)) return;
    std.debug.print("{s} is {s}, not {s}\n", .{ question, got, expected });
    return error.TestExpectedEqual;
}

fn walk(comptime laid_out: bool) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const inside = "around,next,has";
    for ([_][3][]const u8{
        .{ "D.getElementById('inside').focus()", inside, "6,7" },
        .{ "outside.focus()", "", "5,5" },
        .{ "D.getElementById('inside').focus()", inside, "6,7" },
        // What the frame had is what it has again.
        .{ "outside.focus()", "", "5,5" },
        .{ "frame.focus()", inside, "6,7" },
        .{ "outside.focus()", "", "5,5" },
        .{ "own.getElementById('deep').focus()", "host", "5,5" },
        .{ "outside.focus()", "", "5,5" },
        .{ "D.getElementById('inside').focus()", inside, "6,7" },
        .{ "D.activeElement.blur()", "", "5,5" },
    }) |step| {
        errdefer std.debug.print("{s}{s}\n", .{ step[0], if (laid_out) ", with a layout" else "" });
        try page.run(step[0]);
        if (laid_out) try expect(page, "boxes()", step[2]);
        try expect(page, "focused()", step[1]);
        if (laid_out) try expect(page, "boxes()", step[2]);
    }
}

test "what is around the focused element of a frame has the styles of the focus while the frame has it, in a page that was laid out or not" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try walk(false);
            try walk(true);
        }
    }.run);
}
