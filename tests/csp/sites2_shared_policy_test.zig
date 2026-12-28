//! Every request has a copy of its page's policies (Fetch, "populate request from client"): a copy in the same memory has the same directives, which nobody
//! changes once they are parsed, and takes no parse of its own. One in another agent's memory has its own.

const std = @import("std");
const testing = std.testing;
const csp = @import("csp");

const text = "default-src 'self'; script-src 'nonce-a' 'strict-dynamic' https://a.test:8443/js/ *.b.test; img-src data: https:; report-uri /reports";

test "a copy of a policy has the directives of the policy, and keeps them when that one has gone" {
    const a = testing.allocator;
    var original = csp.CSPList.init(a);
    var original_lives = true;
    defer if (original_lives) original.deinit();
    for ([_]csp.PolicyDisposition{ .enforce, .report }) |disposition| {
        var policy = try csp.parseSerializedCSP(a, text, .header, disposition);
        errdefer policy.deinit();
        policy.self_origin = try csp.types.Origin.create(a, "https", "own.test", null);
        try original.append(policy);
    }
    var first = try csp.parsing.copyList(a, &original);
    defer first.deinit();
    var second = try csp.parsing.copyList(a, &first);
    defer second.deinit();
    for (original.policies.items, first.policies.items, second.policies.items) |*x, *y, *z| {
        try testing.expect(x.getDirective("script-src").? == y.getDirective("script-src").? and y.getDirective("script-src").? == z.getDirective("script-src").?);
        try testing.expect(x.disposition == z.disposition and x.source == z.source);
    }
    original.deinit();
    original_lives = false;
    const written = try csp.parsing.serializePolicy(a, &second.policies.items[1]);
    defer a.free(written);
    try testing.expectEqualStrings(text, written);
    try testing.expectEqualStrings("own.test", second.policies.items[1].self_origin.?.host);
}

test "a copy in other memory has directives of its own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var policy = try csp.parseSerializedCSP(testing.allocator, text, .header, .enforce);
    var copy = copy: {
        defer policy.deinit();
        break :copy try csp.parsing.copyPolicy(arena.allocator(), &policy);
    };
    defer copy.deinit();
    const written = try csp.parsing.serializePolicy(testing.allocator, &copy);
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(text, written);
}

test "a copy, or a parse, that runs out of memory leaves nothing" {
    const Steps = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var policy = try csp.parseSerializedCSP(allocator, text, .header, .enforce);
            defer policy.deinit();
            var copy = try csp.parsing.copyPolicy(allocator, &policy);
            defer copy.deinit();
            try testing.expectEqual(@as(usize, 4), copy.directive_set.count());
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Steps.run, .{});
}
