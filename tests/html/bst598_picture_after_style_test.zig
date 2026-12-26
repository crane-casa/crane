//! The layout hears of an element's style and of its picture apart (GitHub #1713). An image or an image button that has no picture is laid out in another way
//! than one whose picture is on its way: its text stands there, and the width and height that its style says do not apply. Its style says "nothing is another"
//! of that, which is the right answer, and a Debug build compares an element that says so with its box. The box is made again for what is told of the picture,
//! whichever of the two is read first, and until then it is no wrong answer that the element and the box differ.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// What else happens to an element whose picture was on its way when it was laid out, and does not come.
const Order = struct {
    /// Before anybody knows that it does not.
    before: []const u8 = "",
    /// In its error event.
    after: []const u8 = "",
};

fn run(comptime order: Order) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.other { color: red } input { padding: 0; border: 0 }</style>';
        \\const some = '<b>text </b><img alt="some text" style="width: 100px; height: 90px"><input type=image alt="some text" style="width: 100px; height: 90px">';
        \\document.body.innerHTML = `<div>${some}</div><div>${some}</div>`;
        \\const [told, fresh] = document.body.children, pictures = (of) => [...of.children].slice(1), sizes = (of) => pictures(of).map((e) => e.offsetWidth + 'x' + e.offsetHeight).join(' ');
        \\
    ++ "globalThis.before = (e) => { " ++ order.before ++ " }; globalThis.after = (e) => { " ++ order.after ++ " };" ++
        \\// No picture, which is known only once it was fetched.
        \\for (const of of [told, fresh]) for (const e of pictures(of)) e.src = 'data:image/png,no';
        \\for (const e of pictures(told)) e.onerror = () => { after(e); };
        \\globalThis.first = sizes(told);
        \\for (const e of pictures(told)) before(e);
        \\globalThis.answer = () => sizes(told) === sizes(fresh) ? 'the same' : `${sizes(told)}, and not ${sizes(fresh)}`;
    );
    // It was laid out while its picture was on its way.
    const first = try page.evaluate("first");
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("100x90 100x90", first);
    try page.settle();
    const answer = try page.evaluate("answer()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("the same", answer);
}

test "an image that gets another class and then has no picture is as large as one that never had another" {
    try helpers.onFreshThread(struct {
        fn ordered() !void {
            try run(.{ .before = "e.className = 'other';" });
        }
    }.ordered);
}

test "and one that has no picture and then gets another class" {
    try helpers.onFreshThread(struct {
        fn ordered() !void {
            try run(.{ .after = "e.className = 'other';" });
        }
    }.ordered);
}

test "and one that gets a class before and after, beside a text that goes and comes" {
    try helpers.onFreshThread(struct {
        fn ordered() !void {
            try run(.{ .before = "e.className = 'other'; e.parentNode.firstChild.hidden = true;", .after = "e.className = ''; e.parentNode.firstChild.hidden = false;" });
        }
    }.ordered);
}
