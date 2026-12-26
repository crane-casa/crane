//! How many pictures a Browser's decode threads make at one time (GitHub
//! #1175): one to a thread, while their pixels have room beside each other.
//! Eight photographs at once would be half a gigabyte.

const std = @import("std");
const dom = @import("dom");
const give_up = @import("give_up");
const platform = @import("platform");
const runtime = @import("runtime");
const Encoded = dom.style.engine.available_images.Encoded;
const ImageDecodes = dom.image_decodes.ImageDecodes;
const Job = dom.image_decodes.Job;
const Signal = runtime.task_sink.Signal;

const testing = std.testing;

/// A bitmap of one white pixel, 24 bits.
const white = "BM".* ++ [_]u8{ 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0 } ++ @as([24]u8, @splat(0)) ++ [_]u8{ 255, 255, 255, 0 };

/// Who asks for the decodes: of how many it has had the pixels.
const Asker = struct {
    answered: usize = 0,

    fn answer(job: *Job) void {
        const self: *Asker = @ptrCast(@alignCast(job.owner));
        const image = (job.takeResult() orelse return) catch return;
        image.free(job.allocator);
        self.answered += 1;
    }
};

/// Holds the first decode at its end until a second one is there.
const Pair = struct {
    arrived: std.atomic.Value(u32) = .init(0),
    second: Signal = .{},

    fn call(context: *anyopaque) void {
        const self: *Pair = @ptrCast(@alignCast(context));
        switch (self.arrived.fetchAdd(1, .acq_rel)) {
            0 => self.second.wait(),
            1 => self.second.set(),
            else => {},
        }
    }
};

/// Four threads with `room` for the pixels of 24 pictures, each of which says
/// that it has `each` bytes of them: how many were made at one time, at most.
/// With a `pair`, two were.
fn mostAtOnce(room: usize, each: usize, pair: ?*Pair) !u32 {
    const encoded: *Encoded = try .create(testing.allocator, &white, "image/bmp");
    defer encoded.release();
    var decodes: ImageDecodes = .init(testing.allocator);
    defer decodes.deinit();
    decodes.limit = 4;
    decodes.room = room;
    const sink: *runtime.TaskSink = try .create(testing.allocator);
    defer sink.release();
    if (pair) |p| sink.probe.after_handoff = .{ .context = p, .call = Pair.call };
    // Never leave a thread held at the join, whatever fails.
    defer if (pair) |p| p.second.set();

    var asker: Asker = .{};
    var jobs: std.ArrayListUnmanaged(*Job) = .empty;
    defer {
        for (jobs.items) |job| job.release();
        jobs.deinit(testing.allocator);
    }
    for (0..24) |_| {
        const job: *Job = try .create(testing.allocator, .{
            .encoded = encoded,
            .pixel_bytes = each,
            .sink = sink,
            .global = .none,
            .owner = &asker,
            .owner_generation = 0,
            .request_generation = 0,
            .answer = Asker.answer,
        });
        try jobs.append(testing.allocator, job);
        try testing.expect(decodes.post(job));
    }
    var taken: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
    defer taken.deinit(testing.allocator);
    const waiting: give_up.Deadline = .default();
    while (asker.answered < jobs.items.len and waiting.on("the decodes' answers")) {
        sink.waitForWork(10 * std.time.ns_per_ms);
        taken.clearRetainingCapacity();
        try sink.takeAll(&taken, testing.allocator);
        for (taken.items) |task| task.run(task.data);
    }
    try testing.expectEqual(24, asker.answered);
    return decodes.probe.most_at_once;
}

test "the decode threads make as many pictures at one time as their pixels have room for, and one that has none by itself (GitHub #1175)" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try testing.expectEqual(1, try mostAtOnce(100, 100, null));
    try testing.expectEqual(1, try mostAtOnce(100, 5000, null));
    try testing.expectEqual(1, try mostAtOnce(199, 100, null));
    var pair: Pair = .{};
    try testing.expectEqual(2, try mostAtOnce(299, 100, &pair));
    var other: Pair = .{};
    try testing.expect(try mostAtOnce(ImageDecodes.room_for_pixels, 100, &other) <= 4);
}
