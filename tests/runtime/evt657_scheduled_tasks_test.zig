//! Lane evt657, scheduler (GitHub #58): runtime.ScheduledTasks, where the tasks of a page's own scheduler wait. Which one is next, by its
//! priority and the order that they were queued in, whatever moved, left or waited for its document meanwhile. When the loops take them is
//! in src/browser/event_loop.zig ("a page's scheduler: ...").

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const ScheduledTasks = runtime.ScheduledTasks;
const Entry = runtime.ScheduledTask;
const Priority = runtime.ScheduledPriority;

const TestTask = struct {
    entry: Entry = .{ .run = ran, .drop = dropped },
    told: *std.ArrayListUnmanaged(u32),
    number: u32,

    fn ran(entry: *Entry) void {
        const self: *TestTask = @fieldParentPtr("entry", entry);
        self.told.appendAssumeCapacity(self.number);
    }

    fn dropped(entry: *Entry) void {
        const self: *TestTask = @fieldParentPtr("entry", entry);
        self.told.appendAssumeCapacity(1_000_000 + self.number);
    }
};

test "evt657: the next one of a rank is the oldest of its highest priority, whatever moved, left or joined before" {
    var told: std.ArrayListUnmanaged(u32) = .empty;
    defer told.deinit(testing.allocator);
    // (Behind what it writes down: what still waits is dropped when it ends.)
    var tasks: ScheduledTasks = .init(testing.allocator);
    defer tasks.deinit();
    try told.ensureTotalCapacity(testing.allocator, 4000);
    var random_state: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = random_state.random();
    var all: [2000]TestTask = undefined;
    // Beside the heaps: who waits, by priority and order.
    var waits: std.ArrayListUnmanaged(*TestTask) = .empty;
    defer waits.deinit(testing.allocator);
    var made: u32 = 0;
    while (made < all.len or waits.items.len != 0) {
        const step = random.uintLessThan(u32, 10);
        if (step < 4 and made < all.len) {
            all[made] = .{ .told = &told, .number = made };
            const task = &all[made];
            made += 1;
            tasks.others = made;
            try tasks.queue(&task.entry, @fromBackingInt(random.uintLessThan(u3, 6)));
            try waits.append(testing.allocator, task);
        } else if (waits.items.len == 0) {
            continue;
        } else if (step == 4) {
            const task = waits.items[random.uintLessThan(usize, waits.items.len)];
            try tasks.move(&task.entry, @fromBackingInt(random.uintLessThan(u3, 6)));
        } else if (step == 5) {
            const at = random.uintLessThan(usize, waits.items.len);
            tasks.remove(&waits.items[at].entry);
            try testing.expect(!waits.items[at].entry.waits());
            _ = waits.swapRemove(at);
        } else {
            const rank = random.enumValue(Priority.Rank);
            var next: ?usize = null;
            for (waits.items, 0..) |task, i| {
                if (task.entry.priority.rank() != rank) continue;
                const best = waits.items[next orelse i].entry;
                if (next == null or @backingInt(task.entry.priority) > @backingInt(best.priority) or (task.entry.priority == best.priority and task.entry.order < best.order)) next = i;
            }
            const entry = tasks.first(rank);
            try testing.expectEqual(if (next) |i| &waits.items[i].entry else null, entry);
            if (entry) |one| {
                tasks.remove(one);
                one.run(one);
                try testing.expectEqual(waits.items[next.?].number, told.getLast());
                _ = waits.swapRemove(next.?);
            }
        }
        try testing.expectEqual(waits.items.len, tasks.count());
    }
}

test "evt657: one whose document is not fully active is no next one until it is, and one of a document that goes is dropped" {
    var told: std.ArrayListUnmanaged(u32) = .empty;
    defer told.deinit(testing.allocator);
    // (Behind what it writes down: what still waits is dropped when it ends.)
    var tasks: ScheduledTasks = .init(testing.allocator);
    defer tasks.deinit();
    try told.ensureTotalCapacity(testing.allocator, 100);
    var documents: [2]u8 = undefined;
    var all: [6]TestTask = undefined;
    for (&all, 0..) |*task, i| {
        task.* = .{ .told = &told, .number = @intCast(i) };
        task.entry.document = &documents[i % 2];
        task.entry.document_generation = 7;
        try tasks.queue(&task.entry, .user_blocking);
    }
    // The first document's: 0, 2 and 4 are parked as they come up, and 1 is next all the while.
    tasks.park(&all[0].entry);
    tasks.park(&all[4].entry);
    tasks.park(&all[2].entry);
    try testing.expectEqual(&all[1].entry, tasks.first(.raised).?);
    try testing.expectEqual(@as(usize, 3), tasks.count());
    // One of them changes its priority there, and one leaves.
    try tasks.move(&all[2].entry, .background);
    tasks.remove(&all[4].entry);
    const Active = struct {
        fn is(active: *const u8, entry: *const Entry) ScheduledTasks.Answer {
            return if (entry.document == @as(?*const anyopaque, active)) .runs else .waits;
        }
    };
    tasks.unpark(&documents[1], Active.is);
    try testing.expectEqual(&all[1].entry, tasks.first(.raised).?);
    tasks.unpark(&documents[0], Active.is);
    try testing.expectEqual(&all[0].entry, tasks.first(.raised).?);
    try testing.expectEqual(&all[2].entry, tasks.first(.behind).?);
    tasks.discard(&documents[1], 7);
    try testing.expectEqual(@as(usize, 2), tasks.count());
    try testing.expectEqual(@as(usize, 3), told.items.len);
    tasks.discard(&documents[0], 6);
    try testing.expectEqual(@as(usize, 2), tasks.count());
}
