//! parse1 (GitHub #651, [rulings parse1-2] R1, [parse1-8] 5): the fast fragment parser
//! (src/html/parser/fast_fragment.zig) builds exactly the tree the full HTML fragment parsing
//! algorithm builds, for every input it takes - and takes the perf rows' markup.
//!
//! The comparison runs both on the same input and context: the fast parser's validated list
//! is turned into a tree of TreeNodes the way dom_parser.fastFragment turns it into DOM nodes
//! (a parent before its children, attributes in token order), and both trees are printed
//! with attributes in their order (an element's attribute order is observable). Inputs: every
//! html5lib tree-construction case's data (its own context for a fragment case, body for a
//! document case) and a seeded fuzzer over the fast parser's alphabet plus near misses.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const parser = html.parser;
const fast = parser.fast_fragment;
const TreeNode = parser.TreeNode;
const dom = @import("dom");

fn print(out: *std.ArrayList(u8), allocator: std.mem.Allocator, node: *const TreeNode, depth: usize) std.mem.Allocator.Error!void {
    for (0..depth) |_| try out.appendSlice(allocator, "  ");
    switch (node.node_type) {
        .element => {
            try out.print(allocator, "<{s}{s}", .{ switch (node.namespace) {
                .html => "",
                .svg => "svg ",
                .mathml => "math ",
            }, node.local_name orelse "" });
            for (node.attributes.toSlice()) |attribute| try out.print(allocator, " {s}{s}=\"{s}\"", .{ if (attribute.namespace) |ns| @tagName(ns) else "", attribute.name, attribute.value });
            try out.appendSlice(allocator, ">\n");
        },
        .text => try out.print(allocator, "\"{s}\"\n", .{node.text_content.toSlice()}),
        .comment => try out.print(allocator, "<!-- {s} -->\n", .{node.text_content.toSlice()}),
        else => try out.appendSlice(allocator, "?\n"),
    }
    var child = node.first_child;
    while (child) |c| : (child = c.next_sibling) try print(out, allocator, c, depth + 1);
}

/// The full parser's fragment, printed.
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

/// The fast parser's list as a tree, printed; null when it rejects the input.
fn fastTree(allocator: std.mem.Allocator, fast_parser: *fast.Parser, input: []const u8) !?[]u8 {
    if (!try fast_parser.parse(input)) return null;
    const root = try TreeNode.initElement(allocator, "html", .html);
    defer root.deinit();
    const made = try allocator.alloc(*TreeNode, fast_parser.nodes.items.len);
    defer allocator.free(made);
    for (fast_parser.nodes.items, made) |node, *out| {
        const tree_node = switch (node.kind) {
            .element => blk: {
                const element = try TreeNode.initElement(allocator, node.name, .html);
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

/// Compare the two on one input: true when the fast parser took it (and the trees agree).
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

fn listMarkup(allocator: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "<ul>");
    for (0..100) |i| try out.print(allocator, "<li class=\"row r{d}\" data-id=\"{d}\"><a href=\"/item/{d}\">Item {d}</a> <span class=\"price\">{d}.{d}</span> <b>&amp; more</b></li>", .{ i % 5, i, i, i, i % 10, i % 7 });
    try out.appendSlice(allocator, "</ul>");
    return out.toOwnedSlice(allocator);
}

test "parse1: the fast fragment parser takes the perf rows' markup and builds the full parser's tree" {
    var fast_parser = fast.Parser.init(testing.allocator);
    defer fast_parser.deinit();
    const list = try listMarkup(testing.allocator);
    defer testing.allocator.free(list);
    // dom.inner-html-set and dom.insert-adjacent-html: taken (the fast path engages).
    try testing.expect(try compare(testing.allocator, &fast_parser, "div", list));
    try testing.expect(try compare(testing.allocator, &fast_parser, "div", "<p class=\"x\">Paragraph <i>7</i></p>"));
    try testing.expect(fast_parser.nodes.items.len == 4);
    try testing.expect(try compare(testing.allocator, &fast_parser, "body", "<div id=a><h3><a href='/p'>x &lt; y &#x263A; &nbsp;</a></h3><br/><hr></div>"));
    try testing.expect(try compare(testing.allocator, &fast_parser, "li", "plain text & more"));
}

test "parse1: every element kind the fast parser makes was audited against the insertion hooks it skips while building" {
    // dom.mutation.appendParserBuilt leaves insert step 7.7 to the fragment's insertion in its
    // target; that is unobservable only for kinds whose insertion hooks do nothing while the
    // node is disconnected (the R2 audit, [ruling parse1-9]). A kind added to the fast parser
    // must be audited and listed there first.
    outer: for (fast.supported_names) |name| {
        for (dom.mutation.fast_parser_audited_kinds) |audited| {
            if (std.mem.eql(u8, name, audited)) continue :outer;
        }
        std.log.err("the fast parser makes {s}, which the insertion-hook audit does not list", .{name});
        return error.UnauditedKind;
    }
}

test "parse1: the fast fragment parser rejects what needs the tree builder's fix-ups" {
    var fast_parser = fast.Parser.init(testing.allocator);
    defer fast_parser.deinit();
    const rejected = [_][]const u8{
        "<table><tr><td>x</td></tr></table>", "<p><div>x</div></p>", "<a><a>x</a></a>",    "<li>x</li>",
        "<ul><div>x</div></ul>",              "<p>x",                "x</p>",              "<b><i>x</b></i>",
        "a &foo; b",                          "a\r\nb",              "a\x00b",             "<!-- c -->",
        "<my-el>x</my-el>",                   "<div is=x>y</div>",   "<p a=1 a=2>x</p>",   "<div/>",
        "<br></br>",                          "<img src=x>",         "<script>x</script>", "<p class=\"a\"id=b>x</p>",
        "<h1><h2>x</h2></h1>",                "&#0;",                "&#x80;",             "<span title='a&gt'>x</span>",
    };
    for (rejected) |input| {
        if (try fast_parser.parse(input)) {
            std.log.err("the fast parser took {s}", .{input});
            return error.TakenButShouldNotBe;
        }
    }
}

test "parse1: the fast fragment parser equals the full parser on every html5lib case it takes" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse1_fast_fragment_test: html5lib cases through both parsers");
    const allocator = churn.allocator();
    var taken: usize = 0;
    var seen: usize = 0;
    {
        var fast_parser = fast.Parser.init(allocator);
        defer fast_parser.deinit();
        var dir = try std.Io.Dir.cwd().openDir(testing.io, "tests/wpt/html/syntax/parsing/resources/", .{ .iterate = true });
        defer dir.close(testing.io);
        var it = dir.iterate();
        while (try it.next(testing.io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".dat")) continue;
            const text = try dir.readFileAlloc(testing.io, entry.name, allocator, .limited(4 << 20));
            defer allocator.free(text);
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, text, at, "#data\n")) |start| {
                const data_start = start + "#data\n".len;
                const data_end = std.mem.indexOfPos(u8, text, data_start, "\n#errors") orelse break;
                at = data_end;
                const data = text[data_start..data_end];
                // A fragment case's own context, when it is an HTML one; else body.
                var context: []const u8 = "body";
                const case_end = std.mem.indexOfPos(u8, text, data_end, "\n#data\n") orelse text.len;
                if (std.mem.indexOf(u8, text[data_end..case_end], "#document-fragment\n")) |offset| {
                    const name_start = data_end + offset + "#document-fragment\n".len;
                    const name_end = std.mem.indexOfScalarPos(u8, text, name_start, '\n') orelse text.len;
                    context = text[name_start..name_end];
                    if (std.mem.indexOfScalar(u8, context, ' ') != null) continue;
                    if (!fast.allowedContext(parser.tag_name_intern.tagId(context))) continue;
                }
                seen += 1;
                if (try compare(allocator, &fast_parser, context, data)) taken += 1;
            }
        }
    }
    try churn.deinit();
    std.log.info("parse1 fast fragment: {d} of {d} html5lib inputs taken", .{ taken, seen });
    try testing.expect(seen > 1000);
    // html5lib's cases are edge cases: most need the tree builder and are rejected. Each one
    // taken was compared above; some must be.
    if (taken == 0) std.log.err("the fast parser took none of {d} html5lib inputs", .{seen});
    try testing.expect(taken > 0);
}

test "parse1: the fast fragment parser equals the full parser on 20,000 random fragments" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse1_fast_fragment_test: random fragments through both parsers");
    const allocator = churn.allocator();
    var taken: usize = 0;
    {
        var fast_parser = fast.Parser.init(allocator);
        defer fast_parser.deinit();
        var prng = std.Random.DefaultPrng.init(0x5eed_0651);
        const random = prng.random();
        const tags = [_][]const u8{ "div", "p", "span", "a", "b", "i", "em", "strong", "ul", "ol", "li", "dl", "dt", "dd", "h1", "h3", "section", "code", "br", "hr", "wbr", "table", "td", "img", "button", "form", "nobr", "pre", "my-el", "DIV", "Span" };
        const texts = [_][]const u8{ "x", " ", "\n", "hello world", "&amp;", "&lt;b&gt;", "&#65;", "&#x1F600;", "&nbsp;", "& ", "&foo;", "&amp", "a\tb", "\x0c" };
        const attrs = [_][]const u8{ " class=\"c\"", " id=x", " data-k='v w'", " title=\"a&amp;b\"", " href=\"/p?q=1&r=2\"", " DIR=rtl", " hidden", " a=1 a=2", " is=x", " x=\"&#0;\"" };
        const contexts = [_][]const u8{ "div", "body", "p", "li", "span", "ul" };
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (0..20_000) |_| {
            input.clearRetainingCapacity();
            var open: [12][]const u8 = undefined;
            var depth: usize = 0;
            const steps = random.intRangeAtMost(usize, 1, 14);
            for (0..steps) |_| {
                switch (random.intRangeLessThan(u8, 0, 10)) {
                    0...3 => {
                        const tag = tags[random.intRangeLessThan(usize, 0, tags.len)];
                        try input.print(allocator, "<{s}", .{tag});
                        if (random.boolean()) try input.appendSlice(allocator, attrs[random.intRangeLessThan(usize, 0, attrs.len)]);
                        try input.appendSlice(allocator, if (random.intRangeLessThan(u8, 0, 12) == 0) "/>" else ">");
                        if (depth < open.len) {
                            open[depth] = tag;
                            depth += 1;
                        }
                    },
                    4...5 => if (depth > 0) {
                        // Mostly the matching end tag, sometimes another.
                        depth -= 1;
                        const name = if (random.intRangeLessThan(u8, 0, 8) == 0) tags[random.intRangeLessThan(usize, 0, tags.len)] else open[depth];
                        try input.print(allocator, "</{s}>", .{name});
                    },
                    else => try input.appendSlice(allocator, texts[random.intRangeLessThan(usize, 0, texts.len)]),
                }
            }
            while (depth > 0 and random.intRangeLessThan(u8, 0, 6) != 0) {
                depth -= 1;
                try input.print(allocator, "</{s}>", .{open[depth]});
            }
            const context = contexts[random.intRangeLessThan(usize, 0, contexts.len)];
            if (try compare(allocator, &fast_parser, context, input.items)) taken += 1;
        }
    }
    try churn.deinit();
    std.log.info("parse1 fast fragment: {d} of 20000 random fragments taken", .{taken});
    try testing.expect(taken > 1000);
}
