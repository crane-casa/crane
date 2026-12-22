//! GitHub #740 (lane ins653): HTML "insert a character" step 5 appends to the Text the live DOM has
//! before the insertion location - to the data it has NOW. The live parser keeps, for the Text it
//! made last, the node, its slab generation and a copy of what it wrote; script that wrote into that
//! Text between two feeds (document.write, two network chunks) lost what it wrote, because the
//! parser appended to its copy and set the whole copy as the Text's data.
//!
//! - document.write twice, with script writing `data` or `textContent` in between.
//! - The tree builder alone, over a live text that changes between two feeds.
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html#insert-a-character

const std = @import("std");
const parser = @import("html").parser;
const helpers = @import("edges_node_holders_helpers.zig");

const TreeNode = parser.TreeNode;
const TreeBuilder = parser.TreeBuilder;
const InputStreamManager = parser.document_write.InputStreamManager;

fn parserAppendsToTheLiveText() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const frame = document.createElement('iframe');
        \\document.body.append(frame);
        \\const d = frame.contentDocument;
        \\for (const [name, write] of [
        \\  ['data', (p) => { p.firstChild.data = 'new'; }],
        \\  ['textContent', (p) => { p.textContent = 'new'; }],
        \\  ['nothing', () => {}],
        \\]) {
        \\  d.open();
        \\  d.write('<p>A');
        \\  write(d.querySelector('p'));
        \\  d.write('B');
        \\  d.write('C</p>');
        \\  d.close();
        \\  const want = name === 'nothing' ? 'ABC' : 'newBC';
        \\  const got = d.querySelector('p').textContent;
        \\  if (got !== want) throw new Error(name + ': ' + got);
        \\  if (d.querySelector('p').childNodes.length !== 1) throw new Error(name + ': more than one Text');
        \\}
    );
}

test "the live parser appends the next characters to the text script wrote" {
    try helpers.onFreshThread(parserAppendsToTheLiveText);
}

/// A live DOM of one Text, as the tree builder's adapter shows it.
const Live = struct {
    data: std.ArrayListUnmanaged(u8) = .empty,
    made: bool = false,

    fn of(context: ?*anyopaque) *Live {
        return @ptrCast(@alignCast(context.?));
    }

    fn created(node: *TreeNode, context: ?*anyopaque) void {
        if (node.node_type != .text) return;
        const self = of(context);
        node.dom_node = self;
        node.dom_generation = 1;
        node.dom_revoked = false;
        self.made = true;
        changed(node, context);
    }

    fn appended(_: *TreeNode, _: *TreeNode, _: ?*anyopaque) void {}

    fn changed(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.data.clearRetainingCapacity();
        self.data.appendSlice(std.testing.allocator, node.text_content.toSlice()) catch unreachable;
    }

    fn before(_: TreeBuilder.InsertionLocation, context: ?*anyopaque) parser.LiveTextBefore {
        const self = of(context);
        if (!self.made) return .none;
        return .{ .text = .{ .node = self, .generation = 1, .data = self.data.items } };
    }
};

test "the tree builder appends to the live text's own data, not to its copy of what it wrote" {
    const allocator = std.testing.allocator;
    var live: Live = .{};
    defer live.data.deinit(allocator);
    var stream = try InputStreamManager.init(allocator, "");
    stream.complete = false;
    stream.insertion_point = 0;
    var tokenizer = parser.Tokenizer.initWithStreamManager(allocator, &stream);
    stream.attach(&tokenizer);
    defer {
        stream.deinit();
        tokenizer.deinit();
    }
    var builder = try TreeBuilder.initWithStreamManager(allocator, &tokenizer, &stream);
    defer builder.deinit();
    builder.setDomAdapterCallbacks(&live, &Live.created, &Live.appended, &Live.changed);
    builder.setDomAdapterTextBeforeCallback(&Live.before);
    try stream.insert("<p>A");
    try builder.parse();
    try std.testing.expectEqualStrings("A", live.data.items);
    // Script, between two feeds.
    live.data.clearRetainingCapacity();
    try live.data.appendSlice(allocator, "new");
    try stream.insert("B&amp;");
    try builder.parse();
    try std.testing.expectEqualStrings("newB&", live.data.items);
    try stream.insert("C");
    try builder.parse();
    try std.testing.expectEqualStrings("newB&C", live.data.items);
    stream.complete = true;
    try builder.parse();
    try std.testing.expectEqualStrings("newB&C", live.data.items);
}
