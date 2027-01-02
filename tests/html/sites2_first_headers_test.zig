//! The first read of `response.headers`, and of `request.headers`, makes the Headers object of a list that its owner has (GitHub #2653). The steps that make it ask whether
//! the owner has a wrapper, which keeps the list: it has one, for script just read an attribute of it, and its own word says so. Nobody is to look for that in the caches of its
//! realm, once for each response whose headers a page reads.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

test "the first read of a response's or a request's headers looks for no wrapper" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try bind621_page.Fixture.start();
    defer fixture.stop();
    inline for (.{ "new Response('x', { headers: { a: 'b' } })", "new Request('http://headers.test/x', { headers: { a: 'b' } })" }) |made| {
        const read = comptime bind621_page.loopOf("const o = " ++ made ++ "; if (o.headers.get('a') === 'b' && o.headers === o.headers) k++;");
        // What the realm makes once is made.
        try fixture.expectOk(read);
        // (No collection comes in the counted reads: the end of an object asks for its wrapper too.)
        try fixture.collect();
        const searches = try fixture.counter("wrapper_searches");
        const answered = try fixture.counter("direct_member_calls");
        try fixture.expectOk(read);
        try testing.expect(try fixture.counter("direct_member_calls") - answered >= 200);
        errdefer std.debug.print("{s}\n", .{made});
        try testing.expectEqual(searches, try fixture.counter("wrapper_searches"));
    }
}

test "an event of the browser's that no script saw goes without a look for its wrapper" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try bind621_page.Fixture.start();
    defer fixture.stop();
    // (A click of a button that nobody hears, and the focus that goes from one field to another.)
    inline for (.{ "button.click();", "one.focus(); other.focus();" }) |fires| {
        const fire = comptime bind621_page.loopOf(fires ++ " k++;");
        try fixture.expectOk("for (const [name, tag] of [['button', 'button'], ['one', 'input'], ['other', 'input']]) globalThis[name] ??= document.body.appendChild(document.createElement(tag)); 'ok'");
        try fixture.expectOk(fire);
        try fixture.collect();
        const searches = try fixture.counter("wrapper_searches");
        try fixture.expectOk(fire);
        errdefer std.debug.print("{s}\n", .{fires});
        // Of the nodes they are fired at some are asked about: fewer than one for each.
        try testing.expect(try fixture.counter("wrapper_searches") - searches < 100);
    }
}
