//! parse1 (GitHub #651): every html5lib tree-construction case in the WPT tree
//! (tests/wpt/html/syntax/parsing/resources/*.dat) through the engine-free
//! parser - the tokenizer and the tree builder over TreeNodes - with its tree
//! serialized the way the .dat files write it, and compared.
//!
//! The parser's speed work (tokens read by reference, tag names dispatched by
//! id, tree nodes from one arena per parse) must leave every tree exactly as
//! it was: this test pins all 1,800-odd cases at once, in seconds, where the
//! WPT runs of html/syntax/parsing take a pool window.
//!
//! The cases that fail today are listed in `known_failures` with their file
//! and index; the list only shrinks. A listed case that passes fails the test
//! too (take it off the list), and so does a case that fails and is not
//! listed. The scripted_*.dat files need script execution, which the
//! engine-free parser has none of: the WPT runs cover them.
//!
//! The format (html5lib-tests tree-construction/README.md): `#data`,
//! `#errors`, optionally `#new-errors`, `#document-fragment` (the context,
//! "svg path" or "math mi" for a foreign one), `#script-on` / `#script-off`,
//! and `#document` - one line per node, "| " and two spaces a level, an
//! element's attributes on the lines after it sorted by name, a template's
//! contents under a "content" line.

const std = @import("std");
const testing = std.testing;

const html = @import("html");
const parser = html.parser;
const Tokenizer = parser.Tokenizer;
const TreeBuilder = parser.TreeBuilder;
const TreeNode = parser.TreeNode;

const resources = "tests/wpt/html/syntax/parsing/resources/";

/// The cases the engine-free parser gets wrong today, as "<file>#<index>"
/// (the index counts the file's #data blocks from 0). Recorded at the cost
/// pin 5311e4cdee before any parser change; only ever shortened.
const known_failures = [_][]const u8{
    "plain-text-unsafe.dat#20", "search-element.dat#4", "template.dat#106", "template.dat#117",
    "tests19.dat#46",           "tests4.dat#1",         "webkit02.dat#44",  "webkit02.dat#45",
    "webkit02.dat#46",          "webkit02.dat#47",
};

const Case = struct {
    data: []const u8,
    fragment: ?[]const u8 = null,
    scripting: bool = false,
    expected: []const u8,
};

const directives = [_][]const u8{ "#data", "#errors", "#new-errors", "#document-fragment", "#script-on", "#script-off", "#document", "#description" };

fn isDirective(line: []const u8) bool {
    for (directives) |directive| if (std.mem.eql(u8, line, directive)) return true;
    return false;
}

/// The cases of one .dat file, in order. A case is a run of sections, each a
/// directive line and the lines up to the next directive line; `#document`
/// comes last and runs to the blank line before the next "#data" (a text
/// node may hold blank lines inside its quotes).
fn parseCases(allocator: std.mem.Allocator, text: []const u8) !std.ArrayList(Case) {
    var cases: std.ArrayList(Case) = .empty;
    errdefer cases.deinit(allocator);
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, "#data\n")) |data_at| {
        if (data_at != 0 and text[data_at - 1] != '\n') {
            at = data_at + 1;
            continue;
        }
        const next = std.mem.indexOfPos(u8, text, data_at + 1, "\n\n#data\n");
        const case_end = if (next) |n| n + 1 else text.len;
        const block = text[data_at..case_end];
        var case: Case = .{ .data = "", .expected = "" };
        var directive: []const u8 = "";
        var body_start: usize = 0;
        var pos: usize = 0;
        while (pos <= block.len) {
            const line_end = std.mem.indexOfScalarPos(u8, block, pos, '\n') orelse block.len;
            const line = block[pos..line_end];
            if (std.mem.eql(u8, directive, "#document")) {
                // The rest of the block, without the blank line that ends it.
                var rest = block[pos..];
                while (rest.len > 0 and rest[rest.len - 1] == '\n') rest = rest[0 .. rest.len - 1];
                case.expected = rest;
                break;
            }
            if (isDirective(line) or line_end == block.len) {
                const body_end = if (pos == 0) 0 else pos - 1;
                const body = if (body_end > body_start) block[body_start..body_end] else "";
                if (std.mem.eql(u8, directive, "#data")) case.data = body;
                if (std.mem.eql(u8, directive, "#document-fragment")) case.fragment = body;
                if (isDirective(line)) {
                    directive = line;
                    if (std.mem.eql(u8, line, "#script-on")) case.scripting = true;
                    body_start = line_end + 1;
                }
                if (line_end == block.len) break;
            }
            pos = line_end + 1;
        }
        try cases.append(allocator, case);
        at = case_end;
    }
    return cases;
}

fn indent(out: *std.ArrayList(u8), allocator: std.mem.Allocator, depth: usize) !void {
    try out.appendSlice(allocator, "| ");
    for (0..depth) |_| try out.appendSlice(allocator, "  ");
}

const DisplayAttribute = struct { name: []u8, value: []const u8 };

fn lessThan(_: void, a: DisplayAttribute, b: DisplayAttribute) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

fn serializeNode(out: *std.ArrayList(u8), allocator: std.mem.Allocator, node: *const TreeNode, depth: usize) std.mem.Allocator.Error!void {
    switch (node.node_type) {
        .document => {},
        .doctype => {
            try indent(out, allocator, depth);
            try out.appendSlice(allocator, "<!DOCTYPE ");
            try out.appendSlice(allocator, node.doctype_name orelse "");
            if (node.doctype_public_id != null or node.doctype_system_id != null) {
                try out.appendSlice(allocator, " \"");
                try out.appendSlice(allocator, node.doctype_public_id orelse "");
                try out.appendSlice(allocator, "\" \"");
                try out.appendSlice(allocator, node.doctype_system_id orelse "");
                try out.append(allocator, '"');
            }
            try out.appendSlice(allocator, ">\n");
        },
        .element => {
            try indent(out, allocator, depth);
            try out.append(allocator, '<');
            switch (node.namespace) {
                .html => {},
                .svg => try out.appendSlice(allocator, "svg "),
                .mathml => try out.appendSlice(allocator, "math "),
            }
            try out.appendSlice(allocator, node.local_name orelse "");
            try out.appendSlice(allocator, ">\n");
            const attributes = node.attributes.toSlice();
            const display = try allocator.alloc(DisplayAttribute, attributes.len);
            defer {
                for (display) |entry| allocator.free(entry.name);
                allocator.free(display);
            }
            for (attributes, display) |attribute, *entry| {
                entry.* = .{
                    .name = if (attribute.namespace) |ns|
                        try std.fmt.allocPrint(allocator, "{s} {s}", .{ @tagName(ns), attribute.name })
                    else
                        try allocator.dupe(u8, attribute.name),
                    .value = attribute.value,
                };
            }
            std.mem.sort(DisplayAttribute, display, {}, lessThan);
            for (display) |entry| {
                try indent(out, allocator, depth + 1);
                try out.appendSlice(allocator, entry.name);
                try out.appendSlice(allocator, "=\"");
                try out.appendSlice(allocator, entry.value);
                try out.appendSlice(allocator, "\"\n");
            }
            if (node.namespace == .html and node.hasTagName("template")) {
                try indent(out, allocator, depth + 1);
                try out.appendSlice(allocator, "content\n");
                try serializeChildren(out, allocator, node, depth + 2);
                return;
            }
        },
        .text => {
            try indent(out, allocator, depth);
            try out.append(allocator, '"');
            try out.appendSlice(allocator, node.text_content.toSlice());
            try out.appendSlice(allocator, "\"\n");
        },
        .comment => {
            try indent(out, allocator, depth);
            try out.appendSlice(allocator, "<!-- ");
            try out.appendSlice(allocator, node.text_content.toSlice());
            try out.appendSlice(allocator, " -->\n");
        },
        .processing_instruction => {
            try indent(out, allocator, depth);
            try out.appendSlice(allocator, "<?");
            try out.appendSlice(allocator, node.pi_target orelse "");
            try out.append(allocator, ' ');
            try out.appendSlice(allocator, node.text_content.toSlice());
            try out.appendSlice(allocator, "?>\n");
        },
    }
    try serializeChildren(out, allocator, node, depth + 1);
}

fn serializeChildren(out: *std.ArrayList(u8), allocator: std.mem.Allocator, node: *const TreeNode, depth: usize) std.mem.Allocator.Error!void {
    var child = node.first_child;
    while (child) |c| : (child = c.next_sibling) try serializeNode(out, allocator, c, depth);
}

/// The tree a case builds, in the .dat format (no trailing newline).
fn runCase(allocator: std.mem.Allocator, case: Case) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (case.fragment) |context_text| {
        // "svg path" / "math mi": a foreign context; else an HTML element.
        var namespace: parser.Namespace = .html;
        var local_name = context_text;
        if (std.mem.indexOfScalar(u8, context_text, ' ')) |space| {
            const prefix = context_text[0..space];
            namespace = if (std.mem.eql(u8, prefix, "svg")) .svg else if (std.mem.eql(u8, prefix, "math")) .mathml else .html;
            local_name = context_text[space + 1 ..];
        }
        const context = try TreeNode.initElement(allocator, local_name, namespace);
        defer context.deinit();
        var result = try parser.parseFragment(allocator, context, case.data, .{ .scripting_enabled = case.scripting });
        defer result.deinit();
        for (result.children) |child| try serializeNode(&out, allocator, child, 0);
    } else {
        var tokenizer = Tokenizer.init(allocator, case.data);
        defer tokenizer.deinit();
        var builder = try TreeBuilder.init(allocator, &tokenizer);
        defer builder.deinit();
        builder.scripting_enabled = case.scripting;
        try builder.parse();
        try serializeChildren(&out, allocator, builder.document, 0);
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] == '\n') _ = out.pop();
    return out.toOwnedSlice(allocator);
}

fn isKnownFailure(id: []const u8) bool {
    for (known_failures) |known| if (std.mem.eql(u8, known, id)) return true;
    return false;
}

test "parse1: every html5lib tree-construction case builds the tree its .dat file gives, except the known failures" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse1_html5lib_tree_test: every html5lib tree-construction case");
    const allocator = churn.allocator();
    var unexpected: usize = 0;
    var newly_passing: usize = 0;
    var total: usize = 0;
    var failed: usize = 0;
    // Every unlisted failure's id on one line at the end, so the launcher's
    // kept output names them all (it keeps a failing test's tail).
    var unexpected_ids: std.ArrayList(u8) = .empty;
    defer unexpected_ids.deinit(testing.allocator);
    {
        var dir = try std.Io.Dir.cwd().openDir(testing.io, resources, .{ .iterate = true });
        defer dir.close(testing.io);
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |name| allocator.free(name);
            names.deinit(allocator);
        }
        var walker = dir.iterate();
        while (try walker.next(testing.io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".dat")) continue;
            // Script execution: the engine-free parser runs none.
            if (std.mem.startsWith(u8, entry.name, "scripted_")) continue;
            try names.append(allocator, try allocator.dupe(u8, entry.name));
        }
        std.mem.sort([]u8, names.items, {}, struct {
            fn lt(_: void, a: []u8, b: []u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.lt);
        try testing.expect(names.items.len > 30);
        for (names.items) |name| {
            const text = try dir.readFileAlloc(testing.io, name, allocator, .limited(4 << 20));
            defer allocator.free(text);
            var cases = try parseCases(allocator, text);
            defer cases.deinit(allocator);
            for (cases.items, 0..) |case, index| {
                total += 1;
                var id_buf: [128]u8 = undefined;
                const id = try std.fmt.bufPrint(&id_buf, "{s}#{d}", .{ name, index });
                const actual = try runCase(allocator, case);
                defer allocator.free(actual);
                const passed = std.mem.eql(u8, actual, case.expected);
                if (!passed) failed += 1;
                const known = isKnownFailure(id);
                if (!passed and !known) {
                    unexpected += 1;
                    try unexpected_ids.print(testing.allocator, "\"{s}\", ", .{id});
                    std.log.err("{s} fails, unlisted.\n#data\n{s}\n#document-fragment {s}\n--- expected\n{s}\n--- actual\n{s}\n", .{ id, case.data, case.fragment orelse "(none)", case.expected, actual });
                } else if (passed and known) {
                    newly_passing += 1;
                    std.log.err("{s} passes: take it off known_failures", .{id});
                }
            }
        }
    }
    try churn.deinit();
    if (unexpected > 0) std.log.err("unlisted failures ({d}): {s}", .{ unexpected, unexpected_ids.items });
    std.log.info("parse1 html5lib: {d} cases, {d} fail ({d} listed)", .{ total, failed, known_failures.len });
    try testing.expect(total > 1500);
    try testing.expectEqual(@as(usize, 0), unexpected);
    try testing.expectEqual(@as(usize, 0), newly_passing);
}
