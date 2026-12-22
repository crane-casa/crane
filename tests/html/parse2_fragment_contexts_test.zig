//! parse2 (GitHub #651): the fast fragment parser takes a list's items parsed into the list and a
//! table's parts parsed into the table, the section or the row - `ul.innerHTML = "<li>..."`,
//! `tbody.insertAdjacentHTML("beforeend", "<tr>...")` - and builds exactly the tree the full HTML
//! fragment parsing algorithm builds for them. Red before: every one of them took the full parser.
//!
//! In the fragment case "reset the insertion mode appropriately" gives a table, a section and a row
//! their own insertion mode, and a cell "in body" (it is the last node). The stack holds the
//! parser's html element alone, which is special: an li, dt or dd under it closes nothing.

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
        .text => try out.print(allocator, "\"{s}\"\n", .{node.text_content.toSlice()}),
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

/// The fast parser's list, printed as `print` prints a tree; null when it does not take the input.
fn fastTree(allocator: std.mem.Allocator, fast_parser: *fast.Parser, context: []const u8, input: []const u8) !?[]u8 {
    if (comptime !@hasDecl(fast, "contextModel")) return error.OneContextAlone;
    const model = fast.contextModel(parser.tag_name_intern.tagId(context)) orelse return null;
    if (!try fast_parser.parseIn(input, model)) return null;
    const nodes = fast_parser.nodes.items;
    const depths = try allocator.alloc(usize, nodes.len);
    defer allocator.free(depths);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (nodes, depths) |*node, *depth| {
        depth.* = if (node.parent == fast.Node.top_level) 0 else depths[node.parent] + 1;
        for (0..depth.*) |_| try out.appendSlice(allocator, "  ");
        switch (node.kind) {
            .element => {
                try out.print(allocator, "<{s}", .{node.name()});
                for (fast_parser.attributes.items[node.first_attribute..][0..node.attribute_count]) |attribute| try out.print(allocator, " {s}=\"{s}\"", .{ attribute.name, attribute.value });
                try out.appendSlice(allocator, ">\n");
            },
            .text => try out.print(allocator, "\"{s}\"\n", .{node.text}),
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn compare(allocator: std.mem.Allocator, fast_parser: *fast.Parser, context: []const u8, input: []const u8) !bool {
    const fast_out = (try fastTree(allocator, fast_parser, context, input)) orelse return false;
    defer allocator.free(fast_out);
    const full_out = try fullTree(allocator, context, input);
    defer allocator.free(full_out);
    if (!std.mem.eql(u8, fast_out, full_out)) {
        std.log.err("the fast and full parsers disagree in context {s} on:\n{s}\n--- fast\n{s}--- full\n{s}", .{ context, input, fast_out, full_out });
        return error.TreesDiffer;
    }
    return true;
}

test "a list's items and a table's parts take the fast path in their own context, with the full parser's tree" {
    var fast_parser = fast.Parser.init(testing.allocator);
    defer fast_parser.deinit();
    const taken = [_][2][]const u8{
        .{ "ul", "<li class=a>one</li><li>two<ul><li>three</li></ul></li>" },
        .{ "ol", "\n<li>one</li>\n" },
        .{ "dl", "<dt>one</dt><dd>two</dd>" },
        .{ "div", "<li>one</li>text<dt>two</dt>" },
        .{ "table", "<tr><td>1</td></tr>" },
        .{ "table", "<thead><tr><th>1</th></tr></thead><tbody></tbody>" },
        .{ "tbody", "<tr><td>1</td><td><a href=\"/x\">2</a></td></tr>\n<tr></tr>" },
        .{ "thead", "<tr><th>1</th></tr>" },
        .{ "tfoot", " <tr><td><ul><li>x</li></ul></td></tr> " },
        .{ "tr", "<td>1</td><th>2</th>" },
        .{ "td", "one <b>two</b><p>three</p>" },
        .{ "th", "one" },
        // The end of the input closes what is open.
        .{ "div", "<p>one <b>two" },
        .{ "ul", "<li>one</li><li>two" },
        .{ "table", "<tbody><tr><td>1" },
    };
    for (taken) |case| if (!try compare(testing.allocator, &fast_parser, case[0], case[1])) {
        std.log.err("the fast parser does not take, in context {s}: {s}", .{ case[0], case[1] });
        return error.NotTaken;
    };
    // What the tree builder has to fix up is still its own.
    const rejected = [_][2][]const u8{
        .{ "ul", "<li>one<li>two" },       .{ "tbody", "<td>1</td>" },  .{ "tbody", "text" },
        .{ "tbody", "<div>x</div>" },      .{ "tr", "<tr></tr>" },      .{ "table", "<td>1</td>" },
        .{ "table", "x" },                 .{ "tr", "x" },              .{ "tbody", "</tbody><tr></tr>" },
        .{ "div", "<tr><td>x</td></tr>" }, .{ "select", "<li>x</li>" }, .{ "br", "x" },
    };
    for (rejected) |case| if (try fastTree(testing.allocator, &fast_parser, case[0], case[1])) |tree| {
        testing.allocator.free(tree);
        std.log.err("the fast parser took, in context {s}: {s}", .{ case[0], case[1] });
        return error.TakenButShouldNotBe;
    };
}

test "the fast fragment parser equals the full parser on 20,000 random fragments in list and table contexts" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_fragment_contexts_test: random fragments through both parsers");
    const allocator = churn.allocator();
    const contexts = [_][]const u8{ "ul", "ol", "dl", "table", "tbody", "thead", "tfoot", "tr", "td", "th", "div" };
    var taken: [contexts.len]usize = @splat(0);
    {
        var fast_parser = fast.Parser.init(allocator);
        defer fast_parser.deinit();
        var prng = std.Random.DefaultPrng.init(0x5eed_7ab1e);
        const random = prng.random();
        // Each context's own children first, so that many inputs are taken.
        const own = [contexts.len][]const []const u8{ &.{"li"}, &.{"li"}, &.{ "dt", "dd" }, &.{ "tr", "tbody", "thead" }, &.{"tr"}, &.{"tr"}, &.{"tr"}, &.{ "td", "th" }, &.{ "b", "p" }, &.{ "b", "p" }, &.{ "li", "dt", "dd", "p" } };
        const others = [_][]const u8{ "li", "dt", "dd", "tr", "td", "th", "tbody", "tfoot", "table", "ul", "dl", "div", "p", "b", "a", "br", "caption", "col", "select" };
        const texts = [_][]const u8{ " ", "\n", "x", "&amp;", " y " };
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (0..20_000) |_| {
            const c = random.uintLessThan(usize, contexts.len);
            input.clearRetainingCapacity();
            var open: [10][]const u8 = undefined;
            var depth: usize = 0;
            for (0..random.intRangeAtMost(usize, 1, 12)) |_| switch (random.uintLessThan(u8, 10)) {
                0...3 => {
                    // Under a table's part its own child, mostly.
                    const parent = if (depth == 0) contexts[c] else open[depth - 1];
                    const place = for (contexts, 0..) |name, i| {
                        if (std.mem.eql(u8, name, parent)) break own[i];
                    } else &others;
                    const names = if (random.uintLessThan(u8, 5) == 0) &others else place;
                    const tag = names[random.uintLessThan(usize, names.len)];
                    try input.print(allocator, "<{s}>", .{tag});
                    if (depth < open.len and !std.mem.eql(u8, tag, "br") and !std.mem.eql(u8, tag, "col")) {
                        open[depth] = tag;
                        depth += 1;
                    }
                },
                4...6 => if (depth > 0) {
                    depth -= 1;
                    try input.print(allocator, "</{s}>", .{if (random.uintLessThan(u8, 12) == 0) others[random.uintLessThan(usize, others.len)] else open[depth]});
                },
                else => try input.appendSlice(allocator, texts[random.uintLessThan(usize, texts.len)]),
            };
            while (depth > 0 and random.uintLessThan(u8, 8) != 0) {
                depth -= 1;
                try input.print(allocator, "</{s}>", .{open[depth]});
            }
            if (try compare(allocator, &fast_parser, contexts[c], input.items)) taken[c] += 1;
        }
    }
    try churn.deinit();
    for (contexts, taken) |context, n| if (n < 50) {
        std.log.err("only {d} random fragments were taken in context {s}", .{ n, context });
        return error.TooFewTaken;
    };
}
