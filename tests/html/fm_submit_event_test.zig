//! A SubmitEvent freed before wrapping releases its own state, not its submitter.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const browser_mod = @import("browser");
const testing = std.testing;

fn exercise() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const realm = browser.getRealm() orelse return error.NoRealm;
    const button = try interfaces.HTMLButtonElement.init(realm.allocator, realm);
    // Never inserted, and script never saw it: the test's to free.
    defer dom.node_creation.destroyUninserted(button);
    const generation = runtime.SlabAllocator.generationOf(button);
    const base = dom.instance_bridge.getNodeBase(@ptrCast(button)) orelse return error.NotANode;
    const held = dom.refcount.count(base);
    const event = try interfaces.SubmitEvent.call_constructor(realm, runtime.DOMString.initInterned("submit"), .passed(.{ .base = .{}, .submitter = button }));
    // The event counts its submitter, and makes no wrapper for it or for
    // itself (GitHub #785).
    try testing.expect(!engine.hasWrapper(event));
    try testing.expect(!engine.hasWrapper(button));
    try testing.expectEqual(held + 1, dom.refcount.count(base));
    event.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(event));
    try testing.expectEqual(held, dom.refcount.count(base));
    try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(button));
    try testing.expect(!runtime.instance_lifecycle.isCleanedUp(button));
}

test "unwrapped SubmitEvent teardown releases its state without freeing the supplied submitter" {
    const Run = struct {
        fn run(result: *?anyerror) void {
            exercise() catch |err| {
                std.debug.print("SubmitEvent teardown fixture failed: {s}\n", .{@errorName(err)});
                result.* = err;
            };
        }
    };
    var result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&result});
    thread.join();
    if (result) |err| return err;
}
