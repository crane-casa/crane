//! parse2 (GitHub #651, [ruling parse2-1] B2): the fixed costs around the parser's builds.
//!
//! Measured at main de59f6277 (Linux, release crane, two-point; wpt-results/lanes/parse2/
//! measure/): an insertAdjacentHTML of one small paragraph costs 65-69 k instructions, and
//! running its fast validation pass twice adds 6.9 k - most of it the pass's three list
//! allocations and frees (its nodes, attributes and decoded bytes), made again on every call.
//! A small fragment's lists now come from a scratch buffer on the caller's stack
//! (`fast_fragment.scratch_bytes`), as Blink's fast path keeps its small vectors inline
//! (html_document_parser_fastpath.cc, Vector<..., kInlineCapacity>).
//!
//! document.write's parser (html.scripted_parser) made each tree node with the general
//! allocator and freed each at its end - about 13 M of the 150 M a document.write of the
//! perf suite's 400 posts costs. Its tree nodes live until the tree builder's deinit anyway,
//! so they come from the builder's node arena now, as the fragment parser's and DOMParser's do.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const fast = html.parser.fast_fragment;
const browser_mod = @import("browser");
const dom = @import("dom");
const scripted_parser = html.scripted_parser;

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

test "parse2: the fast fragment parser validates an insertAdjacentHTML-sized fragment from its scratch, with no allocation" {
    var counting: Counting = .{ .parent = testing.allocator };
    var scratch: [fast.scratch_bytes]u8 align(16) = undefined;
    var first = std.heap.BufferFirstAllocator.init(&scratch, counting.allocator());
    var parser = fast.Parser.init(first.allocator());
    defer parser.deinit();
    // The perf suite's dom.insert-adjacent-html markup, and a list item of dom.inner-html-set's.
    try testing.expect(try parser.parse("<p class=\"x\">Paragraph <i>1234</i></p>"));
    try testing.expectEqual(@as(usize, 4), parser.nodes.items.len);
    try testing.expect(try parser.parse("<ul><li class=\"row r1\" data-id=\"1\"><a href=\"/item/1\">Item 1</a> <span class=\"price\">3.25</span> <b>&amp; more</b></li></ul>"));
    // ul, li, a, "Item 1", " ", span, "3.25", " ", b, "& more".
    try testing.expectEqual(@as(usize, 10), parser.nodes.items.len);
    if (counting.allocations != 0) std.log.err("validating two small fragments made {d} allocations", .{counting.allocations});
    try testing.expectEqual(@as(usize, 0), counting.allocations);
}

test "parse2: a fragment larger than the scratch still validates, from the fallback allocator" {
    var counting: Counting = .{ .parent = testing.allocator };
    var scratch: [fast.scratch_bytes]u8 align(16) = undefined;
    var first = std.heap.BufferFirstAllocator.init(&scratch, counting.allocator());
    var parser = fast.Parser.init(first.allocator());
    defer parser.deinit();
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    try markup.appendSlice(testing.allocator, "<ul>");
    for (0..100) |i| try markup.print(testing.allocator, "<li class=\"row r{d}\" data-id=\"{d}\"><a href=\"/item/{d}\">Item {d}</a></li>", .{ i % 5, i, i, i });
    try markup.appendSlice(testing.allocator, "</ul>");
    try testing.expect(try parser.parse(markup.items));
    // ul, then 100 of (li, a, text).
    try testing.expectEqual(@as(usize, 1 + 100 * 3), parser.nodes.items.len);
    try testing.expect(counting.allocations > 0);
}

fn onFreshThread(comptime exercise: fn () anyerror!void) !void {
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

fn scriptCreatedParserUsesNodeArena() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try page.runScript("document.open(); document.write('<!doctype html><body><ul><li>one<li>two')");
    const document = page.document_instance orelse return error.NoDocument;
    const parser: *scripted_parser.DocumentParser = dom.document_internals.getInternal(document).?.active_parser orelse return error.NoParser;
    try testing.expect(parser.tree_builder.node_arena != null);
    try page.runScript("document.write('</ul>'); document.close()");
    try testing.expect(dom.document_internals.getInternal(document).?.active_parser == null);
}

test "parse2: document.write's parser takes its tree nodes from the tree builder's node arena" {
    try onFreshThread(scriptCreatedParserUsesNodeArena);
}
