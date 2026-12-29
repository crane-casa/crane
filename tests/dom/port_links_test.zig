//! Message ports whose two ends are in two processes (src/dom/port_links.zig; GitHub #691): each message is heard once, in the order posted, wherever its port was sent
//! on to meanwhile, and the end of either is told behind the last of them. The browser's process and the pages' run in this program, each channel's end read on a thread of its own.

const std = @import("std");
const testing = std.testing;
const file = @import("file");
const give_up = @import("give_up");
const ipc = @import("ipc");
const platform = @import("platform");
const runtime = @import("runtime");
const dom = @import("dom");
const image_bitmaps = dom.image_bitmaps;
const port_channels = dom.port_channels;
const port_links = dom.port_links;
const Channel = port_channels.Channel;
const End = port_channels.End;
const PortLink = port_links.PortLink;
const PortMessage = port_channels.PortMessage;

const allocator = testing.allocator;

fn textMessage(text: []const u8) !*PortMessage {
    return messageWith(text, &.{});
}

/// `holders` are the message's.
fn messageWith(text: []const u8, holders: []const port_channels.TransferDataHolder) !*PortMessage {
    var result: runtime.SerializedWithTransfer = .{ .serialized = try allocator.dupe(u8, text), .array_buffers = &.{}, .platform_objects = &.{} };
    return .create(allocator, &result, try allocator.dupe(port_channels.TransferDataHolder, holders));
}

/// What a MessagePort is here: it has an end, a loop that this test turns, and what it heard: each message's text, "?" for one that cannot be read, a space behind each.
const Port = struct {
    end: *End,
    sink: *runtime.TaskSink,
    text: std.ArrayList(u8) = .empty,
    count: usize = 0,
    closes: usize = 0,
    /// What came with the messages, all of it.
    holders: std.ArrayList(port_channels.TransferDataHolder) = .empty,

    const hooks: port_channels.ReceiverHooks = .{ .deliver = deliver, .closed = closed };

    /// `end` is its from here on, and its queue is enabled.
    fn open(end: *End) !*Port {
        const self = try allocator.create(Port);
        self.* = .{ .end = end, .sink = try .create(allocator) };
        end.bind(.{ .sink = self.sink, .receiver = self, .generation = 0, .hooks = &hooks });
        end.enable();
        return self;
    }

    fn deliver(receiver: *anyopaque, _: u64, delivery: *port_channels.Delivery) void {
        const self: *Port = @ptrCast(@alignCast(receiver));
        const message = delivery.next() orelse return;
        defer message.destroy();
        self.hear(message) catch @panic("no memory");
        self.count += 1;
    }

    fn hear(self: *Port, message: *PortMessage) !void {
        try self.text.appendSlice(allocator, if (message.serialized.len == 0 and message.primitive == null) "?" else message.serialized);
        for (message.array_buffers) |contents| try self.text.print(allocator, "+{s}", .{contents});
        if (message.attachments) |its| for (0..its.items.items.len) |i| {
            const blob: *file.BlobData = @ptrCast(@alignCast(its.get(@intCast(i), runtime.SerializedAttachments.blob_tag).?));
            var bytes = try blob.readBytes(allocator);
            defer bytes.deinit();
            try self.text.print(allocator, "+{s}:{s}", .{ blob.getType(), bytes.slice });
        };
        try self.text.append(allocator, ' ');
        const holders = message.takeHolders();
        defer message.allocator.free(holders);
        try self.holders.appendSlice(allocator, holders);
    }

    fn closed(receiver: *anyopaque, _: u64) void {
        const self: *Port = @ptrCast(@alignCast(receiver));
        self.closes += 1;
    }

    /// Turn its loop until `done`, or give up.
    fn turnUntil(self: *Port, context: anytype, done: *const fn (@TypeOf(context), *const Port) bool, what: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        var taken: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer taken.deinit(allocator);
        while (!done(context, self)) {
            if (!waiting.on(what)) return error.NeverCame;
            try self.sink.takeAll(&taken, allocator);
            for (taken.items) |task| task.run(task.data);
            if (taken.items.len == 0) self.sink.waitForWork(std.time.ns_per_ms);
            taken.clearRetainingCapacity();
        }
    }

    fn has(count: usize, self: *const Port) bool {
        return self.count >= count;
    }

    fn isClosed(_: void, self: *const Port) bool {
        return self.closes != 0;
    }

    fn expect(self: *Port, count: usize, text: []const u8) !void {
        try self.turnUntil(count, has, "a message");
        try testing.expectEqualStrings(text, self.text.items);
    }

    fn expectClosed(self: *Port) !void {
        try self.turnUntil({}, isClosed, "the end of the other port");
        try testing.expectEqual(@as(usize, 1), self.closes);
    }

    /// The transfer steps: its end, for a message; what it had not heard goes with it.
    fn ship(self: *Port) *End {
        const end = self.end;
        end.unbind();
        self.forget();
        return end;
    }

    fn close(self: *Port) void {
        self.end.discard();
        self.forget();
    }

    fn forget(self: *Port) void {
        for (self.holders.items) |holder| holder.discard();
        self.holders.deinit(allocator);
        self.text.deinit(allocator);
        self.sink.close();
        self.sink.release();
        allocator.destroy(self);
    }
};

/// One process's side of a channel, with what a service of its own hears: a port for each message.
const Side = struct {
    channel: *ipc.Channel,
    link: *PortLink,
    thread: std.Thread,
    came: std.ArrayList(*End) = .empty,
    came_lock: std.Io.Mutex = .init,

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *Side = @ptrCast(@alignCast(context));
        // (It has no slices: nothing is made of `allocator`'s.)
        const wired = try ipc.wire.decode(message.bytes, allocator, port_links.WirePort);
        const end = try self.link.unpackPort(wired);
        std.Io.Threaded.mutexLockUncancelable(&self.came_lock);
        defer std.Io.Threaded.mutexUnlock(&self.came_lock);
        try self.came.append(allocator, end);
    }

    fn give(self: *Side, end: *End) !void {
        var parcel = self.link.parcel();
        defer parcel.close();
        const wired = try parcel.port(end);
        _ = self.channel.tell(.workers, port_links.WirePort, wired);
    }

    /// The next port that comes from the other side.
    fn take(self: *Side) !*End {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("a port")) {
            {
                std.Io.Threaded.mutexLockUncancelable(&self.came_lock);
                defer std.Io.Threaded.mutexUnlock(&self.came_lock);
                if (self.came.items.len != 0) return self.came.orderedRemove(0);
            }
            try std.Thread.yield();
        }
        return error.NeverCame;
    }
};

const PageProcess = struct {
    browser: Side,
    page: Side,

    fn init(self: *PageProcess) !void {
        const streams = try platform.newPageChannelPair();
        inline for (.{ "browser", "page" }, streams) |name, stream| {
            const channel: *ipc.Channel = try .create(allocator, stream, @field(ipc.Side, name));
            const side = &@field(self, name);
            side.* = .{ .channel = channel, .link = try .create(allocator, channel), .thread = undefined };
            channel.listen(.workers, .{ .context = side, .heard = Side.heard });
        }
        inline for (.{ &self.browser, &self.page }) |side| side.thread = try .spawn(.{}, ipc.Channel.run, .{side.channel});
    }

    /// The process ends, however it does.
    fn end(self: *PageProcess) void {
        self.page.channel.close();
    }

    fn deinit(self: *PageProcess) void {
        self.end();
        inline for (.{ &self.browser, &self.page }) |side| {
            side.thread.join();
            for (side.came.items) |end_| end_.discard();
            side.came.deinit(allocator);
            side.link.release();
            side.channel.release();
        }
    }

    /// Nothing is under way, and neither side has a place for a port.
    fn expectNoPlaces(self: *PageProcess) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the end of every name")) {
            var left: usize = 0;
            for ([_]*Side{ &self.browser, &self.page }) |side| {
                std.Io.Threaded.mutexLockUncancelable(&side.link.mutex);
                defer std.Io.Threaded.mutexUnlock(&side.link.mutex);
                left += side.link.places.count();
            }
            if (left == 0) return;
            try std.Thread.yield();
        }
        return error.NamesLeft;
    }
};

/// Send `end` from `from`'s page to `to`'s: where it comes out.
fn send(end: *End, from: *PageProcess, to: *PageProcess) !*End {
    try from.page.give(end);
    try to.browser.give(try from.browser.take());
    return to.page.take();
}

test "what is posted to a port reaches the one in the other process, behind what waited as it went, and what that answers comes back" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var one: PageProcess = undefined;
    try one.init();
    defer one.deinit();
    var two: PageProcess = undefined;
    try two.init();
    defer two.deinit();

    const pair = try Channel.create(allocator);
    const here: *Port = try .open(pair.end(0));
    defer here.close();
    here.end.post(try textMessage("a"));
    const there: *Port = try .open(try send(pair.end(1), &one, &two));
    defer there.close();
    here.end.post(try textMessage("b"));
    try there.expect(2, "a b ");
    there.end.post(try textMessage("c"));
    there.end.post(try textMessage("d"));
    try here.expect(2, "c d ");
    try testing.expectEqual(@as(usize, 0), here.closes + there.closes);
}

test "the end of a port is told in the other process once, behind what was posted to it, and no name is left" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var one: PageProcess = undefined;
    try one.init();
    defer one.deinit();
    var two: PageProcess = undefined;
    try two.init();
    defer two.deinit();
    for (0..2) |which_ends| {
        const pair = try Channel.create(allocator);
        const here: *Port = try .open(pair.end(0));
        const there: *Port = try .open(try send(pair.end(1), &one, &two));
        const ends, const hears = if (which_ends == 0) .{ here, there } else .{ there, here };
        ends.end.post(try textMessage("a"));
        ends.end.post(try textMessage("b"));
        ends.close();
        try hears.expectClosed();
        try hears.expect(2, "a b ");
        hears.close();
        try one.expectNoPlaces();
        try two.expectNoPlaces();
    }
    // Both at once.
    for (0..100) |_| {
        const pair = try Channel.create(allocator);
        const there = try send(pair.end(1), &one, &two);
        const thread: std.Thread = try .spawn(.{}, End.discard, .{pair.end(0)});
        there.discard();
        thread.join();
    }
    try one.expectNoPlaces();
    try two.expectNoPlaces();
}

test "a page's process that ends lets go of its ports: the others hear so" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var one: PageProcess = undefined;
    try one.init();
    defer one.deinit();
    var two: PageProcess = undefined;
    try two.init();
    defer two.deinit();
    const pair = try Channel.create(allocator);
    const here: *Port = try .open(pair.end(0));
    defer here.close();
    const there = try send(pair.end(1), &one, &two);
    there.post(try textMessage("a"));
    two.end();
    try here.expectClosed();
    try here.expect(1, "a ");
    there.discard();
    // Nobody hears what goes there now.
    here.end.post(try textMessage("b"));
}

const Poster = struct {
    end: *End,
    count: u32,

    fn run(self: Poster) void {
        for (0..self.count) |n| {
            var text: [12]u8 = undefined;
            const message = textMessage(std.fmt.bufPrint(&text, "{d}", .{n}) catch unreachable) catch @panic("no memory");
            self.end.post(message);
        }
    }
};

test "a port that is sent on and on while it is posted to: each message is heard once, in order" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var processes: [3]PageProcess = undefined;
    for (&processes) |*one| try one.init();
    defer for (&processes) |*one| one.deinit();

    const count = 2_000;
    const pair = try Channel.create(allocator);
    const poster: std.Thread = try .spawn(.{}, Poster.run, .{Poster{ .end = pair.end(0), .count = count }});
    var next: u32 = 0;
    var at: usize = 0;
    var end = pair.end(1);
    var stops: usize = 0;
    // It hears a few in each process, and goes on with what it has not heard.
    while (next < count) : (stops += 1) {
        const to = (at + 1 + stops % 2) % processes.len;
        end = try send(end, &processes[at], &processes[to]);
        at = to;
        const port: *Port = try .open(end);
        try port.turnUntil(@as(usize, @min(count - next, stops * 7 % 60)), Port.has, "a message");
        var words = std.mem.tokenizeScalar(u8, port.text.items, ' ');
        while (words.next()) |word| : (next += 1) try testing.expectEqual(next, try std.fmt.parseInt(u32, word, 10));
        end = port.ship();
    }
    poster.join();
    try testing.expectEqual(@as(u32, count), next);
    end.discard();
    pair.end(0).discard();
    for (&processes) |*one| try one.expectNoPlaces();
    // (It went on while there was something to hear.)
    try testing.expect(stops > 20);
}

test "a port whose other end closed while it was on its way still brings what it had been told" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var one: PageProcess = undefined;
    try one.init();
    defer one.deinit();
    var two: PageProcess = undefined;
    try two.init();
    defer two.deinit();
    var three: PageProcess = undefined;
    try three.init();
    defer three.deinit();
    for (0..100) |i| {
        const pair = try Channel.create(allocator);
        var end = try send(pair.end(1), &one, &two);
        for ([_][]const u8{ "a", "b", "c" }) |text| pair.end(0).post(try textMessage(text));
        // Its end may be told before the port goes on, after it, or in between.
        const thread: std.Thread = try .spawn(.{}, End.discard, .{pair.end(0)});
        if (i % 3 == 0) thread.join();
        end = try send(end, &two, &three);
        if (i % 3 != 0) thread.join();
        const port: *Port = try .open(end);
        try port.expect(3, "a b c ");
        try port.turnUntil({}, struct {
            fn isAlone(_: void, its: *const Port) bool {
                return !its.end.state().entangled;
            }
        }.isAlone, "the end of the other port");
        port.close();
    }
    for ([_]*PageProcess{ &one, &two, &three }) |its| try its.expectNoPlaces();
}

test "what a message has goes with it: buffers, a Blob's data, a picture, ports; what one agent cluster alone can read is an error in the other process" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var one: PageProcess = undefined;
    try one.init();
    defer one.deinit();
    const pair = try Channel.create(allocator);
    const here = pair.end(0);
    defer here.discard();
    try one.page.give(pair.end(1));
    const there: *Port = try .open(try one.browser.take());
    defer there.close();

    var result: runtime.SerializedWithTransfer = .{ .serialized = try allocator.dupe(u8, "text"), .array_buffers = try allocator.alloc([]u8, 2), .platform_objects = &.{} };
    result.array_buffers[0] = try allocator.dupe(u8, "one");
    result.array_buffers[1] = try allocator.dupe(u8, "");
    result.attachments = try .create(allocator);
    try dom.blob_bytes.attach(result.attachments.?, "in a blob", "text/plain");
    here.post(try .create(allocator, &result, try allocator.alloc(port_channels.TransferDataHolder, 0)));
    here.post((try PortMessage.ofPrimitive(allocator, .{ .number = 1.5 })).?);
    try there.expect(2, "text+one++text/plain:in a blob  ");

    // A picture, a pair's port and both sides of a stream.
    const picture = try image_bitmaps.Bitmap.create(allocator, 2, 1);
    @memcpy(picture.pixels, "RGBArgba");
    const inner = try Channel.create(allocator);
    const readable = try Channel.create(allocator);
    const writable = try Channel.create(allocator);
    here.post(try messageWith("things", &.{ .{ .image_bitmap = picture }, .{ .message_port = inner.end(1) }, .{ .transform_stream = .{ .readable = readable.end(1), .writable = writable.end(1) } } }));
    try there.turnUntil(@as(usize, 3), Port.has, "a message");
    try testing.expectEqualStrings("RGBArgba", there.holders.items[0].image_bitmap.pixels);
    for ([_]*End{ inner.end(0), readable.end(0), writable.end(0) }, [_]*End{ there.holders.items[1].message_port, there.holders.items[2].transform_stream.readable, there.holders.items[2].transform_stream.writable }) |mine, its| {
        its.post(try textMessage("back"));
        const port: *Port = try .open(mine);
        defer port.close();
        try port.expect(1, "back ");
    }

    // Longer than any message may be: no text, and what it brings all the same.
    const huge: PortMessage = .{ .allocator = allocator, .serialized = try allocator.alloc(u8, port_links.longest + 1), .array_buffers = try allocator.alloc([]u8, 0), .holders = try allocator.alloc(port_channels.TransferDataHolder, 0) };
    const kept = try allocator.create(PortMessage);
    kept.* = huge;
    there.text.clearRetainingCapacity();
    here.post(kept);
    here.post(try textMessage("next"));
    try there.expect(5, "? next ");
}

test "what no page's process says of a port ends its channel" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const Words = port_links.Words;
    const empty: port_links.WireMessage = .{ .serialized = "", .primitive = .null, .array_buffers = &.{}, .holders = &.{}, .blobs = &.{} };
    const said = [_][]const Words{
        &.{.{ .message = .{ .name = 2, .message = empty } }},
        &.{.{ .closed = 2 }},
        &.{.{ .forgotten = 2 }},
        // The browser's own name for the port that it has given.
        &.{.{ .returned = .{ .name = 3, .message = empty } }},
        &.{.{ .forgotten = 3 }},
        // One port goes twice; one goes under a name that is not the page's to give; one goes back that never came; one goes back that had more than it was told.
        &.{.{ .message = .{ .name = 3, .message = with(&.{ .{ .message_port = .{ .goes = 2 } }, .{ .message_port = .{ .goes = 2 } } }) } }},
        &.{.{ .message = .{ .name = 3, .message = with(&.{.{ .message_port = .{ .goes = 5 } }}) } }},
        &.{.{ .message = .{ .name = 3, .message = with(&.{.{ .message_port = .{ .goes = 0 } }}) } }},
        &.{.{ .message = .{ .name = 3, .message = with(&.{.{ .readable_stream = .{ .returns = .{ .name = 7, .taken = 0 } } }}) } }},
        &.{.{ .message = .{ .name = 3, .message = with(&.{.{ .writable_stream = .{ .returns = .{ .name = 3, .taken = 2 } } }}) } }},
        // It goes back, one message short, and then something else is said of it.
        &.{ .{ .message = .{ .name = 3, .message = with(&.{.{ .message_port = .{ .returns = .{ .name = 3, .taken = 0 } } }}) } }, .{ .message = .{ .name = 3, .message = empty } } },
        &.{ .{ .message = .{ .name = 3, .message = with(&.{.{ .message_port = .{ .returns = .{ .name = 3, .taken = 0 } } }}) } }, .{ .closed = 3 } },
        // A picture of too few points.
        &.{.{ .message = .{ .name = 3, .message = with(&.{.{ .image_bitmap = .{ .width = 2, .height = 1, .alpha = .premultiplied, .origin_clean = true, .pixels = "RGB" } }}) } }},
    };
    for (said) |words| {
        const streams = try platform.newPageChannelPair();
        const channel: *ipc.Channel = try .create(allocator, streams[0], .browser);
        defer channel.release();
        const link: *PortLink = try .create(allocator, channel);
        defer link.release();
        // The page's side is this test, which gives its words as they are.
        const page: *ipc.Channel = try .create(allocator, streams[1], .page);
        defer page.release();
        const pair = try Channel.create(allocator);
        {
            var parcel = link.parcel();
            defer parcel.close();
            const wired = try parcel.port(pair.end(1));
            try testing.expectEqual(@as(u64, 3), wired.goes);
        }
        pair.end(0).post(try textMessage("one"));
        for (words) |word| _ = page.tell(.ports, Words, word);
        channel.run();
        try testing.expectEqual(ipc.End.malformed, channel.ended.load(.acquire));
        pair.end(0).discard();
    }
}

fn with(comptime holders: []const port_links.WireHolder) port_links.WireMessage {
    return .{ .serialized = "", .primitive = .null, .array_buffers = &.{}, .holders = holders, .blobs = &.{} };
}
