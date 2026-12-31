//! parse2 (GitHub #651, widening the fast fragment parser): the fast parser takes every named
//! character reference that ends in ";" - "&mdash;", "&hellip;", "&copy;", a two-code-point
//! one - in text and in attribute values, and builds exactly the tree the full HTML fragment
//! parsing algorithm builds for them; a reference whose match depends on what follows (a
//! legacy name with no ";"), or a name the table does not have, still rejects.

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

test "parse2: the fast fragment parser takes every named character reference that ends in ';', in text and attributes" {
    var fast_parser = fast.Parser.init(testing.allocator);
    defer fast_parser.deinit();
    const taken = [_][]const u8{
        "<p>a &mdash; b</p>",
        "<div title=\"&copy; 2026 &hellip;\">x&hellip;</div>",
        // Two code points (U+2242 U+0338), and the longest name there is.
        "<span>&NotEqualTilde; &CounterClockwiseContourIntegral;</span>",
        // A legacy name WITH its ";", and one at the input's end.
        "<b>&not; &amp; &AMP;</b>&copy;",
        // The 400-post markup's text.
        "<div class=\"post\" id=\"p0\"><h3><a href=\"/post/0\">engine parser</a></h3><p>layout <em>cache</em> &mdash; render</p><ul><li>a</li><li>b</li></ul></div>\n",
    };
    for (taken) |input| {
        if (!try compare(testing.allocator, &fast_parser, "div", input)) {
            std.log.err("the fast parser rejected: {s}", .{input});
            return error.Rejected;
        }
    }
    // Still rejected: a legacy name with no ";" (its match depends on what follows), a name
    // the table does not have, a ";" past the longest name's reach.
    const rejected = [_][]const u8{
        "<p>&not it</p>",                                    "<p>&notit;</p>", "<a href=\"?a=1&copy=2\">x</a>", "<p>&mdash</p>", "<p>&foo;</p>",
        "<p>&aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;</p>",
    };
    for (rejected) |input| try testing.expect(!try fast_parser.parse(input));
}

test "parse2: the fast fragment parser equals the full parser on 20,000 random fragments full of character references" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_fast_widen_test: random references through both parsers");
    const allocator = churn.allocator();
    var taken: usize = 0;
    {
        var fast_parser = fast.Parser.init(allocator);
        defer fast_parser.deinit();
        var prng = std.Random.DefaultPrng.init(0x5eed_0b05);
        const random = prng.random();
        const tags = [_][]const u8{ "div", "p", "span", "a", "b", "em", "ul", "li", "h3", "br" };
        const texts = [_][]const u8{
            "x",         " ",       "&mdash;", "&hellip;", "&copy;",          "&nbsp;",      "&amp;",       "&lt;",
            "&not;",     "&notin;", "&notit;", "&not",     "&NotEqualTilde;", "&ThinSpace;", "&#x2014;",    "&foo;",
            "&AMP;",     "&amp",    "&;",      "&#;",      "&Aacute;",        "&aacute",     "&zwnj;&zwj;", "&",
            "&lt;b&gt;", "&fjlig;",
        };
        // In attribute values too, with the legacy rule (13.2.5.73: a name with no ";" before
        // "=" or an alphanumeric stays as written): "&copy=2", "a&notb", "&amp" at the end.
        const attrs = [_][]const u8{ " title=\"&mdash;\"", " title=\"a&copy;b\"", " href=\"?q=1&copy=2\"", " data-x=\"&not;&notit;\"", " alt=\"&hellip;&\"", " v=\"&amp\"", " q=\"a&notb\"", " r=\"&lt;&gtx\"" };
        const contexts = [_][]const u8{ "div", "body", "p", "span" };
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (0..20_000) |_| {
            input.clearRetainingCapacity();
            var open: [8][]const u8 = undefined;
            var depth: usize = 0;
            for (0..random.intRangeAtMost(usize, 1, 12)) |_| {
                switch (random.intRangeLessThan(u8, 0, 10)) {
                    0...2 => {
                        const tag = tags[random.intRangeLessThan(usize, 0, tags.len)];
                        try input.print(allocator, "<{s}", .{tag});
                        if (random.boolean()) try input.appendSlice(allocator, attrs[random.intRangeLessThan(usize, 0, attrs.len)]);
                        try input.append(allocator, '>');
                        if (!std.mem.eql(u8, tag, "br") and depth < open.len) {
                            open[depth] = tag;
                            depth += 1;
                        }
                    },
                    3...4 => if (depth > 0) {
                        depth -= 1;
                        try input.print(allocator, "</{s}>", .{open[depth]});
                    },
                    else => try input.appendSlice(allocator, texts[random.intRangeLessThan(usize, 0, texts.len)]),
                }
            }
            while (depth > 0) {
                depth -= 1;
                try input.print(allocator, "</{s}>", .{open[depth]});
            }
            if (try compare(allocator, &fast_parser, contexts[random.intRangeLessThan(usize, 0, contexts.len)], input.items)) taken += 1;
        }
    }
    try churn.deinit();
    // The fuzzer reaches the fast path often: most inputs whose references all end in ";".
    try testing.expect(taken > 2_000);
}

/// Whether the fast parser takes `<name>x</name>` with `after` behind it, as one element of
/// that name with its text.
fn takesName(fast_parser: *fast.Parser, name: []const u8, after: []const u8) !bool {
    const input = try std.fmt.allocPrint(testing.allocator, "<{s}>x</{s}>{s}", .{ name, name, after });
    defer testing.allocator.free(input);
    if (!try fast_parser.parse(input)) return false;
    try testing.expectEqual(@as(usize, if (after.len == 0) 2 else 3), fast_parser.nodes.items.len);
    try testing.expect(std.ascii.eqlIgnoreCase(name, fast_parser.nodes.items[0].name()));
    try testing.expectEqualStrings("x", fast_parser.nodes.items[1].text);
    return true;
}

test "parse2: a tag name read as a word is the name: any byte in place of any of its bytes" {
    var fast_parser: fast.Parser = .init(testing.allocator);
    defer fast_parser.deinit();
    var taken: usize = 0;
    for (fast.supported_names) |name| {
        var changed: [16]u8 = undefined;
        const bytes = changed[0..name.len];
        // Next to the input's end a name is read a byte at a time.
        for ([_][]const u8{ "", "more text after it" }) |after| {
            for (0..name.len) |at| for (0..256) |byte| {
                @memcpy(bytes, name);
                bytes[at] = @intCast(byte);
                // The bytes that end a name, and make other markup of the rest.
                switch (bytes[at]) {
                    '\t', '\n', 0x0C, ' ', '/', '>', 0, '\r' => continue,
                    else => {},
                }
                var lower: [16]u8 = undefined;
                const known = for (fast.supported_names) |other| {
                    if (std.mem.eql(u8, other, std.ascii.lowerString(&lower, bytes))) break true;
                } else false;
                // A name the parser takes at the top (no li, no table part, no void element).
                // And a custom element's, which has a hyphen behind a letter, and no upper-case letter: those are ASCII letters, digits,
                // "_" and "." here.
                const custom = for (bytes) |c| {
                    if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and std.mem.indexOfScalar(u8, "-_.", c) == null) break false;
                } else std.ascii.isLower(bytes[0]) and std.mem.indexOfScalar(u8, bytes, '-') != null;
                const expected = custom or (known and try takesName(&fast_parser, lower[0..name.len], after));
                const actual = try takesName(&fast_parser, bytes, after);
                if (actual != expected) {
                    std.log.err("<{f}>: taken {}, expected {}", .{ std.zig.fmtString(bytes), actual, expected });
                    return error.WrongName;
                }
                taken += @intFromBool(actual);
            };
        }
    }
    // Each name itself, in both cases, at every place: most of them are taken.
    try testing.expect(taken > 2 * fast.supported_names.len);
}
