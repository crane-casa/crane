//! What CSS writes on a page is in its accessibility tree as it is written there: the value of a counter, the number of a list item in its
//! counter style, the marks of a quotation by how deep it is and by its language (GitHub #1205). The tree had strings alone, a list item's
//! number by the attributes of HTML, and one pair of quotation marks.
//!
//! The tree is Chrome 159's, but for two names that have a counter in them: Accessible Name and Description Computation 1.2, 2.F.ii, has a
//! box's generated text in the name of its element, and Chrome leaves the counters out of both.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;

const page = "data:text/html;charset=utf-8,<!doctype html><title>T</title>" ++
    "<style>body { counter-reset: h } h2 { counter-increment: h } h2::before { content: %22Part %22 counter(h) %22: %22 } h2::after { content: counters(h, %22.%22) }" ++
    ".r li { list-style-type: upper-roman } .c { quotes: %22<<%22 %22>>%22 %22<%22 %22>%22 } .in { list-style-position: inside } .m li::marker { content: %22Q%22 counter(list-item) %22) %22 } .s li { list-style-type: %22- %22 }" ++
    ".own li { list-style-type: own } @counter-style own { system: cyclic; symbols: %22*%22 %22%2B%22; suffix: %22 %22 } .none { display: none } .alt::before { content: %22x%22 counter(h) / %22alt text%22 } .d li { list-style-type: lower-greek }</style>" ++
    "<h2>Start</h2><h2>Next</h2><ol reversed><li>one</li><li>two</li></ol><ol class=r start=4><li>four</li></ol><ol><li>a</li><ol><li>x</li></ol><li>b</li></ol>" ++
    "<p><q>out <q>in</q></q></p><p class=c><q>own</q></p><ol class=in start=7><li>seven</li></ol><ol class=m><li>eight</li></ol><ul class=s><li>nine</li></ul><ol class=own><li>ten</li><li>eleven</li></ol>" ++
    "<ul><li>twelve</li></ul><ol class=d><li>alpha</li></ol><p class=alt>thirteen</p><p lang=fr><q>quinze</q></p><a href=%23x><q>link</q></a><div class=none><h2>Hidden</h2></div>" ++
    "<details><summary>S</summary><h2>Closed</h2></details><h2>Last</h2>";

const want =
    \\heading "Part 1: Start1"
    \\ StaticText "Part "
    \\ StaticText "1"
    \\ StaticText ": "
    \\ StaticText "Start"
    \\ StaticText "1"
    \\heading "Part 2: Next2"
    \\ StaticText "Part "
    \\ StaticText "2"
    \\ StaticText ": "
    \\ StaticText "Next"
    \\ StaticText "2"
    \\list ""
    \\ listitem ""
    \\  ListMarker "2. "
    \\  StaticText "one"
    \\ listitem ""
    \\  ListMarker "1. "
    \\  StaticText "two"
    \\list ""
    \\ listitem ""
    \\  ListMarker "IV. "
    \\  StaticText "four"
    \\list ""
    \\ listitem ""
    \\  ListMarker "1. "
    \\  StaticText "a"
    \\ list ""
    \\  listitem ""
    \\   ListMarker "1. "
    \\   StaticText "x"
    \\ listitem ""
    \\  ListMarker "2. "
    \\  StaticText "b"
    \\paragraph ""
    \\ StaticText "“"
    \\ StaticText "out "
    \\ StaticText "‘"
    \\ StaticText "in"
    \\ StaticText "’"
    \\ StaticText "”"
    \\paragraph ""
    \\ StaticText "<<"
    \\ StaticText "own"
    \\ StaticText ">>"
    \\list ""
    \\ listitem ""
    \\  ListMarker "7. "
    \\  StaticText "seven"
    \\list ""
    \\ listitem ""
    \\  ListMarker "Q1) "
    \\  StaticText "eight"
    \\list ""
    \\ listitem ""
    \\  ListMarker "- "
    \\  StaticText "nine"
    \\list ""
    \\ listitem ""
    \\  ListMarker "* "
    \\  StaticText "ten"
    \\ listitem ""
    \\  ListMarker "+ "
    \\  StaticText "eleven"
    \\list ""
    \\ listitem ""
    \\  ListMarker "• "
    \\  StaticText "twelve"
    \\list ""
    \\ listitem ""
    \\  ListMarker "α. "
    \\  StaticText "alpha"
    \\paragraph ""
    \\ StaticText "alt text"
    \\ StaticText "thirteen"
    \\paragraph ""
    \\ StaticText "«"
    \\ StaticText "quinze"
    \\ StaticText "»"
    \\link "“link”"
    \\ StaticText "“"
    \\ StaticText "link"
    \\ StaticText "”"
    \\group ""
    \\ DisclosureTriangle "S"
    \\  StaticText "S"
    \\heading "Part 3: Last3"
    \\ StaticText "Part "
    \\ StaticText "3"
    \\ StaticText ": "
    \\ StaticText "Last"
    \\ StaticText "3"
    \\
;

const Reader = struct {
    nodes: std.StringHashMapUnmanaged(std.json.Value) = .empty,
    out: std.ArrayList(u8) = .empty,

    /// The objects under `node` that a client is shown, one a line, under the ones that they are in.
    fn show(self: *Reader, a: std.mem.Allocator, node: std.json.Value, depth: usize) !void {
        for (node.object.get("childIds").?.array.items) |id| {
            const child = self.nodes.get(id.string) orelse continue;
            var inside = depth;
            if (!child.object.get("ignored").?.bool) {
                const role = child.object.get("role").?.object.get("value").?.string;
                if (std.mem.eql(u8, role, "InlineTextBox")) continue;
                const name = if (child.object.get("name")) |name| name.object.get("value").?.string else "";
                try self.out.appendNTimes(a, ' ', depth);
                try self.out.print(a, "{s} \"{s}\"\n", .{ role, name });
                inside += 1;
            }
            try self.show(a, child, inside);
        }
    }
};

test "the accessibility tree has what CSS counts, the numbers of list items and the marks of a quotation" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    const nodes = (try h.call("Accessibility.getFullAXTree", "{}")).object.get("nodes").?;
    var reader: Reader = .{};
    for (nodes.array.items) |node| try reader.nodes.put(h.arena(), node.object.get("nodeId").?.string, node);
    try reader.show(h.arena(), nodes.array.items[0], 0);
    try testing.expectEqualStrings(want, reader.out.items);
}
