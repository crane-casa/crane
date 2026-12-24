//! The styles and the boxes in a frame as the focus leaves the frame and comes back to it.
//!
//! An element of a frame is :focus, and what is above it :focus-within, while it is in "the current
//! focus chain of the top-level traversable" (HTML 4.16.3): while the frame has the focus too. Where
//! the page around it takes the focus from the frame itself - it is inert, or hidden - what was
//! focused in it stays its document's focused area. A style is kept by what is designated in its own
//! document, which did not move, so nothing said that it is another; in a frame that was laid out the
//! elements themselves were marked, and there it was right.

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\document.body.innerHTML = '<input id=outside><iframe id=frame style="width: 300px; height: 200px"></iframe>';
    \\globalThis.D = frame.contentDocument;
    \\D.head.innerHTML = `<style>* { margin: 0; border: 0; padding: 0 } .box { height: 5px }
    \\  #around:focus-within { order: 1; padding-top: 1px } input:focus + #next { order: 1; height: 6px }
    \\  #around:has(:focus) + #has { order: 1; height: 7px } #host:focus { order: 1; padding-top: 2px }</style>`;
    \\D.body.innerHTML = '<div id=around><input id=inside><p id=next class=box></p></div><p id=has class=box></p><div id=host></div>';
    \\globalThis.own = D.getElementById('host').attachShadow({ mode: 'open' }); own.innerHTML = '<input id=deep>';
    \\// The elements whose styles are those of the focus, by a property for which nothing is laid out.
    \\globalThis.focused = () => ['around', 'next', 'has', 'host'].filter(id => frame.contentWindow.getComputedStyle(D.getElementById(id)).order === '1').join();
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
        // The frame itself loses it, and gets it again with what was focused in it.
        .{ "frame.inert = true", "", "5,5" },
        .{ "frame.inert = false", "", "5,5" },
        .{ "D.getElementById('inside').focus()", inside, "6,7" },
        // What boxes a frame has that is not shown is not asked.
        .{ "frame.hidden = true", "", "" },
        .{ "frame.hidden = false", "", "5,5" },
        .{ "own.getElementById('deep').focus()", "host", "5,5" },
        .{ "frame.inert = true", "", "5,5" },
        .{ "frame.inert = false", "", "5,5" },
        .{ "D.getElementById('inside').focus()", inside, "6,7" },
        .{ "D.activeElement.blur()", "", "5,5" },
    }) |step| {
        errdefer std.debug.print("{s}{s}\n", .{ step[0], if (laid_out) ", with a layout" else "" });
        try page.run(step[0]);
        // The update whose last part takes the focus from what cannot have it (HTML "focus fixup").
        try page.settle();
        const boxes = laid_out and step[2].len != 0;
        if (boxes) try expect(page, "boxes()", step[2]);
        try expect(page, "focused()", step[1]);
        if (boxes) try expect(page, "boxes()", step[2]);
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
