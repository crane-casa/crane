//! Lane bind621 (GitHub #1042): the text of a style sheet is made into its rules, one after the other, and into nothing else on the way.
//!
//! `replaceSync()`, a `<style>` and a `<link>` read a sheet's text by one parser. It made tokens of the text, a tree of rules of them with a block of
//! the heap for each name, selector and value, and then the rules that stay of that tree: 118,000 instructions for a sheet of three rules, Chrome's
//! 28,000.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// What the Browser's heap is asked for while this looks.
const Asked = struct {
    count: std.atomic.Value(usize) = .init(0),

    fn of(fixture: *Fixture, source: []const u8) !usize {
        const heap = fixture.browser.scope.existingHeapEngine() orelse return error.NoHeap;
        var self: Asked = .{};
        heap.setAllocObserver(.{ .context = &self, .on_alloc = note, .on_free = pass });
        defer heap.setAllocObserver(null);
        try fixture.expectOk(source);
        return self.count.load(.monotonic);
    }

    fn note(context: ?*anyopaque, _: runtime.heap.PartitionId, _: usize, _: usize) void {
        const self: *Asked = @ptrCast(@alignCast(context.?));
        _ = self.count.fetchAdd(1, .monotonic);
    }

    fn pass(_: ?*anyopaque, _: runtime.heap.PartitionId, _: usize) void {}
};

test "a sheet's text asks the heap for what its rules are made of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    for ([_]struct { usize, []const u8 }{
        // Each rule: itself with its selector and its declarations, and its selector's text.
        .{ 2, ".a { color: red }" },
        .{ 2, "#id{COLOR:Red;}" },
        .{ 2, "a.b > c:hover, d { top: 0; left: 0 !important; z-index: 3 }" },
        .{ 2, "/* one */ .a { /* two */ margin: 1px 2px; /* three */ }" },
        // A utility library names its classes after what they do: nine of ten of its rules have an escape in their selector.
        .{ 2, ".md\\\\:w-1\\\\/2:hover { width: 50% }" },
        // A third of Pico's rules have a `:not()`; what is in it, and in `:is()` and `:where()`, is in the rule's own block too.
        .{ 2, "a:not(.b, [c]):hover > d:is(e, .f) { color: red }" },
        .{ 2, ":where(.a, .b:not(:last-child)) p { top: 0 }" },
        // And what a component says of itself and of what is put into it.
        .{ 2, ":host(.a[b]) .c { top: 0 }" },
        .{ 2, "slot[name=d]::slotted(e.f) { top: 0 }" },
        // What a page has beside: colors are of the declaration, and a list of transforms, a text is a block more.
        .{ 2, ".a { color: rgba(1, 2, 3, .5); border-color: rgb(1 2 3) }" },
        .{ 3, ".a { transform: translate(1px, 2px) rotate(3deg) }" },
        .{ 2, ".a { *zoom: 1; -ms-nothing: x(1); color: red }" },
        // A group: the rule and what it is made of, for the ten in it.
        .{ 36, "@media (min-width: 10px) { .a { color: red } .b { color: red } .c { color: red } .d { color: red } .e { color: red } .f { color: red } .g { color: red } .h { color: red } .i { color: red } .j { color: red } }" },
    }) |row| {
        const blocks, const rule = row;
        var source: [700]u8 = undefined;
        const load = try std.fmt.bufPrint(&source, "globalThis.sheet ??= new CSSStyleSheet(); sheet.replaceSync(`{s}`.repeat(200)); sheet.cssRules.length === 200 ? 'ok' : 'no: ' + sheet.cssRules.length", .{rule});
        try fixture.expectOk(load);
        const asked = try Asked.of(&fixture, load);
        errdefer std.debug.print("{d} blocks for 200 of {s}\n", .{ asked, rule });
        // The text itself and the list of the rules, which grows.
        try testing.expect(asked < 200 * blocks + 60);
    }
}
