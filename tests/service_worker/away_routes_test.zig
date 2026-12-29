//! A service worker's router rules, as they cross to the browser's process (src/service_worker/away_routes.zig, GitHub #691).

const std = @import("std");
const testing = std.testing;
const ipc = @import("ipc");
const urlpattern = @import("urlpattern");
const sw = @import("service_worker");
const router = sw.router;
const pattern_ops = sw.add_routes.pattern_ops;
const WireRule = sw.away_routes.WireRule;

/// `rules` as another process has them. OWNED.
fn cross(allocator: std.mem.Allocator, rules: []const router.Rule, handles_fetch: bool) ![]router.Rule {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const bytes = try ipc.wire.encode(arena.allocator(), []const WireRule, try WireRule.allOf(arena.allocator(), rules));
    return WireRule.makeAll(allocator, try ipc.wire.decode(bytes, arena.allocator(), []const WireRule), handles_fetch);
}

fn matches(context: ?*anyopaque, pattern: *anyopaque, url: []const u8) bool {
    _ = context;
    return sw.add_routes.patternMatches(testing.allocator, pattern, url);
}

test "a worker's rules cross whole" {
    const a = testing.allocator;
    var pattern = try urlpattern.URLPattern.create(a, null, .{ .init = .{ .pathname = "/a/:rest" } }, .{ .ignore_case = true });
    defer pattern.deinit(a);
    var inner: router.Condition = .{ .method = @constCast("put") };
    var any = [_]router.Condition{ .{ .url_pattern = &pattern, .mode = .cors }, .{ .not = &inner } };
    const rules = [_]router.Rule{
        .{ .condition = .{ .destination = @constCast("image"), .running_status = .running }, .source = .fetch_event },
        .{ .condition = .{ .any_of = &any }, .source = .{ .cache = @constCast("v1") } },
        .{ .condition = .{ .method = @constCast("PUT") }, .source = .{ .cache = null } },
    };
    const there = try cross(a, &rules, true);
    defer router.freeRules(a, there, pattern_ops);
    try testing.expectEqual(rules.len, there.len);
    const Case = struct { request: router.RequestFacts, running: bool = false, source: ?usize };
    for ([_]Case{
        .{ .request = .{ .url = "https://a.test/x", .method = "PUT", .mode = .no_cors, .destination = .image }, .running = true, .source = 0 },
        .{ .request = .{ .url = "https://a.test/x", .method = "PUT", .mode = .no_cors, .destination = .image }, .source = 2 },
        .{ .request = .{ .url = "https://a.test/A/x", .method = "PUT", .mode = .cors, .destination = .empty }, .source = 1 },
        .{ .request = .{ .url = "https://a.test/a/x/y", .method = "PUT", .mode = .cors, .destination = .empty }, .source = 2 },
        .{ .request = .{ .url = "https://a.test/b", .method = "GET", .mode = .no_cors, .destination = .empty }, .source = 1 },
    }) |case| {
        for ([_][]const router.Rule{ &rules, there }) |its| {
            const found = router.getRouterSource(its, case.running, case.request, .{ .matches = matches }).?;
            try testing.expectEqual(&its[case.source.?].source, found);
        }
    }
    try testing.expectEqualStrings("v1", there[1].source.cache.?);
    try testing.expectEqual(null, there[2].source.cache);
    try testing.checkAllAllocationFailures(a, struct {
        fn run(own: std.mem.Allocator, given: []const router.Rule) !void {
            router.freeRules(own, try cross(own, given, true), pattern_ops);
        }
    }.run, .{@as([]const router.Rule, &rules)});
}

test "rules that addRoutes() refuses are no worker's" {
    const a = testing.allocator;
    // No condition, one that is beside an "or", a forbidden method; and an event that nothing listens for.
    var any = [_]router.Condition{.{ .mode = .cors }};
    for ([_]router.Condition{ .{}, .{ .mode = .cors, .any_of = &any }, .{ .method = @constCast("TRACE") } }) |condition| {
        try testing.expectError(error.Malformed, cross(a, &.{.{ .condition = condition, .source = .network }}, true));
    }
    const event = [_]router.Rule{.{ .condition = .{ .mode = .cors }, .source = .race_network_and_fetch_handler }};
    try testing.expectError(error.Malformed, cross(a, &event, false));
    router.freeRules(a, try cross(a, &event, true), pattern_ops);
}
