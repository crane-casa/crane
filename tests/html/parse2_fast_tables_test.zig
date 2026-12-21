//! parse2 (GitHub #651, widening the fast fragment parser, [ruling parse2-14]): the fast parser
//! takes tables - a table holding tbody, thead, tfoot or tr (a tbody implied before a tr
//! directly in it, and closed by "</table>" as "in table body" closes a section), a row
//! holding td and th, cells holding flow content, whitespace-only text between the parts - and
//! builds exactly the tree the full HTML fragment parsing algorithm builds; anything the "in
//! table" modes would fix up (foster parenting, an implied "</td>" or "</tr>", a caption or
//! a colgroup, a table part in a cell) still rejects.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const parser = html.parser;
const fast = parser.fast_fragment;
const TreeNode = parser.TreeNode;

fn print(out: *std.ArrayList(u8), allocator: std.mem.Allocator, node: *const TreeNode, depth: usize) std.mem.Allocator.Error!void {
    for (0..depth) |_| try out.appendSlice(allocator, "  ");
    switch (node.node_type) {
        .element => {
            try out.print(allocator, "<{s}", .{node.local_name orelse ""});
            for (node.attributes.toSlice()) |attribute| try out.print(allocator, " {s}=\"{s}\"", .{ attribute.name, attribute.value });
            try out.appendSlice(allocator, ">\n");
        },
        .text => try out.print(allocator, "\"{f}\"\n", .{std.zig.fmtString(node.text_content.toSlice())}),
        else => try out.appendSlice(allocator, "?\n"),
    }
    var child = node.first_child;
    while (child) |c| : (child = c.next_sibling) try print(out, allocator, c, depth + 1);
}

fn fullTree(allocator: std.mem.Allocator, context_name: []const u8, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const context = try TreeNode.initElement(allocator, context_name, .html);
    defer context.deinit();
    var result = try parser.parseFragment(allocator, context, input, .{});
    defer result.deinit();
    for (result.children) |child| try print(&out, allocator, child, 0);
    return out.toOwnedSlice(allocator);
}

fn fastTree(allocator: std.mem.Allocator, fast_parser: *fast.Parser, input: []const u8) !?[]u8 {
    if (!try fast_parser.parse(input)) return null;
    const root = try TreeNode.initElement(allocator, "html", .html);
    defer root.deinit();
    const made = try allocator.alloc(*TreeNode, fast_parser.nodes.items.len);
    defer allocator.free(made);
    for (fast_parser.nodes.items, made) |node, *out| {
        const tree_node = switch (node.kind) {
            .element => blk: {
                const element = try TreeNode.initElement(allocator, node.name(), .html);
                for (fast_parser.attributes.items[node.first_attribute..][0..node.attribute_count]) |attribute| try element.addAttribute(attribute.name, attribute.value, null);
                break :blk element;
            },
            .text => blk: {
                const text = try TreeNode.initText(allocator);
                try text.text_content.appendSlice(node.text);
                break :blk text;
            },
        };
        (if (node.parent == fast.Node.top_level) root else made[node.parent]).appendChild(tree_node);
        out.* = tree_node;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var child = root.first_child;
    while (child) |c| : (child = c.next_sibling) try print(&out, allocator, c, 0);
    return try out.toOwnedSlice(allocator);
}

/// True when the fast parser took `input` (and its tree is the full parser's).
fn compare(allocator: std.mem.Allocator, fast_parser: *fast.Parser, context: []const u8, input: []const u8) !bool {
    const fast_out = (try fastTree(allocator, fast_parser, input)) orelse return false;
    defer allocator.free(fast_out);
    const full_out = try fullTree(allocator, context, input);
    defer allocator.free(full_out);
    if (!std.mem.eql(u8, fast_out, full_out)) {
        std.log.err("the fast and full parsers disagree in context {s} on:\n{s}\n--- fast\n{s}--- full\n{s}", .{ context, input, fast_out, full_out });
        return error.TreesDiffer;
    }
    return true;
}

test "parse2: the fast fragment parser takes tables, a tbody implied before a row, and builds the full parser's tree" {
    var fast_parser = fast.Parser.init(testing.allocator);
    defer fast_parser.deinit();
    const taken = [_][]const u8{
        // The perf row's markup: a row directly in the table (an implied tbody), </table>
        // closing it.
        "<div class=\"post\"><table><tr><td>1</td><td>engine parser</td></tr></table></div>",
        "<table>\n  <tr>\n    <td>a</td>\n    <th scope=\"row\">b</th>\n  </tr>\n  <tr><td>c</td></tr>\n</table>",
        "<table><thead><tr><th>h</th></tr></thead><tbody><tr><td><p>x</p><table><tr><td>nested</td></tr></table></td></tr></tbody><tfoot><tr><td>f</td></tr></tfoot></table>",
        // An explicit tbody closed by </table>, and one closed by </tbody>.
        "<table><tbody><tr><td>x</td></tr></table>",
        "<table><tr><td>x</td></tr></tbody></table>",
        "<table></table><table> </table>",
    };
    for (taken) |input| {
        if (!try compare(testing.allocator, &fast_parser, "div", input)) {
            std.log.err("the fast parser rejected: {s}", .{input});
            return error.Rejected;
        }
    }
    const rejected = [_][]const u8{
        // Foster parenting: text or an element directly in a table part.
        "<table>x<tr><td>y</td></tr></table>",     "<table><div>x</div></table>",                   "<table><tr>&nbsp;<td>x</td></tr></table>",
        // An implied </td> or </tr>, a cell directly in a table, a caption, a colgroup.
        "<table><tr><td>a<td>b</td></tr></table>", "<table><tr><td>a</td></table>",                 "<table><td>x</td></table>",
        "<table><caption>c</caption></table>",     "<table><colgroup><col></colgroup></table>",
        // A table part in a cell, a table in a paragraph, a section in a section.
            "<table><tr><td><tr></td></tr></table>",
        "<p><table></table></p>",                  "<table><tbody><tbody></tbody></tbody></table>",
    };
    for (rejected) |input| try testing.expect(!try fast_parser.parse(input));
}

test "parse2: the fast fragment parser equals the full parser on 20,000 random tables" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_fast_tables_test: random tables through both parsers");
    const allocator = churn.allocator();
    var taken: usize = 0;
    var taken_rows: usize = 0;
    {
        var fast_parser = fast.Parser.init(allocator);
        defer fast_parser.deinit();
        var prng = std.Random.DefaultPrng.init(0x5eed_7ab1);
        const random = prng.random();
        const tags = [_][]const u8{ "table", "tbody", "thead", "tfoot", "tr", "td", "th", "div", "p", "b", "span", "caption", "col" };
        const texts = [_][]const u8{ "x", " ", "\n", "\t", "  \n ", "&amp;", "&nbsp;", "words here" };
        const contexts = [_][]const u8{ "div", "body", "span", "section" };
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (0..20_000) |_| {
            input.clearRetainingCapacity();
            var open: [10][]const u8 = undefined;
            var depth: usize = 0;
            for (0..random.intRangeAtMost(usize, 1, 16)) |_| {
                switch (random.intRangeLessThan(u8, 0, 10)) {
                    0...3 => {
                        // Mostly the part a well-formed table has next.
                        const parent = if (depth > 0) open[depth - 1] else "div";
                        const tag = if (random.intRangeLessThan(u8, 0, 4) != 0) next: {
                            if (std.mem.eql(u8, parent, "table")) break :next if (random.boolean()) "tr" else "tbody";
                            if (std.mem.eql(u8, parent, "tbody") or std.mem.eql(u8, parent, "thead") or std.mem.eql(u8, parent, "tfoot")) break :next "tr";
                            if (std.mem.eql(u8, parent, "tr")) break :next if (random.boolean()) "td" else "th";
                            break :next "table";
                        } else tags[random.intRangeLessThan(usize, 0, tags.len)];
                        try input.print(allocator, "<{s}>", .{tag});
                        if (depth < open.len and !std.mem.eql(u8, tag, "col")) {
                            open[depth] = tag;
                            depth += 1;
                        }
                    },
                    4...6 => if (depth > 0) {
                        depth -= 1;
                        // Sometimes leave a part's end tag out: "</table>" closes a section.
                        if (random.intRangeLessThan(u8, 0, 6) == 0 and depth > 0) depth -= 1;
                        try input.print(allocator, "</{s}>", .{open[depth]});
                    },
                    else => try input.appendSlice(allocator, texts[random.intRangeLessThan(usize, 0, texts.len)]),
                }
            }
            while (depth > 0) {
                depth -= 1;
                try input.print(allocator, "</{s}>", .{open[depth]});
            }
            if (try compare(allocator, &fast_parser, contexts[random.intRangeLessThan(usize, 0, contexts.len)], input.items)) {
                taken += 1;
                if (std.mem.indexOf(u8, input.items, "<tr>") != null) taken_rows += 1;
            }
        }
    }
    try churn.deinit();
    // The fuzzer reaches the fast path often, tables with rows included.
    try testing.expect(taken > 2_000);
    try testing.expect(taken_rows > 500);
}
