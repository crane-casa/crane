//! Lane bind621 (GitHub #1042): a sheet that arrives is read for its @import rules, which stand before all others: no further than those.
const std = @import("std");
const testing = std.testing;
const css = @import("css");

test "a sheet is read for its @import rules up to the rule that ends them, and that one is not read either" {
    // The blocks of what is read are counted in memory, and there is none here.
    const none = testing.failing_allocator;
    for ([_][]const u8{
        "a { b: c(d) }",
        "a { c: d } @import 'x.css';",
        "@charset \"utf-8\"; a { b: c }",
        "@layer base, page; a { b: c }",
        "@layer base { a { b: c } } @import 'x.css';",
        "@media print { a { b: c } } @import 'x.css';",
        "@font-face { src: url(x) }",
        "<!-- a { b: c } -->",
        "a",
        "",
    }) |text| {
        const requests = css.import_rules.importRequests(none, text, keepsAll) catch |err| {
            std.debug.print("read further than its @imports: {s}\n", .{text});
            return err;
        };
        defer css.import_rules.freeRequests(none, requests);
        try testing.expectEqual(@as(usize, 0), requests.len);
    }
    // Whether a rule is dropped is said by its selector, so that is read, and here has a bracket to count; its block is not.
    var one: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 1 });
    const requests = try css.import_rules.importRequests(one.allocator(), "a[b] { c: d(e) } @import 'x.css';", keepsAll);
    defer css.import_rules.freeRequests(one.allocator(), requests);
    try testing.expectEqual(@as(usize, 0), requests.len);
}

test "an @import with a block is dropped, and the next one is found behind it" {
    const urls = try css.import_rules.importUrls(testing.allocator, "@import 'a.css'; @import 'b.css' { c { d: e(f) } } @layer g; @import url(h.css) layer(i); @layer j { @import 'k.css'; } @import 'l.css';");
    defer css.import_rules.freeUrls(testing.allocator, urls);
    try testing.expectEqual(@as(usize, 2), urls.len);
    try testing.expectEqualStrings("a.css", urls[0]);
    try testing.expectEqualStrings("h.css", urls[1]);
}

fn keepsAll(_: std.mem.Allocator, _: []const u8) std.mem.Allocator.Error!bool {
    return false;
}
