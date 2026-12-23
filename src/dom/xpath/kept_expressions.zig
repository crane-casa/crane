//! The XPath expressions that a document was asked, compiled, by their text (GitHub #883). A script that reads a table asks `td[2]` at each
//! of its rows, and to compile that takes longer than to find the cell. Blink, WebKit and Gecko compile an evaluate()'s text each time
//! (XPathEvaluator::createExpression, Document::evaluate) and keep only what a page's createExpression() made.
//!
//! A text has one place, by its hash, and one that comes to a place in use takes it. An expression that a page's resolver was asked for is
//! never kept: the page is told of each evaluation, and may answer another namespace.
const std = @import("std");
const testing = std.testing;
const Compiled = @import("parser.zig").Compiled;
const attribute_values = @import("../attribute_values.zig");
const Allocator = std.mem.Allocator;

pub const KeptExpressions = struct {
    places: [count]?*Compiled = @splat(null),

    /// More than a script has in one loop, and few enough to have them all looked through at the end.
    const count = 64;
    /// A longer text is compiled each time: no loop asks it, and it would be kept with all that it says.
    const longest = 1024;

    /// `allocator` is the one they were kept with.
    pub fn deinit(self: *KeptExpressions, allocator: Allocator) void {
        for (&self.places) |*place| letGo(allocator, place);
    }

    /// The expression of `source`, if it is kept: until another is.
    pub fn find(self: *const KeptExpressions, source: []const u8) ?*const Compiled {
        const compiled = self.places[placeOf(source)] orelse return null;
        return if (attribute_values.sameText(compiled.source, source)) compiled else null;
    }

    /// Keeps `compiled`, whose owner this is from now on - or not, and then the caller still is: a longer one, one that a resolver was
    /// asked for, and any out of memory.
    pub fn keep(self: *KeptExpressions, allocator: Allocator, compiled: Compiled) ?*const Compiled {
        if (compiled.asked_resolver or compiled.source.len > longest) return null;
        const own = allocator.create(Compiled) catch return null;
        own.* = compiled;
        const place = &self.places[placeOf(compiled.source)];
        letGo(allocator, place);
        place.* = own;
        return own;
    }

    fn letGo(allocator: Allocator, place: *?*Compiled) void {
        const compiled = place.* orelse return;
        place.* = null;
        compiled.deinit();
        allocator.destroy(compiled);
    }

    fn placeOf(source: []const u8) usize {
        return @intCast(attribute_values.hashOf(source) % count);
    }
};

test "a text finds the expression that was kept for it, and one that takes its place frees it" {
    const allocator = testing.allocator;
    var kept: KeptExpressions = .{};
    defer kept.deinit(allocator);
    for (0..3) |_| for (0..3 * KeptExpressions.count) |i| {
        var buffer: [32]u8 = undefined;
        const source = try std.fmt.bufPrint(&buffer, "td[{d}]", .{i + 1});
        if (kept.find(source)) |compiled| {
            try testing.expectEqualStrings(source, compiled.source);
            continue;
        }
        const compiled = kept.keep(allocator, try .parse(allocator, source, null)).?;
        try testing.expectEqual(compiled, kept.find(source));
        try testing.expectEqualStrings(source, compiled.source);
        try testing.expectEqual(null, kept.find(source[0 .. source.len - 1]));
    };
}

test "a long text, one that a resolver was asked for, and one that there is no memory for stay their caller's" {
    const allocator = testing.allocator;
    var kept: KeptExpressions = .{};
    defer kept.deinit(allocator);
    var text: [KeptExpressions.longest + 1]u8 = @splat(' ');
    text[0] = '1';
    var long: Compiled = try .parse(allocator, &text, null);
    defer long.deinit();
    try testing.expectEqual(null, kept.keep(allocator, long));

    const Answers = struct {
        fn lookup(_: *anyopaque, prefix: []const u8, answer: Allocator) anyerror![]const u8 {
            return answer.dupe(u8, prefix);
        }
    };
    var context: u8 = 0;
    const resolver: @import("parser.zig").Resolver = .{ .context = &context, .lookup = Answers.lookup };
    var asked: Compiled = try .parse(allocator, "a/x:b", resolver);
    defer asked.deinit();
    try testing.expect(asked.asked_resolver);
    try testing.expectEqual(null, kept.keep(allocator, asked));
    // One that had no question for it is kept.
    try testing.expect(kept.keep(allocator, try .parse(allocator, "a/b", resolver)) != null);

    var failing: testing.FailingAllocator = .init(allocator, .{ .fail_index = 0 });
    var other: Compiled = try .parse(allocator, "a/c", null);
    defer other.deinit();
    try testing.expectEqual(null, kept.keep(failing.allocator(), other));
}
