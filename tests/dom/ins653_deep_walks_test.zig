//! Walks over a tree that called themselves for each child, each in a tree deeper than the stack is long
//! (small_stack.zig): a page's script makes one with a loop of appendChild, and the stack overflowed at the first of these calls (GitHub #796).
//! - `option.text`, whose option holds more than text;
//! - `moveBefore`, whose moved tree is looked through for options.
//! A change of a shadow tree's sheets, which reaches every element of it: tests/html/ins653_deep_shadow_tree_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");
const small_stack = @import("small_stack.zig");

const Node = *runtime.Instance;
const base = real_nodes.baseOf;
const str = real_nodes.str;

const deep = small_stack.deep;

/// A chain of `div`s at least `deep` long, the last child of `parent`; the bottom one. Its copy is linked under its bottom,
/// and again, until it is as deep.
fn chainIn(nodes: *real_nodes.Nodes, document: Node, parent: Node) !Node {
    const top = try nodes.element(document, "div");
    _ = try interfaces.Node.call_appendChild(parent, top);
    var bottom = base(top);
    var depth: usize = 1;
    while (depth < deep) : (depth *= 2) {
        const copy = try interfaces.Node.call_cloneNode(top, .passed(true));
        _ = try interfaces.Node.call_appendChild(bottom.instance(), copy);
        while (bottom.firstChild()) |child| bottom = child;
    }
    return bottom.instance();
}

fn expectText(option: Node, wanted: []const u8) !void {
    var text = try interfaces.HTMLOptionElement.get_text(option);
    defer text.deinit(testing.allocator);
    try testing.expectEqualStrings(wanted, text.asSlice());
}

fn textOfADeepOption() !void {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const option = try nodes.element(document, "option");
    defer dom.node_creation.destroyUninserted(option);
    try expectText(option, "");
    _ = try interfaces.Node.call_appendChild(option, try nodes.text(document, " first"));
    const bottom = try chainIn(&nodes, document, option);
    // Under the bottom: a script whose text is no part of it, whatever is in it, and what follows the script.
    const script = try nodes.element(document, "script");
    _ = try interfaces.Node.call_appendChild(script, try nodes.text(document, " script"));
    _ = try interfaces.Node.call_appendChild(script, try nodes.element(document, "b"));
    _ = try interfaces.Node.call_appendChild(bottom, script);
    _ = try interfaces.Node.call_appendChild(bottom, try nodes.comment(document, " comment"));
    const bold = try nodes.element(document, "b");
    _ = try interfaces.Node.call_appendChild(bold, try nodes.text(document, " deep"));
    _ = try interfaces.Node.call_appendChild(bottom, bold);
    _ = try interfaces.Node.call_appendChild(option, try nodes.text(document, " last "));
    try expectText(option, "first deep last");
}

test "an option's text is read from a tree deeper than the stack is long, in tree order and without a script's" {
    try small_stack.on(textOfADeepOption);
}

fn aDeepTreeMoves() !void {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);
    const from = try nodes.element(document, "select");
    _ = try interfaces.Node.call_appendChild(html, from);
    const to = try nodes.element(document, "select");
    _ = try interfaces.Node.call_appendChild(html, to);
    const bottom = try chainIn(&nodes, document, from);
    const option = try nodes.element(document, "option");
    _ = try interfaces.Node.call_appendChild(bottom, option);
    try testing.expect(try interfaces.HTMLOptionElement.get_selected(option));
    try testing.expectEqual(@as(i32, -1), try interfaces.HTMLSelectElement.get_selectedIndex(to));
    try interfaces.ParentNode.call_moveBefore(to, base(from).firstChild().?.instance(), null);
    try testing.expectEqual(@as(i32, -1), try interfaces.HTMLSelectElement.get_selectedIndex(from));
    try testing.expectEqual(@as(i32, 0), try interfaces.HTMLSelectElement.get_selectedIndex(to));
}

test "a tree deeper than the stack is long is moved with the option at its bottom" {
    try small_stack.on(aDeepTreeMoves);
}
