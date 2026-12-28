//! A module that two graphs want is fetched once, and for as long as one of them wants it (HTML "fetch a single module script" step 5, the module map's entry).

const std = @import("std");
const module_script = @import("html").module_script;
const AsyncModuleLoader = module_script.AsyncModuleLoader;
const GraphProgress = module_script.GraphProgress;
const ModuleScript = module_script.ModuleScript;

test "canceling one module graph preserves a shared fetch until its last waiter ends" {
    const Fixture = struct {
        fn done(_: *anyopaque, _: ?*ModuleScript) void {
            unreachable;
        }
        fn gone(data: *anyopaque) void {
            const count: *usize = @ptrCast(@alignCast(data));
            count.* += 1;
        }
        fn graph(loader: *AsyncModuleLoader, count: *usize) !*AsyncModuleLoader.Graph {
            const allocator = loader.allocator;
            const result = try allocator.create(AsyncModuleLoader.Graph);
            errdefer allocator.destroy(result);
            result.* = .{
                .allocator = allocator,
                .loader = loader,
                .client = .{ .context = count, .done = done, .gone = gone },
                .url = try allocator.dupe(u8, "https://example.test/module.mjs"),
                .module_type = .javascript,
                .inline_script = null,
                .options = .{},
                .progress = GraphProgress.init(allocator),
            };
            result.options.nonce = try allocator.dupe(u8, "");
            result.options.integrity = try allocator.dupe(u8, "");
            try loader.graphs.append(allocator, result);
            return result;
        }
    };
    const allocator = std.testing.allocator;
    var loader: AsyncModuleLoader = .{
        .allocator = allocator,
        .env = undefined,
        .owner = undefined,
        .owner_generation = 0,
        .pending = std.StringHashMap(*AsyncModuleLoader.SingleFetch).init(allocator),
    };
    defer loader.pending.deinit();
    defer loader.graphs.deinit(allocator);
    var count: usize = 0;
    const first = try Fixture.graph(&loader, &count);
    const second = try Fixture.graph(&loader, &count);
    const first_node = try first.addNode(first.url, .javascript);
    const second_node = try second.addNode(second.url, .javascript);
    const single = try allocator.create(AsyncModuleLoader.SingleFetch);
    single.* = .{
        .allocator = allocator,
        .loader = &loader,
        .key = try allocator.dupe(u8, first_node.key),
        .url = try allocator.dupe(u8, first.url),
        .module_type = .javascript,
        .options = .{ .nonce = try allocator.dupe(u8, ""), .integrity = try allocator.dupe(u8, "") },
        .referrer = try allocator.dupe(u8, ""),
    };
    try single.addWaiter(first, first_node);
    try single.addWaiter(first, first_node);
    try single.addWaiter(second, second_node);
    try loader.pending.put(single.key, single);
    try std.testing.expectEqual(@as(usize, 2), single.waiters.items.len);
    first.cancel();
    try std.testing.expectEqual(@as(usize, 1), single.waiters.items.len);
    try std.testing.expectEqual(@as(usize, 1), loader.pending.count());
    try std.testing.expectEqual(@as(usize, 1), count);
    // Last cancellation detaches queued payloads from the owner. They
    // remain owned only by their task, which may be dropped after teardown.
    single.task_queued = true;
    second.task_queued = true;
    second.cancel();
    try std.testing.expectEqual(@as(usize, 0), loader.pending.count());
    try std.testing.expectEqual(@as(usize, 0), loader.graphs.items.len);
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expect(single.loader == null);
    try std.testing.expect(second.loader == null);
    AsyncModuleLoader.SingleFetch.dropTask(single);
    AsyncModuleLoader.Graph.dropTask(second);
}
