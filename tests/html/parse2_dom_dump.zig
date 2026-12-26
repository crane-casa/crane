//! parse2 (GitHub #651): one parse through the parser's DOM paths - DOMParser's, or the HTML
//! fragment parsing algorithm's with a context element - dumped node by node, for the tests
//! that hold one path to another (parse2_construction_site_test.zig, the conversion;
//! parse2_content_runs_test.zig, the tree builder token by token).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const dom_parser = html.dom_parser;
const loop_settle = @import("loop_settle.zig");

const Allocator = std.mem.Allocator;

pub fn onFreshThread(comptime exercise: fn () anyerror!void) !void {
    const Run = struct {
        fn run(failure: *?anyerror) void {
            exercise() catch |err| {
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

pub fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    return browser;
}

/// The page's end, after its microtask checkpoint and the tasks it queued, as a page parsed
/// from script has them: a parse inserts an SVG image element into a connected document,
/// whose insertion steps queue its fetch's update in a microtask holding the element - one a
/// Browser ending first never runs, and never frees (a pre-existing leak of the event loop's
/// end, not the parser's: GitHub #702, a queued microtask has no drop step). Once #702 lands
/// this is a plain `browser.deinit()`.
pub fn closePage(browser: *browser_mod.Browser) void {
    loop_settle.settle(browser) catch |err| std.log.err("settle: {s}", .{@errorName(err)});
    browser.deinit();
}

/// Every node under `root`, one line each, with each node's document as the index of the
/// first node it was the document of.
pub const Dumper = struct {
    allocator: Allocator,
    out: std.ArrayList(u8) = .empty,
    documents: std.ArrayList(*runtime.Instance) = .empty,

    pub fn deinit(self: *Dumper) void {
        self.out.deinit(self.allocator);
        self.documents.deinit(self.allocator);
    }

    pub fn documentIndex(self: *Dumper, node: *runtime.Instance) !usize {
        const document = (try interfaces.Node.get_ownerDocument(node)) orelse node;
        for (self.documents.items, 0..) |known, i| if (known == document) return i;
        try self.documents.append(self.allocator, document);
        return self.documents.items.len - 1;
    }

    fn string(self: *Dumper, node: *runtime.Instance, value: runtime.DOMString) !void {
        var owned = value;
        defer owned.deinit(runtime.allocatorOf(node));
        try self.out.print(self.allocator, "{f}", .{std.zig.fmtString(owned.asSlice())});
    }

    /// Fails unless each ID in the tree scope `scope`, a Document or a ShadowRoot, finds the first of the scope's elements that has it, in tree order
    /// (DOM 4.2.4 "getElementById()"), whatever the other parse finds.
    pub fn idsFindTheirElements(self: *Dumper, scope: *runtime.Instance) !void {
        var known: std.StringHashMapUnmanaged(void) = .empty;
        defer known.deinit(self.allocator);
        try self.idsBelowFindThem(scope, scope, &known);
    }

    fn idsBelowFindThem(self: *Dumper, scope: *runtime.Instance, parent: *runtime.Instance, known: *std.StringHashMapUnmanaged(void)) anyerror!void {
        var child = try interfaces.Node.get_firstChild(parent);
        while (child) |each| : (child = try interfaces.Node.get_nextSibling(each)) {
            if (try interfaces.Node.get_nodeType(each) != 1) continue;
            for (0..dom.element_attributes.count(each)) |i| {
                const attribute = dom.element_attributes.at(each, i) orelse continue;
                if (attribute.namespace != null or attribute.value.len == 0 or !std.mem.eql(u8, attribute.local_name, "id")) continue;
                if ((try known.getOrPut(self.allocator, attribute.value)).found_existing) continue;
                const found = switch (dom.tree_ordered_map.elementById(scope, attribute.value)) {
                    .unindexed => continue,
                    .found => |element| element,
                };
                if (found == each) continue;
                std.log.err("the ID \"{f}\" finds {s} in its tree scope", .{ std.zig.fmtString(attribute.value), if (found == null) "nothing" else "another element than its first" });
                return error.IdNotFound;
            }
            try self.idsBelowFindThem(scope, each, known);
        }
    }

    pub fn children(self: *Dumper, parent: *runtime.Instance, depth: usize) anyerror!void {
        var child = try interfaces.Node.get_firstChild(parent);
        while (child) |each| : (child = try interfaces.Node.get_nextSibling(each)) try self.dumpNode(each, depth);
    }

    pub fn dumpNode(self: *Dumper, instance: *runtime.Instance, depth: usize) anyerror!void {
        for (0..depth) |_| try self.out.appendSlice(self.allocator, "  ");
        const kind = try interfaces.Node.get_nodeType(instance);
        switch (kind) {
            1 => {
                const names = dom.node_creation.elementNames(instance) orelse return error.NoNames;
                try self.out.print(self.allocator, "<{s} {s}", .{ names.namespace orelse "-", names.local_name });
                for (0..dom.element_attributes.count(instance)) |i| {
                    const attribute = dom.element_attributes.at(instance, i) orelse continue;
                    try self.out.print(self.allocator, " {s}:{s}=\"{f}\"", .{ attribute.namespace orelse "", attribute.local_name, std.zig.fmtString(attribute.value) });
                }
                try self.out.print(self.allocator, "> @{d}\n", .{try self.documentIndex(instance)});
                if (instance.stateAs(interfaces.HTMLTemplateElement.State) != null) {
                    for (0..depth + 1) |_| try self.out.appendSlice(self.allocator, "  ");
                    const content = try interfaces.HTMLTemplateElement.get_content(instance);
                    try self.out.print(self.allocator, "content @{d}\n", .{try self.documentIndex(content)});
                    try self.children(content, depth + 2);
                }
                if (dom.shadow_hosts.rootForHost(instance)) |shadow| {
                    for (0..depth + 1) |_| try self.out.appendSlice(self.allocator, "  ");
                    try self.out.print(self.allocator, "#shadow-root @{d}\n", .{try self.documentIndex(shadow)});
                    try self.children(shadow, depth + 2);
                    try self.idsFindTheirElements(shadow);
                }
            },
            3, 8 => {
                try self.out.appendSlice(self.allocator, if (kind == 3) "\"" else "<!--");
                try self.string(instance, try interfaces.CharacterData.get_data(instance));
                try self.out.print(self.allocator, "{s} @{d}\n", .{ if (kind == 3) "\"" else "-->", try self.documentIndex(instance) });
            },
            7 => {
                try self.out.appendSlice(self.allocator, "<?");
                try self.string(instance, try interfaces.ProcessingInstruction.get_target(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.CharacterData.get_data(instance));
                try self.out.print(self.allocator, "?> @{d}\n", .{try self.documentIndex(instance)});
            },
            10 => {
                try self.out.appendSlice(self.allocator, "<!DOCTYPE ");
                try self.string(instance, try interfaces.DocumentType.get_name(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.DocumentType.get_publicId(instance));
                try self.out.append(self.allocator, ' ');
                try self.string(instance, try interfaces.DocumentType.get_systemId(instance));
                try self.out.print(self.allocator, "> @{d}\n", .{try self.documentIndex(instance)});
            },
            else => try self.out.print(self.allocator, "?{d}\n", .{kind}),
        }
        if (kind == 1) try self.children(instance, depth + 1);
    }
};

pub const Case = struct {
    data: []const u8,
    context: ?[]const u8 = null,
    scripting: bool = false,
    /// Whether `<template shadowrootmode>` makes a shadow root, as in a page and for setHTMLUnsafe().
    shadow_roots: bool = false,
    /// What the tree builder took in content runs.
    counts: ?*html.parser.ContentRunCounts = null,
};

/// The paths a parse can take: the old tree-then-convert pass; the construction site; and
/// the construction site with every token through the tree builder, no content run taken.
pub const Path = enum { conversion, site, site_token_by_token };

/// One parse through `path`, dumped (or the error it ended with).
pub fn build(allocator: Allocator, document: *runtime.Instance, case: Case, path: Path) ![]u8 {
    const ctx = document.ctx;
    const use_conversion = path == .conversion;
    const content_runs = path != .site_token_by_token;
    var dumper: Dumper = .{ .allocator = allocator };
    defer dumper.deinit();
    if (case.context) |context_text| {
        var namespace: []const u8 = "http://www.w3.org/1999/xhtml";
        var local_name = context_text;
        if (std.mem.indexOfScalar(u8, context_text, ' ')) |space| {
            namespace = if (std.mem.eql(u8, context_text[0..space], "svg")) "http://www.w3.org/2000/svg" else "http://www.w3.org/1998/Math/MathML";
            local_name = context_text[space + 1 ..];
        }
        const context = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned(namespace), runtime.DOMString.initInterned(local_name), .{ .was_passed = false, .value = undefined });
        defer dom.node_creation.destroyUninserted(context);
        const fragment = dom_parser.parseFragmentWith(ctx.allocator, ctx, case.data, context, .{ .use_conversion = use_conversion, .content_runs = content_runs, .run_counts = case.counts, .allow_declarative_shadow_roots = case.shadow_roots }) catch |err| {
            return std.fmt.allocPrint(allocator, "error {s}", .{@errorName(err)});
        };
        defer dom.node_creation.destroyUninserted(fragment);
        try dumper.children(fragment, 0);
    } else {
        const parsed = dom_parser.parseHTML(ctx.allocator, ctx, case.data, .{ .scripting_enabled = case.scripting, .allow_declarative_shadow_roots = case.shadow_roots, .use_conversion = use_conversion, .content_runs = content_runs, .run_counts = case.counts }) catch |err| {
            return std.fmt.allocPrint(allocator, "error {s}", .{@errorName(err)});
        };
        defer dom.node_creation.destroyUninserted(parsed);
        try dumper.out.print(allocator, "mode {s} @{d}\n", .{ @tagName(dom.document_internals.getMode(parsed) orelse .no_quirks), try dumper.documentIndex(parsed) });
        try dumper.children(parsed, 0);
        try dumper.idsFindTheirElements(parsed);
    }
    return dumper.out.toOwnedSlice(allocator);
}

pub const WriteOptions = struct {
    /// Splits the input at random between document.write() calls; null: one call.
    pieces: ?std.Random = null,
    content_runs: bool = true,
    counts: ?*html.parser.ContentRunCounts = null,
};

/// `input` through the live parser: document.open(), document.write() and document.close() on
/// a Document with no browsing context, where no script runs - as in `build`'s documents -
/// dumped as `build` dumps a document.
pub fn write(allocator: Allocator, page_document: *runtime.Instance, input: []const u8, options: WriteOptions) ![]u8 {
    const implementation = try interfaces.Document.get_implementation(page_document);
    const document = try interfaces.DOMImplementation.call_createHTMLDocument(implementation, .notPassed());
    defer dom.node_creation.destroyUninserted(document);
    // Reopened for `build`'s "allow declarative shadow roots".
    dom.document_internals.setAllowDeclarativeShadowRoots(document, false);
    _ = try interfaces.Document.call_open(document, .notPassed(), .notPassed());
    const parser: *html.scripted_parser.DocumentParser = dom.document_internals.getInternal(document).?.active_parser orelse return error.NoParser;
    parser.tree_builder.content_runs = options.content_runs;
    var at: usize = 0;
    while (at < input.len) {
        var end = if (options.pieces) |random| @min(input.len, at + random.intRangeAtMost(usize, 1, 60)) else input.len;
        while (end < input.len and input[end] & 0xC0 == 0x80) end += 1;
        try interfaces.Document.call_write(document, &.{.{ .domstring = runtime.DOMString.initInterned(input[at..end]) }});
        at = end;
    }
    if (options.counts) |counts| counts.* = parser.tree_builder.run_counts;
    try interfaces.Document.call_close(document);
    var dumper: Dumper = .{ .allocator = allocator };
    defer dumper.deinit();
    try dumper.out.print(allocator, "mode {s} @{d}\n", .{ @tagName(dom.document_internals.getMode(document) orelse .no_quirks), try dumper.documentIndex(document) });
    try dumper.children(document, 0);
    try dumper.idsFindTheirElements(document);
    return dumper.out.toOwnedSlice(allocator);
}
