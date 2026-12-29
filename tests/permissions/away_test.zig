//! The permissions of a page's process (src/permissions/away.zig; GitHub #691): what the browser's process has for a key is asked for once, and every change of it is heard. Both ends run in
//! this program, each channel's end read on a thread of its own.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const ipc = @import("ipc");
const platform = @import("platform");
const permissions = @import("permissions");
const runtime = @import("runtime");
const BrowserStore = permissions.BrowserStore;
const PermissionState = permissions.PermissionState;

const allocator = testing.allocator;
const key = "https://a.test";

const Fixture = struct {
    browser: BrowserStore,
    page: BrowserStore,
    ends: [2]*ipc.Channel,
    relay: *permissions.PermissionRelay,
    channel: *permissions.PermissionChannel,
    threads: [2]std.Thread,

    fn init(self: *Fixture) !void {
        const streams = try platform.newPageChannelPair();
        self.browser = .init(allocator);
        self.page = .init(allocator);
        self.ends = .{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        self.relay = try .create(allocator, &self.browser, self.ends[0]);
        self.channel = try .create(allocator, self.ends[1]);
        self.channel.serve(&self.page);
        for (&self.threads, self.ends) |*thread, end| thread.* = try .spawn(.{}, ipc.Channel.run, .{end});
    }

    fn deinit(self: *Fixture) void {
        self.ends[1].close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.channel.destroy();
        for (self.ends) |end| end.release();
        self.page.deinit();
        self.browser.deinit();
    }

    fn said(self: *Fixture) u64 {
        return self.ends[0].sent.load(.acquire);
    }

    /// The page's word for `name` comes to be `expected`.
    fn becomes(self: *Fixture, name: permissions.PermissionName, expected: ?PermissionState) !void {
        while (!std.meta.eql(self.page.get(key, .simple(name)), expected)) {
            if (self.ends[1].isOver()) return error.Over;
            clock.sleep(std.time.ns_per_ms / 4);
        }
    }
};

test "a page's process asks for a key once, and hears what changes for it and for all" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    (try its.browser.set(key, .simple(.geolocation), .granted)).release();
    try testing.expectEqual(0, its.said());
    for (0..3) |_| try testing.expectEqual(.granted, its.page.get(key, .simple(.geolocation)));
    try testing.expectEqual(null, its.page.get(key, .simple(.notifications)));
    try testing.expectEqual(1, its.said());

    (try its.browser.set(key, .simple(.geolocation), .denied)).release();
    try its.becomes(.geolocation, .denied);
    (try its.browser.set("", .simple(.notifications), .granted)).release();
    try its.becomes(.notifications, .granted);
    try testing.expectEqual(3, its.said());
    // Another site's is none of its business.
    (try its.browser.set("https://b.test", .simple(.camera), .granted)).release();
    try testing.expectEqual(3, its.said());
    // The two words of one permission.
    (try its.browser.set(key, .midi(true), .granted)).release();
    try its.becomes(.midi, .granted);
    try testing.expectEqual(.granted, its.page.get(key, .midi(true)));

    (try its.browser.resetOverrides()).release();
    try its.becomes(.geolocation, null);
    try testing.expectEqual(null, its.page.get(key, .simple(.notifications)));
}

test "what a page was answered stands for every page of its site" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.page.answer(key, &.{.simple(.notifications)}, .denied);
    try testing.expectEqual(.denied, its.browser.get(key, .simple(.notifications)));
    // The page that asked for it without a look at what it was has it too.
    try testing.expectEqual(.denied, its.page.get(key, .simple(.notifications)));
}

/// The names of one permission (src/webidl/impls/Notification.zig `keepDenied`).
const one_permission = [_]permissions.PermissionDescriptor{ .simple(.notifications), .push(true), .push(false) };

/// The page is refused the permission, by each of its names.
fn refuse(page: *BrowserStore) !void {
    try page.answer(key, &one_permission, .denied);
}

/// Hears what the browser's process has been told before the page's is told of it. As long as that is a part of the refusal it is held back until the page goes on,
/// as a busy machine may hold it.
const Slow = struct {
    store: *BrowserStore,
    hearer: BrowserStore.Hearer,
    page_goes_on: std.atomic.Value(bool) = .init(false),

    fn listen(self: *Slow, store: *BrowserStore) void {
        self.* = .{ .store = store, .hearer = .{ .context = self, .changed = changed } };
        store.hear(&self.hearer);
    }

    fn changed(context: *anyopaque, _: []const u8) void {
        const self: *Slow = @ptrCast(@alignCast(context));
        for (one_permission) |descriptor| if (self.store.answered.get(key, descriptor) == null) {
            while (!self.page_goes_on.load(.acquire)) clock.sleep(std.time.ns_per_ms / 4);
            return;
        };
    }
};

test "a page that is refused a permission finds it refused by each of its names, from then on" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const sink = try runtime.TaskSink.create(allocator);
    defer sink.release();
    defer sink.close();
    var scope: runtime.BrowserScope = .init(allocator);
    defer scope.deinit();
    var realm = try runtime.ContextData.init(allocator, .{});
    defer realm.deinit();
    realm.browser_scope = &scope;
    realm.task_sink = sink;
    const status = try runtime.Instance.init(allocator, Status, &Status.vtable, &realm);
    defer status.deinit();
    status.getState(Status).* = .{};
    try testing.expectEqual(.prompt, try its.page.listen(status, key, .push(true), .prompt, Status.hear));
    defer its.page.unlisten(status);
    var slow: Slow = undefined;
    slow.listen(&its.browser);
    defer its.browser.stopHearing(&slow.hearer);
    defer slow.page_goes_on.store(true, .release);

    // It has asked what the permission is before it asks for it, and so hears of its changes.
    try testing.expectEqual(null, its.page.get(key, .simple(.notifications)));
    try refuse(&its.page);
    for (one_permission) |descriptor| try testing.expectEqual(.denied, its.page.get(key, descriptor));
    slow.page_goes_on.store(true, .release);
    // All that the browser's process has said of it since.
    its.channel.catchUp(key);
    for (one_permission) |descriptor| try testing.expectEqual(.denied, its.page.get(key, descriptor));
    var tasks: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
    defer tasks.deinit(allocator);
    try sink.takeAll(&tasks, allocator);
    for (tasks.items) |task| task.run(task.data);
    // Meanwhile it was never what it had been before the page asked.
    try testing.expectEqual(.denied, status.getState(Status).state);
    try testing.expectEqual(0, status.getState(Status).prompts);
}

test "what a client says of a permission is said of each of its names at once" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try testing.expectEqual(null, its.page.get(key, .simple(.notifications)));
    try testing.expectEqual(1, its.said());
    for ([_]PermissionState{ .granted, .denied }, 2..) |state, said| {
        (try its.browser.setEach(.{ .origin = key, .sites = key }, &one_permission, state)).release();
        try testing.expectEqual(said, its.said());
        try its.becomes(.notifications, state);
        for (one_permission) |descriptor| try testing.expectEqual(state, its.page.get(key, descriptor));
    }
}

test "a page's process grants itself nothing" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.page.answer(key, &.{.simple(.camera)}, .granted);
    while (!its.ends[0].isOver()) clock.sleep(std.time.ns_per_ms / 4);
    try testing.expectEqual(ipc.End.malformed, its.ends[0].ended.load(.acquire));
    try testing.expectEqual(null, its.browser.get(key, .simple(.camera)));
}

/// A status of the page's, on a thread that runs its tasks when the test says so.
const Status = struct {
    state: PermissionState = .prompt,
    /// How often it was told that nobody has said anything.
    prompts: usize = 0,

    const methods = .{};
    const vtable: runtime.VTable = .{ .name = "a status", .deinit = null, .methods_ptr = &methods, .state_size = @sizeOf(@This()), .state_align = @alignOf(@This()) };

    fn hear(instance: *runtime.Instance, state: PermissionState) void {
        const self = instance.getState(Status);
        self.state = state;
        self.prompts += @intFromBool(state == .prompt);
    }
};

test "whoever sets a permission for a page waits for the page's statuses, which hear of it by the browser's word" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const sink = try runtime.TaskSink.create(allocator);
    defer sink.release();
    var scope: runtime.BrowserScope = .init(allocator);
    defer scope.deinit();
    var realm = try runtime.ContextData.init(allocator, .{});
    defer realm.deinit();
    realm.browser_scope = &scope;
    realm.task_sink = sink;
    const status = try runtime.Instance.init(allocator, Status, &Status.vtable, &realm);
    defer status.deinit();
    status.getState(Status).* = .{};
    const descriptor: permissions.PermissionDescriptor = .simple(.geolocation);
    try testing.expectEqual(.prompt, try its.page.listen(status, key, descriptor, .prompt, Status.hear));
    defer its.page.unlisten(status);
    var tasks: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
    defer tasks.deinit(allocator);
    defer sink.close();
    for ([_]PermissionState{ .granted, .denied }) |state| {
        const batch = try its.page.gather();
        defer batch.release();
        (try its.browser.set(key, descriptor, state)).release();
        its.channel.catchUp(key);
        its.page.gathered();
        try testing.expect(!batch.isDone());
        tasks.clearRetainingCapacity();
        try sink.takeAll(&tasks, allocator);
        for (tasks.items) |task| task.run(task.data);
        try testing.expect(batch.isDone());
        try testing.expectEqual(state, status.getState(Status).state);
    }
}
