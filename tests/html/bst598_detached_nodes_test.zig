//! Lane bst598 (GitHub #1230): what a declarative shadow root costs the nodes after it.
//!
//! The parser keeps the nodes that are in no tree in a list of its own: each element from when it is made until it is inserted, what the adoption
//! agency takes out, what a sanitizer keeps out - and the template of each declarative shadow root, for good. It went through that list for each
//! element that it made and each node that it inserted, so a page of web components rendered on the server, with a template in each, got slower with
//! every one: 84,000 instructions a root for the first 4,000, 140,000 for the next, where Chrome 160 takes 33,000 to 45,000.
//!
//! Held here, by the builder's own count: a node looks at no more entries when a thousand shadow roots stand before it than when ten do. And a node
//! that is on the list is not put there twice, nor one that is in the tree freed with it: the trees come out, and are freed, as before.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const html = @import("html");
const parser = html.parser;

/// `count` hosts with a declarative shadow root each, and content of their own.
fn hosts(count: usize) ![]u8 {
    const one = "<div><template shadowrootmode=open><p>in <i>it</i></p></template><b>of its own</b></div>";
    const page = try testing.allocator.alloc(u8, "<!doctype html><body>".len + one.len * count);
    @memcpy(page[0.."<!doctype html><body>".len], "<!doctype html><body>");
    for (0..count) |i| @memcpy(page["<!doctype html><body>".len + one.len * i ..][0..one.len], one);
    return page;
}

const Parsed = struct { looks: usize, roots: usize };

fn parse(markup: []const u8) !Parsed {
    var tokenizer = parser.Tokenizer.init(testing.allocator, markup);
    defer tokenizer.deinit();
    var builder = try parser.TreeBuilder.init(testing.allocator, &tokenizer);
    defer builder.deinit();
    builder.allow_declarative_shadow_roots = true;
    try builder.parse();
    var roots: usize = 0;
    var node = builder.detached_nodes;
    while (node) |entry| : (node = entry.detached_next) {
        if (entry.owns_declarative_shadow) roots += 1;
    }
    return .{ .looks = if (comptime builtin.mode == .debug) builder.detached_looks else 0, .roots = roots };
}

test "the declarative shadow roots of a page cost the nodes after them nothing" {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const few = try hosts(10);
    defer testing.allocator.free(few);
    const many = try hosts(1000);
    defer testing.allocator.free(many);
    const of_few = try parse(few);
    const of_many = try parse(many);
    try testing.expectEqual(@as(usize, 10), of_few.roots);
    try testing.expectEqual(@as(usize, 1000), of_many.roots);
    // Five elements a host. (Each is looked for when it is made and when it goes into the tree.)
    if (of_many.looks > 10 * 1000) std.debug.print("{d} entries looked at for 1,000 hosts, {d} for 10\n", .{ of_many.looks, of_few.looks });
    try testing.expect(of_many.looks <= 10 * 1000);
}

test "nodes that are taken out of the tree and put back, and templates that are none, are freed once" {
    for ([_][]const u8{
        // The adoption agency takes the block out, and puts it in elsewhere.
        "<!doctype html><body><b><p>x</b>y</p><a><div><a></a></div></a>",
        "<div><template shadowrootmode=open><b><p>x</b>y</p></template><b><p>x</b>y</p></div>",
        // The second template of a host, one in a table's row, and one of a mode that there is not.
        "<div><template shadowrootmode=open>one</template><template shadowrootmode=open><i>two</i></template></div>",
        "<table><tr><template shadowrootmode=open><td>x</template><td>y</table><div><template shadowrootmode=other>z</template></div>",
        // A frameset takes the body out.
        "<html><head></head><p></p><frameset><frame></frameset>",
        "<html><head></head><body><frameset><frame></frameset>",
    }) |markup| {
        errdefer std.debug.print("{s}\n", .{markup});
        _ = try parse(markup);
    }
}
