//! parse1 (GitHub #651): what the HTML parser costs per token and per node,
//! pinned where a count can pin it.
//!
//! Measured at the cost pin 5311e4cdee (Linux, release console, two-point
//! instruction counts; wpt-results/lanes/parse1/measure/): setting innerHTML
//! to a 100-item list costs 25.0 M instructions, 37% of it in the tokenizer.
//! The tokenizer handed each token to the tree builder BY VALUE - a Token
//! union about 720 bytes long, copied through four or five returns per token
//! (memcpy was 4.1-5.5 M of the 25 M) - and every tag, attribute, text run
//! and tree node allocated and freed on its own.
//!
//! Blink's tokenizer fills ONE reusable HTMLToken that the tree builder reads
//! (third_party/blink/renderer/core/html/parser/html_tokenizer.cc,
//! HTMLTokenizer::NextToken(SegmentedString&, HTMLToken&)); Gecko's calls the
//! tree builder's startTag(elementName, attributes) directly
//! (parser/html/nsHtml5Tokenizer.cpp, emitCurrentTagToken). Crane's tokens are
//! now small: a tag's name and attributes are spans of the tokenizer's own
//! buffers, reused from one tag to the next.

const std = @import("std");
const testing = std.testing;

const html = @import("html");
const parser = html.parser;
const TreeNode = parser.TreeNode;

/// An allocator that counts the allocations (and moving remaps) it passes on.
const Counting = struct {
    parent: std.mem.Allocator,
    allocations: usize = 0,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.allocations += 1;
        return self.parent.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(context));
        return self.parent.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        const moved = self.parent.rawRemap(memory, alignment, new_len, ret_addr);
        if (moved != null and moved.? != memory.ptr) self.allocations += 1;
        return moved;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.parent.rawFree(memory, alignment, ret_addr);
    }
};

/// The perf suite's dom.inner-html-set markup (tests/perf/workloads/innerhtml.html):
/// a 100-item list, each item a classed li with a data-id, a link, a price
/// span and a bold "& more" - about 1,000 nodes.
fn listMarkup(allocator: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "<ul>");
    for (0..100) |i| {
        try out.print(allocator, "<li class=\"row r{d}\" data-id=\"{d}\"><a href=\"/item/{d}\">Item {d}</a> <span class=\"price\">{d}.{d}</span> <b>&amp; more</b></li>", .{ i % 5, i, i, i, i % 10, i % 7 });
    }
    try out.appendSlice(allocator, "</ul>");
    return out.toOwnedSlice(allocator);
}

test "parse1: a token is a small value - the tokenizer lends the tree builder its token, it never copies 720 bytes" {
    // At the pin a Token was 720 bytes: a TagToken held its name and four
    // attributes inline (SmallStrings of 31 bytes, each beside an allocator).
    try testing.expect(@sizeOf(parser.Token) <= 64);
}

test "parse1: parsing a 1,000-node list allocates a bounded number of times, not once per tag, attribute and node" {
    const markup = try listMarkup(testing.allocator);
    defer testing.allocator.free(markup);
    var counting: Counting = .{ .parent = testing.allocator };
    const allocator = counting.allocator();
    const context = try TreeNode.initElement(testing.allocator, "div", .html);
    defer context.deinit();
    var result = try parser.parseFragment(allocator, context, markup, .{});
    defer result.deinit();
    // The tree is all there: 100 items under one list.
    try testing.expectEqual(@as(usize, 1), result.children.len);
    var items: usize = 0;
    var child = result.children[0].first_child;
    while (child) |c| : (child = c.next_sibling) items += 1;
    try testing.expectEqual(@as(usize, 100), items);
    // At the pin: one allocation or more for each tag name and attribute the
    // tokenizer built, each tree node, its attribute copies and its text.
    if (counting.allocations > 64) std.log.err("parsing the list made {d} allocations (bound 64)", .{counting.allocations});
    try testing.expect(counting.allocations <= 64);
}
