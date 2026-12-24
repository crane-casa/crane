//! What a ResizeObserver and an IntersectionObserver ask of an element costs the call and the mark, and no more (GitHub #968):
//! `observe()`, `unobserve()` and `disconnect()` are direct members (src/webidl/codegen/direct_members.zig), and an element that
//! nobody observes any more ends as any other does (NodeBase.TracesHeld.observed; tests/html/node650_dead_wrappers_test.zig has the
//! ends).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const bind621_page = @import("bind621_page.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

const setup =
    \\globalThis.ro = new ResizeObserver(() => {}); globalThis.io = new IntersectionObserver(() => {}); globalThis.list = el.getClientRects(); 'ok'
;

test "an observer is told of an element with no bracket around the call, and of anything else by the generic one" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    inline for (.{
        .{ "ro.observe(el); k++;", 100 },                 .{ "ro.observe(span, undefined); k++;", 100 },                                   .{ "ro.unobserve(el); k++;", 100 },
        .{ "ro.disconnect(); k++;", 100 },                .{ "io.observe(el); k++;", 100 },                                                .{ "io.unobserve(el); k++;", 100 },
        .{ "io.disconnect(); k++;", 100 },                .{ "if (list.length < 2) k++;", 100 },                                           .{ "ro.observe(el, { box: 'border-box' }); k++;", 0 },
        .{ "ro.observe(el, {}); k++;", 0 },               .{ "try { ro.observe(text); } catch { k++; }", 0 },                              .{ "try { io.observe(null); } catch { k++; }", 0 },
        .{ "try { ro.unobserve(); } catch { k++; }", 0 }, .{ "try { ResizeObserver.prototype.observe.call(io, el); } catch { k++; }", 0 },
    }) |row| {
        errdefer std.debug.print("call: {s}\n", .{row[0]});
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(row[0]));
        try testing.expectEqual(@as(i64, row[1]), try fixture.counter("direct_member_calls") - before);
    }
}

fn whatIsHeard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a style="width: 50px; height: 20px; padding: 5px"></div><div id=b style="width: 60px; height: 20px"></div>';
        \\globalThis.heard = []; const size = (e) => e.target.id + ' ' + e.contentRect.width;
        \\globalThis.ro = new ResizeObserver((entries) => heard.push(entries.map(size).join())); globalThis.other = new ResizeObserver((entries) => heard.push('other ' + entries.map(size).join()));
        \\globalThis.io = new IntersectionObserver((entries) => heard.push('seen ' + entries.map((e) => e.target.id).join()));
        \\for (let i = 0; i < 3; i++) { ro.observe(a); ro.observe(b); } io.observe(b); other.observe(b); io.observe(b);
    );
    try page.settle();
    try expect(page, "heard.join('; ')", "a 50,b 60; other b 60; seen b");
    // One that is observed by two is still when one of them lets it go.
    try page.run("heard.length = 0; ro.unobserve(b); ro.unobserve(document.createElement('p')); b.style.width = '70px'; a.style.width = '55px';");
    try page.settle();
    try expect(page, "heard.join('; ')", "a 55; other b 70");
    try page.run("heard.length = 0; ro.disconnect(); other.disconnect(); io.disconnect(); a.style.width = '56px'; b.style.width = '71px';");
    try page.settle();
    try expect(page, "heard.join('; ')", "");
    // Again, by the box that it asks for.
    try page.run("ro.observe(a); ro.observe(a, { box: 'border-box' }); io.observe(a);");
    try page.settle();
    try expect(page, "heard.join('; ')", "a 56; seen a");
}

fn expect(page: helpers.Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, got);
}

test "an observer hears of what it observes now, whoever else does or did" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(whatIsHeard);
}
