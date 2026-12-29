//! BroadcastChannels of pages in different processes (src/dom/broadcast_away.zig; GitHub #691): what one posts is heard by the others of its name and storage key, once each and in the
//! order posted. The browser's process and two pages' run in this program, each channel's end read on a thread of its own.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const file = @import("file");
const ipc = @import("ipc");
const platform = @import("platform");
const runtime = @import("runtime");
const broadcast_channels = @import("dom").broadcast_channels;
const broadcast_away = @import("dom").broadcast_away;
const Registry = broadcast_channels.Registry;

const allocator = testing.allocator;
const own_key = "https://a.test https://a.test 0";
const other_key = "https://b.test https://b.test 0";

/// A BroadcastChannel's place in a registry, and what came to it: "text", "text+<a Blob's type and bytes>", or "?" for what cannot be read.
const Heard = struct {
    padding: void align(@alignOf(runtime.Instance)) = {},
    mutex: std.Io.Mutex = .init,
    text: std.ArrayList(u8) = .empty,
    count: std.atomic.Value(u32) = .init(0),
    sink: *runtime.TaskSink,

    fn deliver(entry: *const broadcast_channels.Entry, message: *const broadcast_channels.Message, _: std.mem.Allocator) void {
        const self: *Heard = @ptrCast(@alignCast(entry.instance));
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.note(message) catch @panic("no memory");
        _ = self.count.fetchAdd(1, .release);
    }

    fn note(self: *Heard, message: *const broadcast_channels.Message) !void {
        if (message.is_unreadable) return self.text.appendSlice(allocator, "? ");
        try self.text.appendSlice(allocator, message.serialized);
        if (message.attachments) |its| for (0..its.items.items.len) |i| {
            const blob: *file.BlobData = @ptrCast(@alignCast(its.get(@intCast(i), runtime.SerializedAttachments.blob_tag).?));
            var bytes = try blob.readBytes(allocator);
            defer bytes.deinit();
            try self.text.print(allocator, "+{s}:{s}", .{ blob.getType(), bytes.slice });
        };
        try self.text.append(allocator, ' ');
    }

    fn open(registry: *Registry, name: []const u8, storage_key: []const u8) !*Heard {
        const self = try allocator.create(Heard);
        self.* = .{ .sink = try .create(allocator) };
        try registry.add(.{
            .instance = self.instance(),
            .generation = 0,
            .realm = undefined,
            .name = try registry.allocator.dupe(u8, name),
            .storage_key = try registry.allocator.dupe(u8, storage_key),
            .sink = self.sink.retain(),
            .deliver = &deliver,
        });
        return self;
    }

    fn instance(self: *Heard) *runtime.Instance {
        return @ptrCast(@alignCast(self));
    }

    fn close(self: *Heard, registry: *Registry) void {
        registry.remove(self.instance());
        self.sink.release();
        self.text.deinit(allocator);
        allocator.destroy(self);
    }

    fn post(self: *Heard, registry: *Registry, name: []const u8, message: broadcast_channels.Message) void {
        registry.post(.{ .channel = self.instance() }, name, own_key, &message);
    }

    /// `count` messages have come: these.
    fn expect(self: *Heard, count: u32, expected: []const u8) !void {
        while (self.count.load(.acquire) < count) clock.sleep(std.time.ns_per_ms / 4);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try testing.expectEqualStrings(expected, self.text.items);
    }
};

const PageProcess = struct {
    registry: Registry,
    ends: [2]*ipc.Channel,
    relay: *broadcast_away.BroadcastRelay,
    link: *broadcast_away.BroadcastLink,
    threads: [2]std.Thread,

    fn init(self: *PageProcess, browser: *Registry) !void {
        const streams = try platform.newPageChannelPair();
        self.registry = .init(allocator);
        self.ends = .{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        self.relay = try .create(allocator, browser, self.ends[0]);
        self.link = try .create(allocator, self.ends[1]);
        try self.link.serve(&self.registry);
        for (&self.threads, self.ends) |*thread, end| thread.* = try .spawn(.{}, ipc.Channel.run, .{end});
    }

    fn deinit(self: *PageProcess) void {
        self.ends[1].close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.link.destroy();
        for (self.ends) |end| end.release();
        self.registry.deinit();
    }

    /// The browser's process has done all that this one has said: nobody there hears this last word.
    fn settle(self: *PageProcess) !void {
        try testing.expectError(error.Refused, self.ends[1].call(.workers, "", allocator));
    }
};

const Fixture = struct {
    browser: Registry,
    one: PageProcess,
    two: PageProcess,

    fn init(self: *Fixture) !void {
        self.browser = .init(allocator);
        try self.one.init(&self.browser);
        try self.two.init(&self.browser);
    }

    fn deinit(self: *Fixture) void {
        self.one.deinit();
        self.two.deinit();
        self.browser.deinit();
    }
};

fn said(text: []const u8) broadcast_channels.Message {
    return .{ .serialized = text, .origin = "https://a.test" };
}

test "a message goes to every other channel of its name and storage key, in whichever process, in the order posted" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const source: *Heard = try .open(&its.one.registry, "news", own_key);
    defer source.close(&its.one.registry);
    const beside: *Heard = try .open(&its.one.registry, "news", own_key);
    defer beside.close(&its.one.registry);
    const elsewhere: *Heard = try .open(&its.two.registry, "news", own_key);
    defer elsewhere.close(&its.two.registry);
    const other_name: *Heard = try .open(&its.two.registry, "weather", own_key);
    defer other_name.close(&its.two.registry);
    const other_site: *Heard = try .open(&its.two.registry, "news", other_key);
    defer other_site.close(&its.two.registry);
    const in_browser: *Heard = try .open(&its.browser, "news", own_key);
    defer in_browser.close(&its.browser);
    try its.two.settle();

    for ([_][]const u8{ "a", "b", "c" }) |text| source.post(&its.one.registry, "news", said(text));
    for ([_]*Heard{ beside, elsewhere, in_browser }) |one| try one.expect(3, "a b c ");
    try its.one.settle();
    in_browser.post(&its.browser, "news", said("d"));
    for ([_]*Heard{ beside, elsewhere }) |one| try one.expect(4, "a b c d ");
    try source.expect(1, "d ");
    try other_name.expect(0, "");
    try other_site.expect(0, "");
}

test "a process hears nothing for a name that it has closed, or that it never had" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const source: *Heard = try .open(&its.one.registry, "news", own_key);
    defer source.close(&its.one.registry);
    const first: *Heard = try .open(&its.two.registry, "news", own_key);
    const second: *Heard = try .open(&its.two.registry, "news", own_key);
    try its.two.settle();
    source.post(&its.one.registry, "news", said("a"));
    try second.expect(1, "a ");
    // One of two has gone: the name has not.
    first.close(&its.two.registry);
    try its.two.settle();
    source.post(&its.one.registry, "news", said("b"));
    try second.expect(2, "a b ");
    second.close(&its.two.registry);
    try its.two.settle();
    const told = its.two.ends[0].sent.load(.acquire);
    source.post(&its.one.registry, "news", said("c"));
    source.post(&its.one.registry, "weather", said("c"));
    try its.one.settle();
    try testing.expectEqual(told, its.two.ends[0].sent.load(.acquire));
}

test "a Blob's data goes with a message; what one process alone can read is an error in the other" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const source: *Heard = try .open(&its.one.registry, "news", own_key);
    defer source.close(&its.one.registry);
    const elsewhere: *Heard = try .open(&its.two.registry, "news", own_key);
    defer elsewhere.close(&its.two.registry);
    try its.two.settle();

    var on_disk: OnDisk = .{};
    const backing: *file.FileBacking = try .init(allocator, &on_disk, &OnDisk.ops, OnDisk.content.len, 0);
    defer backing.release();
    const blob: *file.BlobData = try .initFile(allocator, backing, "text/plain");
    const attachments: *runtime.SerializedAttachments = try .create(allocator);
    defer attachments.release();
    _ = try attachments.append(runtime.SerializedAttachments.blob_tag, blob, &OnDisk.releaseBlob);
    source.post(&its.one.registry, "news", .{ .serialized = "file", .origin = "https://a.test", .attachments = attachments });
    try elsewhere.expect(1, "file+text/plain:what the disk has ");
    on_disk.is_gone = true;
    source.post(&its.one.registry, "news", .{ .serialized = "file", .origin = "https://a.test", .attachments = attachments });
    try elsewhere.expect(2, "file+text/plain:what the disk has ? ");
}

const OnDisk = struct {
    is_gone: bool = false,

    const content = "what the disk has";
    const ops: file.FileSourceOps = .{ .read = &read, .release = &release };

    fn read(ctx: *anyopaque, offset: u64, length: u32, given: std.mem.Allocator) file.FileReadError![]u8 {
        const self: *const OnDisk = @ptrCast(@alignCast(ctx));
        if (self.is_gone) return error.NotFoundError;
        const from: usize = @intCast(@min(offset, content.len));
        return given.dupe(u8, content[from..@min(content.len, from + length)]);
    }

    fn release(_: *anyopaque) void {}

    fn releaseBlob(ptr: *anyopaque) void {
        const blob: *file.BlobData = @ptrCast(@alignCast(ptr));
        blob.deinit();
    }
};
