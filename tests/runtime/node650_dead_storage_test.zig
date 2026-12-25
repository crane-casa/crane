//! The storage of dead objects of one type, kept for the next ones of it (runtime.DeadStorage; GitHub #650).
//!
//! A block that waits is no object, no garbage and no free memory of the heap's: so what a freed block promises has to be
//! promised for it here. What this file pins:
//! - to whoever still names it, it is freed: its slot reads dead, its words and its State read as a freed block's, in a
//!   heap that zeroes and in one that poisons; no walk and no count knows it;
//! - a free of it is a double free and is named one; a write into it is found when it is issued;
//! - it is not issued while it is young: the newest are never, however often one is asked for; past that they go one after
//!   another, backwards from where a draw says;
//! - the objects of a run get their generations in one step, each its own;
//! - never more stay than were made in the busier of the maker's last two periods, beside the newest, and none when all would be too
//!   young: what waits stays through a collection in the middle of a period, and goes when its maker made none in a whole one (GitHub
//!   #1360);
//! - once it is let go of, what its maker made before that leaves nothing in it;
//! - however their objects died, what waits is issued side by side in memory: put back into the order of its addresses, one
//!   safe point in eight at most;
//! - a safe point that frees one collection's dead in slices, with objects made between them, is one: each slice's join the
//!   first's, and none goes before the next collection's;
//! - a safe point that frees the dead of two collections is one too: what the younger one's leave joins what the older one's left;
//! - what ends late, when the maker took a part of the others meanwhile, takes their places;
//! - an object that is no node, whose State's block begins with the engine's word, is kept and issued alike;
//! - of a document's nodes (`openFor`): a few dead beside what waits are in the middle of a period (lane ins653);
//! - the newest wait for the next period, each still a least age old when it is issued: a maker that goes on asks the heap for none;
//! - it waits for `unused_most` collections in a row in which nobody took any or left any, and no longer (GitHub #680).

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const SlabAllocator = runtime.SlabAllocator;
const DeadStorage = runtime.DeadStorage;
const heap = runtime.heap;

const ElementInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [14]u64 = @splat(0),
};
const State = struct { _embedded: ElementInternal };

const no_methods = .{};
const vtable: runtime.VTable = .{
    .name = "Node650Dead",
    .deinit = null,
    .methods_ptr = &no_methods,
    .counted = &runtime.lifetime.node,
    .state_size = @sizeOf(State),
    .state_align = @alignOf(State),
};

const Case = struct {
    scope: BrowserScope,
    engine: *heap.Engine,
    dead: DeadStorage,

    fn start(self: *Case, config: heap.Config) !void {
        self.scope = BrowserScope.init(testing.allocator);
        errdefer self.scope.deinit();
        self.engine = try self.scope.heapEngine();
        self.engine.configureForTest(config);
        self.engine.checks = .report;
        self.dead = .init(testing.allocator, &self.scope.slab, &vtable);
    }

    fn end(self: *Case) void {
        self.dead.letGo();
        self.scope.deinit();
    }

    fn live(self: *Case) usize {
        return self.scope.slab.stats().currently_allocated;
    }

    /// `n` objects, each asked of the storage first, as its maker does. How many came from it.
    fn make(self: *Case, into: []*runtime.Instance) !usize {
        var again: usize = 0;
        for (into) |*inst| {
            if (self.dead.take(State)) |taken| {
                inst.* = taken;
                again += 1;
            } else inst.* = try self.scope.slab.allocWithState(&vtable, State);
            const state: *State = @ptrCast(@alignCast(inst.*.state));
            try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), 0));
            try testing.expect(inst.*.vtable == &vtable and SlabAllocator.generationOf(inst.*) != SlabAllocator.dead_generation and SlabAllocator.lifecycleBitsOf(inst.*) == 0);
            state._embedded.words = @splat(@intFromPtr(inst.*));
        }
        return again;
    }

    /// Each of `dead` ends, where the storage is open. How many stayed.
    fn leave(self: *Case, dead: []const *runtime.Instance) usize {
        var stayed: usize = 0;
        for (dead) |inst| {
            SlabAllocator.markTornDown(inst);
            if (self.dead.keep(inst)) stayed += 1 else SlabAllocator.freeTornDown(&.{inst});
        }
        return stayed;
    }

    /// `free` of a document's nodes, all of which script held.
    fn freeNodes(self: *Case, dead: []const *runtime.Instance) usize {
        self.dead.openFor(dead.len, plenty);
        for (dead) |inst| {
            SlabAllocator.markTornDown(inst);
            if (!self.dead.keep(inst)) SlabAllocator.freeTornDown(&.{inst});
        }
        self.dead.close();
        return self.dead.waiting();
    }

    /// `count` objects that the page made of other kinds, and let go of.
    fn makeOthers(self: *Case, count: usize) !void {
        for (0..count) |_| SlabAllocator.freeWithState(try self.scope.slab.allocWithState(&vtable, State), @sizeOf(State), @alignOf(State));
    }

    /// The first dead object of a collection that found `count` of this one's comes, as DeadObjects.Agent.storageFor is told of it.
    fn collection(self: *Case, count: usize) void {
        self.dead.busy.?.newPeriod();
        self.dead.openNew(count);
    }

    /// The safe point where all of `dead` are freed, and a period's end. How many stayed.
    fn free(self: *Case, dead: []const *runtime.Instance) usize {
        self.dead.open(dead.len);
        for (dead) |inst| {
            SlabAllocator.markTornDown(inst);
            if (!self.dead.keep(inst)) SlabAllocator.freeTornDown(&.{inst});
        }
        self.dead.close();
        return self.dead.waiting();
    }
};

const plenty = 4000;

test "node650: a safe point that frees in slices keeps what each of them frees, and the next one begins anew" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        const young = case.dead.leastAge();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        var issued: std.AutoHashMapUnmanaged(usize, void) = .empty;
        defer issued.deinit(testing.allocator);
        var again: [plenty]*runtime.Instance = undefined;
        var count: usize = 0;
        // Four slices, the object's maker at work after each: the last has the newest of all in it.
        const wanted = [4]usize{ 100, 700, 300, plenty };
        for (0..4) |slice| {
            if (slice == 0) case.dead.open(plenty) else case.dead.openMore();
            for (made[slice * 1000 ..][0..1000]) |inst| {
                SlabAllocator.markTornDown(inst);
                try testing.expect(case.dead.keep(inst));
            }
            case.dead.close();
            try testing.expectEqual((slice + 1) * 1000 - count, case.dead.waiting());
            for (0..@min(wanted[slice], plenty - count)) |_| {
                const inst = case.dead.take(State) orelse break;
                const state: *State = @ptrCast(@alignCast(inst.state));
                state._embedded.words = @splat(1);
                try testing.expect(!(try issued.getOrPut(testing.allocator, @intFromPtr(inst))).found_existing);
                again[count] = inst;
                count += 1;
            }
        }
        // Every one but the newest, and the few that fill no run.
        try testing.expect(count >= plenty - young - DeadStorage.run_length and count <= plenty - young);
        for (made[plenty - young ..]) |inst| try testing.expect(!issued.contains(@intFromPtr(inst)));
        // The next collection's: as many as were made may stay, beside those that nobody could take yet.
        try testing.expectEqual(@as(usize, plenty), case.free(again[0..count]));
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

/// An object that is no node: its block has the engine's word before its State (SlabAllocator).
const Plain = struct { words: [20]u64 = @splat(0) };
const plain_vtable: runtime.VTable = .{
    .name = "Node650DeadPlain",
    .deinit = null,
    .methods_ptr = &no_methods,
    .state_size = @sizeOf(Plain),
    .state_align = @alignOf(Plain),
};

test "node650: storage of objects that are no nodes is kept and issued with the engine's word in it" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        var dead: runtime.DeadObjectStorage = .init(testing.allocator, &case.scope.slab, &plain_vtable);
        defer dead.letGo();
        var made: [plenty]*runtime.Instance = undefined;
        for (0..3) |round| {
            var again: usize = 0;
            for (&made) |*inst| {
                inst.* = if (dead.take(Plain)) |taken| taken: {
                    again += 1;
                    break :taken taken;
                } else try case.scope.slab.allocWithState(&plain_vtable, Plain);
                const state: *Plain = @ptrCast(@alignCast(inst.*.state));
                try testing.expect(std.mem.allEqual(u64, &state.words, 0) and inst.*.engineWord().* == null and inst.*.vtable == &plain_vtable);
                state.words = @splat(@intFromPtr(inst.*));
            }
            try testing.expectEqual(round != 0, again != 0);
            // The newest of the round before, which nobody could take, stay beside this one's.
            const left = dead.waiting();
            dead.open(made.len);
            for (&made) |inst| {
                SlabAllocator.markTornDown(inst);
                if (!dead.keep(inst)) SlabAllocator.freeTornDownObjects(&.{inst});
            }
            dead.close();
            try testing.expectEqual(plenty + left, dead.waiting());
        }
        dead.letGo();
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "node650: storage that waits is freed for whoever still names it, and is no object to a walk or a count" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        const one = made[plenty - 1];
        const state: *const State = @ptrCast(@alignCast(one.state));
        const generation = SlabAllocator.generationOf(one);
        try testing.expectEqual(@as(usize, plenty), case.free(&made));

        // What a freed block reads: zero, or the bug-finding builds' poison (heap.Fill).
        const fill: u8 = if (config.fill == .zero) 0 else 0xdd;
        try testing.expect(SlabAllocator.isResting(one) and generation != SlabAllocator.dead_generation);
        try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(one));
        try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), fill));
        try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(one), fill));
        try testing.expectEqual(before, case.live());
        var walk = case.scope.slab.iterateLive();
        while (walk.next()) |inst| try testing.expect(!SlabAllocator.isResting(inst));
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "node650: a free of storage that waits is a double free, and it still waits" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    var made: [plenty]*runtime.Instance = undefined;
    _ = try case.make(&made);
    const stays = case.free(&made);
    try testing.expectEqual(@as(usize, plenty), stays);
    for ([_]*runtime.Instance{ made[0], made[plenty - 1] }) |inst| {
        SlabAllocator.freeWithState(inst, @sizeOf(State), @alignOf(State));
        try testing.expectEqual(heap.Violation.double_free, case.engine.takeViolation().?);
        case.scope.slab.free(inst);
        try testing.expectEqual(heap.Violation.double_free, case.engine.takeViolation().?);
        try testing.expect(SlabAllocator.isResting(inst));
    }
    try testing.expectEqual(stays, case.dead.waiting());
}

test "node650: a write into storage that waits is found when it is issued, and the object is zero all the same" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        const states: [2]*State = .{ @ptrCast(@alignCast(made[0].state)), @ptrCast(@alignCast(made[1].state)) };
        _ = case.free(&made);
        states[0]._embedded.words[9] = 0x1234;
        @as(*usize, @ptrCast(made[1])).* = 0x5678;
        var caught: usize = 0;
        var more: [plenty]*runtime.Instance = undefined;
        for (0..plenty) |i| {
            _ = try case.make(more[i..][0..1]);
            if (case.engine.takeViolation()) |violation| {
                try testing.expectEqual(heap.Violation.write_after_free, violation);
                try testing.expect(more[i] == made[0] or more[i] == made[1]);
                caught += 1;
            }
        }
        // The first two freed are the oldest: past their least age they go among the others.
        try testing.expectEqual(@as(usize, 2), caught);
        _ = case.free(&more);
    }
}

test "node650: the newest are never issued, and past their least age they go one after another, from where a draw says" {
    var starts: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer starts.deinit(testing.allocator);
    const many = 24;
    for (0..many) |_| {
        var case: Case = undefined;
        try case.start(heap.Config.production);
        defer case.end();
        const young = case.dead.leastAge();
        try testing.expect(young >= 512 and young * (@sizeOf(State) + SlabAllocator.slot_bytes) >= 128 * 1024 - 256);

        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        _ = case.free(&made);
        var place: std.AutoHashMapUnmanaged(usize, usize) = .empty;
        defer place.deinit(testing.allocator);
        for (made, 0..) |inst, i| try place.put(testing.allocator, @intFromPtr(inst), i);

        var more: [plenty + 100]*runtime.Instance = undefined;
        const again = (plenty - young) / DeadStorage.run_length * DeadStorage.run_length;
        try testing.expectEqual(@as(usize, again), try case.make(&more));
        try starts.put(testing.allocator, place.get(@intFromPtr(more[0])).?, {});
        // The one that died before it follows each, and the last that may go the first of all: each once, and none of the newest.
        for (more[0 .. again - 1], more[1..again]) |inst, after| {
            const at = place.get(@intFromPtr(inst)).?;
            try testing.expectEqual(if (at == 0) again - 1 else at - 1, place.get(@intFromPtr(after)).?);
        }
        // Nor do the heap's own fresh blocks come from what waits.
        for (more[again..]) |inst| try testing.expect(!place.contains(@intFromPtr(inst)));
    }
    // Of two hundred places to begin at, not the same few.
    try testing.expect(starts.count() > many / 2);
}

test "node650: the objects of a run have their generations from one add, each its own" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const slab = &case.scope.slab;
    const run = DeadStorage.run_length;
    var made: [plenty]*runtime.Instance = undefined;
    _ = try case.make(&made);
    _ = case.free(&made);
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen.deinit(testing.allocator);
    for (0..3) |_| {
        const first = slab.generationNow();
        for (0..run) |_| {
            const generation = SlabAllocator.generationOf(case.dead.take(State).?);
            // Taken with the run: one that begins a callback meanwhile sees them all as made before it.
            try testing.expect(generation >= first and generation < first + run);
            try testing.expectEqual(first + run, slab.generationNow());
            try testing.expect(!(try seen.getOrPut(testing.allocator, generation)).found_existing);
        }
        // One that the heap makes between two runs.
        const other = try slab.allocWithState(&vtable, State);
        try testing.expectEqual(first + run, SlabAllocator.generationOf(other));
        SlabAllocator.freeWithState(other, @sizeOf(State), @alignOf(State));
    }
}

/// Of a thousand neighbours among `made`, how many are side by side in memory: on one page or on two that meet.
fn sideBySide(made: []const *runtime.Instance) usize {
    const page = 4096;
    var near: usize = 0;
    for (made[1..], made[0 .. made.len - 1]) |one, before| {
        near += @intFromBool(@max(@intFromPtr(one), @intFromPtr(before)) - @min(@intFromPtr(one), @intFromPtr(before)) < page);
    }
    return near * 1000 / (made.len - 1);
}

test "node650: objects that died in no order leave storage that is issued side by side" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        // V8 finds a collection's dead a block of handles at a time, and what a page keeps is between them.
        var prng: std.Random.DefaultPrng = .init(650);
        prng.random().shuffle(*runtime.Instance, &made);
        for (0..24) |_| {
            _ = case.free(&made);
            const again = try case.make(&made);
            try testing.expect(again >= plenty - case.dead.leastAge() - DeadStorage.run_length);
            try testing.expect(sideBySide(made[0..again]) >= 800);
        }
        _ = case.free(&made);
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "node650: storage is put in order one safe point in eight at most" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    var made: [plenty]*runtime.Instance = undefined;
    _ = try case.make(&made);
    var prng: std.Random.DefaultPrng = .init(650);
    var in_order: usize = 0;
    for (0..32) |_| {
        prng.random().shuffle(*runtime.Instance, &made);
        _ = case.free(&made);
        const again = try case.make(&made);
        in_order += @intFromBool(sideBySide(made[0..again]) >= 800);
    }
    try testing.expectEqual(@as(usize, 4), in_order);
    _ = case.free(&made);
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: what is left of each run when the storage goes, the one under way and the one after it among them, goes once" {
    // Up to two runs and a half taken, with and without older runs behind them.
    for ([_]usize{ 0, 1, 15, 16, 17, 40 }) |taken| for ([_]usize{ 1000, 1100, plenty }) |many| {
        var case: Case = undefined;
        try case.start(heap.Config.debug_default);
        defer case.end();
        const before = case.live();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(made[0..many]);
        const waiting = case.free(made[0..many]);
        try testing.expectEqual(if (many <= case.dead.leastAge()) 0 else many, waiting);
        const again = try case.make(made[0..taken]);
        try testing.expectEqual(waiting - again, case.dead.waiting());
        case.dead.letGo();
        try testing.expectEqual(@as(usize, 0), case.dead.waiting());
        try testing.expectEqual(before + taken, case.live());
        for (made[0..taken]) |inst| SlabAllocator.freeWithState(inst, @sizeOf(State), @alignOf(State));
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    };
}

test "node650: one after another with a keeper, dead objects stay as one by one" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        case.dead.open(made.len);
        var keeper = case.dead.keeper();
        try testing.expectEqual(@as(u32, plenty), keeper.room);
        for (made[0..3000]) |inst| {
            SlabAllocator.markTornDown(inst);
            keeper.keep(@alignCast(inst));
        }
        case.dead.kept(keeper);
        for (made[3000..]) |inst| {
            SlabAllocator.markTornDown(inst);
            try testing.expect(case.dead.keep(inst));
        }
        case.dead.close();
        try testing.expectEqual(@as(usize, plenty), case.dead.waiting());
        for (made) |inst| try testing.expect(SlabAllocator.isResting(inst));
        var more: [plenty]*runtime.Instance = undefined;
        try testing.expect(try case.make(&more) >= plenty - case.dead.leastAge() - DeadStorage.run_length);
        try testing.expectEqual(null, case.engine.takeViolation());
        _ = case.free(&more);
    }
}

/// How many may wait for a maker whose busiest period made `made`: as many, and the newest, of which there may be a run less one more.
fn mostFor(case: *const Case, made: usize) usize {
    return made + case.dead.leastAge() + DeadStorage.run_length - 1;
}

test "node650: no more stay than were made, none that would all be too young, and what nobody took goes at the next safe point" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const young = case.dead.leastAge();
    const before = case.live();
    var others: [plenty]*runtime.Instance = undefined;
    for (&others) |*inst| inst.* = try case.scope.slab.allocWithState(&vtable, State);

    // Two thousand made, four thousand dead.
    var made: [2000]*runtime.Instance = undefined;
    _ = try case.make(&made);
    try testing.expectEqual(@as(usize, 2000), case.free(&others));
    // Nothing made since: they go, and so do the next dead.
    try testing.expectEqual(@as(usize, 0), case.free(&made));
    try testing.expectEqual(before, case.live());

    // Fewer than the least age: the heap's at once.
    var few: [512]*runtime.Instance = undefined;
    try testing.expect(few.len <= young);
    _ = try case.make(&few);
    try testing.expectEqual(@as(usize, 0), case.free(&few));

    // Let go of, all of it.
    _ = try case.make(&made);
    _ = try case.make(&others);
    try testing.expectEqual(@as(usize, plenty), case.free(&others));
    case.dead.letGo();
    try testing.expectEqual(@as(usize, 0), case.dead.waiting());
    try testing.expectEqual(null, case.dead.take(State));
    _ = case.free(&made);
    try testing.expectEqual(before, case.live());
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: the dead of two collections that are freed at one safe point stay together, as many as were made" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const before = case.live();
    const young = case.dead.leastAge();
    var busy: DeadStorage.Busy = .{};
    case.dead.busy = &busy;
    var made: [plenty]*runtime.Instance = undefined;
    var waits: usize = 0;
    // How many of them the older collection found.
    for ([_]usize{ 100, 3000, 1000, 100 }) |older| {
        try testing.expectEqual((waits -| young) / DeadStorage.run_length * DeadStorage.run_length, try case.make(&made));
        // A script that was in no call's return between the two: nobody could take one of the older one's before the younger one's came.
        const left = case.dead.waiting();
        case.collection(older);
        const stayed = case.leave(made[0..older]);
        // (So few that all would be too young, with the newest of the round before, are the heap's.)
        try testing.expectEqual(if (left + older > young) older else 0, stayed);
        case.collection(plenty - older);
        try testing.expectEqual(plenty - older, case.leave(made[older..]));
        case.dead.close();
        waits = left + stayed + plenty - older;
        try testing.expectEqual(waits, case.dead.waiting());
        try testing.expectEqual(before, case.live());
    }
    // A third collection's dead were never made here: no more stay than were made.
    var others: [plenty]*runtime.Instance = undefined;
    for (&others) |*inst| inst.* = try case.scope.slab.allocWithState(&vtable, State);
    _ = try case.make(&made);
    const left = case.dead.waiting();
    for ([_][]const *runtime.Instance{ made[0..2000], made[2000..], &others }, [_]usize{ 2000, 2000, 0 }) |dead, stay| {
        case.collection(dead.len);
        // (Of the newest there may be a run less one more than `left`.)
        const stayed = case.leave(dead);
        try testing.expect(stayed >= stay and stayed <= stay + DeadStorage.run_length);
    }
    case.dead.close();
    try testing.expect(case.dead.waiting() >= plenty + left and case.dead.waiting() <= mostFor(&case, plenty));
    // The page makes others, and none of these: they go.
    try case.makeOthers(plenty);
    case.collection(0);
    case.dead.close();
    try testing.expectEqual(@as(usize, 0), case.dead.waiting());
    try testing.expectEqual(before, case.live());
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: a safe point has to do with the storage whose maker made an object since the last one, or that keeps some, and with no other" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const before = case.live();
    var busy: DeadStorage.Busy = .{};
    var others: [3]DeadStorage = undefined;
    for (&others) |*one| {
        one.* = .init(testing.allocator, &case.scope.slab, &vtable);
        one.busy = &busy;
    }
    defer for (&others) |*one| one.letGo();
    case.dead.busy = &busy;
    try testing.expectEqual(null, busy.first);

    // One maker makes some, and they die: its storage is opened, keeps them, and is asked again.
    var made: [1500]*runtime.Instance = undefined;
    _ = try case.make(&made);
    try testing.expectEqual(@as(?*DeadStorage, &case.dead), busy.first);
    try testing.expectEqual(null, case.dead.next_busy);
    busy.open(made.len);
    for (made) |inst| {
        SlabAllocator.markTornDown(inst);
        try testing.expect(case.dead.keep(inst));
    }
    busy.close();
    try testing.expectEqual(made.len, case.dead.waiting());
    try testing.expectEqual(@as(?*DeadStorage, &case.dead), busy.first);
    // Nobody took one: they go at the next, and the memory of their list, and it has nothing more to do with it.
    try testing.expect(case.dead.dead.capacity >= made.len);
    busy.open(10);
    busy.close();
    try testing.expectEqual(@as(usize, 0), case.dead.waiting());
    try testing.expectEqual(@as(usize, 0), case.dead.dead.capacity);
    try testing.expectEqual(null, busy.first);
    try testing.expectEqual(before, case.live());

    // Each is there once, whatever order they come and go in.
    for ([_]usize{ 0, 1, 2, 1 }) |i| try testing.expectEqual(null, others[i].take(State));
    _ = try case.make(&made);
    var listed: usize = 0;
    var at = busy.first;
    while (at) |one| : (at = one.next_busy) listed += 1;
    try testing.expectEqual(@as(usize, 4), listed);
    others[1].letGo();
    others[0].letGo();
    try testing.expectEqual(@as(?*DeadStorage, &case.dead), busy.first);
    try testing.expectEqual(@as(?*DeadStorage, &others[2]), case.dead.next_busy);
    try testing.expectEqual(null, others[2].next_busy);
    busy.letGo();
    try testing.expectEqual(null, busy.first);
    for (made) |inst| {
        SlabAllocator.markTornDown(inst);
        SlabAllocator.freeTornDown(&.{inst});
    }
    try testing.expectEqual(before, case.live());
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: a storage that was let go of keeps none of what its maker had made, for nobody would find it on the list" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const before = case.live();
    var busy: DeadStorage.Busy = .{};
    case.dead.busy = &busy;
    var made: [plenty]*runtime.Instance = undefined;
    _ = try case.make(&made);
    // They live when it goes, and then die: at a memory notice, whose own collection finds them, and at an idle turn.
    busy.letGo();
    try testing.expectEqual(null, busy.first);
    try testing.expectEqual(@as(usize, 0), case.free(&made));
    try testing.expectEqual(before, case.live());
    // Its maker makes others: it is on the list again, and keeps as many.
    _ = try case.make(&made);
    try testing.expectEqual(@as(?*DeadStorage, &case.dead), busy.first);
    try testing.expectEqual(made.len, case.free(&made));
    busy.letGo();
    try testing.expectEqual(@as(usize, 0), case.dead.waiting());
    try testing.expectEqual(before, case.live());
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: without memory for the list every dead object is the heap's" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    _ = try scope.heapEngine();
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var dead: DeadStorage = .init(failing.allocator(), &scope.slab, &vtable);
    defer dead.letGo();
    var made: [plenty]*runtime.Instance = undefined;
    for (&made) |*inst| inst.* = dead.take(State) orelse try scope.slab.allocWithState(&vtable, State);
    dead.open(made.len);
    for (&made) |inst| {
        SlabAllocator.markTornDown(inst);
        try testing.expect(!dead.keep(inst));
        SlabAllocator.freeTornDown(&.{inst});
    }
    dead.close();
}

test "ins653: a safe point that frees a few nodes is in the middle of a period, and one that frees many ends it" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        // As many as were made may stay, a hundred more than die.
        try testing.expectEqual(@as(usize, plenty - 100), case.freeNodes(made[0 .. plenty - 100]));
        // A few join them, as far as that goes.
        try testing.expectEqual(@as(usize, plenty - 60), case.freeNodes(made[plenty - 100 .. plenty - 60]));
        // The maker goes on, and a few die in the middle of it.
        var some: [1000]*runtime.Instance = undefined;
        var others: [1000]*runtime.Instance = undefined;
        try testing.expectEqual(some.len, try case.make(&some));
        try testing.expectEqual(@as(usize, plenty - 1000), case.freeNodes(made[plenty - 60 ..]));
        try testing.expectEqual(others.len, try case.make(&others));
        try testing.expectEqual(@as(usize, plenty - 2000), case.dead.waiting());
        // Many, and the maker took less than was there: what it left stays, and they join it.
        try testing.expectEqual(@as(usize, plenty - 2000 + some.len), case.freeNodes(&some));
        // So it does where none are made from one collection to the next, whatever that one finds. The page makes others: all goes.
        for ([_]usize{ plenty - 1000, plenty - 1000, 0 }, 0..) |stay, collection| {
            if (collection == 2) try case.makeOthers(1000);
            case.dead.openFor(if (collection == 0) 0 else plenty, 0);
            case.dead.close();
            try testing.expectEqual(stay, case.dead.waiting());
        }
        case.dead.letGo();
        for (others) |inst| SlabAllocator.freeWithState(inst, @sizeOf(State), @alignOf(State));
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "ins653: when the maker took nearly all, the newest are the first of its next period, and a least age old when they are issued" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        const young = case.dead.leastAge();
        var died: std.AutoHashMapUnmanaged(usize, usize) = .empty;
        defer died.deinit(testing.allocator);
        var deaths: usize = 0;
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        for (0..6) |round| {
            for (made) |inst| {
                try died.put(testing.allocator, @intFromPtr(inst), deaths);
                deaths += 1;
            }
            const waiting = case.freeNodes(&made);
            // What the period made, and the newest of the one before.
            try testing.expect(waiting >= plenty and waiting <= plenty + young + DeadStorage.run_length);
            var again: usize = 0;
            for (&made) |*inst| {
                inst.* = if (case.dead.take(State)) |taken| taken: {
                    again += 1;
                    try testing.expect(deaths - 1 - died.get(@intFromPtr(taken)).? >= young);
                    break :taken taken;
                } else try case.scope.slab.allocWithState(&vtable, State);
            }
            // The first has none before it.
            try testing.expect(if (round == 0) again <= plenty - young else again > plenty - DeadStorage.run_length);
        }
        // Two collections with nothing made between them: the second one's join the first one's. A period in which the page made others
        // alone: all goes.
        _ = case.freeNodes(made[0 .. plenty / 2]);
        try testing.expect(case.dead.waiting() >= plenty / 2);
        try testing.expect(case.freeNodes(made[plenty / 2 ..]) >= plenty);
        try case.makeOthers(plenty);
        case.dead.openFor(2 * plenty, 0);
        case.dead.close();
        try testing.expectEqual(@as(usize, 0), case.dead.waiting());
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "node650: a maker of objects that takes nearly all asks the heap for none from its third period on, and each is a least age old" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        const young = case.dead.leastAge();
        // Beside other storages of the agent's (`Busy.newPeriod`).
        var busy: DeadStorage.Busy = .{};
        case.dead.busy = &busy;
        var died: std.AutoHashMapUnmanaged(usize, usize) = .empty;
        defer died.deinit(testing.allocator);
        var deaths: usize = 0;
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        for (0..6) |round| {
            for (made) |inst| {
                try died.put(testing.allocator, @intFromPtr(inst), deaths);
                deaths += 1;
            }
            // What the period made, and the newest of the one before.
            const newest = if (round == 0) 0 else case.dead.waiting();
            case.collection(made.len);
            try testing.expectEqual(made.len, case.leave(&made));
            case.dead.close();
            try testing.expectEqual(newest + plenty, case.dead.waiting());
            try testing.expect(case.dead.waiting() <= plenty + young + DeadStorage.run_length);
            var again: usize = 0;
            for (&made) |*inst| {
                inst.* = if (case.dead.take(State)) |taken| taken: {
                    again += 1;
                    try testing.expect(deaths - 1 - died.get(@intFromPtr(taken)).? >= young);
                    break :taken taken;
                } else try case.scope.slab.allocWithState(&vtable, State);
            }
            try testing.expect(if (round == 0) again <= plenty - young else again > plenty - DeadStorage.run_length);
        }
        // Its dead do not come any more: those that wait stay at the end of the period in which it made some, and through collections
        // with nothing made between them, and go with the end of the next.
        const waits = case.dead.waiting();
        try testing.expect(waits >= young);
        for (0..3) |_| {
            busy.newPeriod();
            try testing.expectEqual(waits, case.dead.waiting());
        }
        try case.makeOthers(plenty);
        busy.newPeriod();
        try testing.expectEqual(@as(usize, 0), case.dead.waiting());
        try testing.expectEqual(null, busy.first);
        // The next period made less than a least age: nothing waits.
        _ = case.free(&made);
        var few: [100]*runtime.Instance = undefined;
        _ = try case.make(&few);
        try testing.expectEqual(@as(usize, 0), case.free(&few));
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
        case.dead.letGo();
    }
}

test "node650: what waits stays through a collection in the middle of its maker's period, whatever that one found" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| for ([_]usize{ 0, 16, 700, 2000, 3000 }) |taken| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        const young = case.dead.leastAge();
        var others: [plenty]*runtime.Instance = undefined;
        for (&others) |*inst| inst.* = try case.scope.slab.allocWithState(&vtable, State);
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        try testing.expectEqual(@as(usize, plenty), case.freeNodes(&made));
        // The maker is at its next ones when a collection comes that finds as many dead of others: right behind the first, or a full one in
        // the middle of them.
        var next: [plenty]*runtime.Instance = undefined;
        try testing.expectEqual(taken, try case.make(next[0..taken]));
        const waits = case.freeNodes(&others);
        // As many as it may want, those that it had among them.
        try testing.expect(waits >= plenty and waits <= mostFor(&case, plenty));
        const again = try case.make(next[taken..]);
        errdefer std.debug.print("{d} taken before the collection, {d} of {d} after it, {d} waited\n", .{ taken, again, plenty - taken, waits });
        try testing.expect(again >= @min(plenty - taken, plenty - young - DeadStorage.run_length));
        // And a page that goes on so asks the heap for none.
        for (0..4) |_| {
            for (&others) |*inst| inst.* = try case.scope.slab.allocWithState(&vtable, State);
            _ = case.freeNodes(&next);
            const first = try case.make(next[0..taken]);
            _ = case.freeNodes(&others);
            const rest = try case.make(next[taken..]);
            errdefer std.debug.print("{d} and {d} of {d} were written where others died\n", .{ first, rest, plenty });
            try testing.expect(first + rest >= plenty - DeadStorage.run_length);
        }
        _ = case.freeNodes(&next);
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    };
}

test "node650: what ends late takes the places of those that the maker took meanwhile" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        // A page's callbacks drop what they made; those of the callback before are found with this one's, and end when it is over.
        var older: [1500]*runtime.Instance = undefined;
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&older);
        _ = try case.make(&made);
        case.dead.openFor(older.len + made.len, plenty);
        try testing.expectEqual(made.len, case.leave(&made));
        case.dead.close();
        var next: [3000]*runtime.Instance = undefined;
        try testing.expectEqual(next.len, try case.make(&next));
        case.dead.openMore();
        try testing.expectEqual(older.len, case.leave(&older));
        case.dead.close();
        try testing.expectEqual(plenty - next.len + older.len, case.dead.waiting());
        // The maker goes on, and is given those that waited and these, but for the newest.
        var rest: [plenty - next.len + older.len]*runtime.Instance = undefined;
        try testing.expect(try case.make(&rest) >= rest.len - case.dead.leastAge() - 2 * DeadStorage.run_length);
        _ = case.freeNodes(&next);
        case.dead.openMore();
        _ = case.leave(&rest);
        case.dead.close();
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "node650: where the maker makes less from period to period, what waited longest goes first" {
    var case: Case = undefined;
    try case.start(heap.Config.production);
    defer case.end();
    const before = case.live();
    var made: [plenty]*runtime.Instance = undefined;
    _ = try case.make(&made);
    _ = case.freeNodes(&made);
    // A thousand a period from here: after the second no more than those and the newest wait.
    var some = made[0..1000].*;
    var newest: [900]*runtime.Instance = undefined;
    try testing.expect(newest.len <= case.dead.leastAge());
    for (0..2) |_| {
        newest = some[some.len - newest.len ..].*;
        try testing.expectEqual(some.len, try case.make(&some));
        _ = case.freeNodes(&some);
    }
    // (What the maker takes is counted by the run.)
    try testing.expect(case.dead.waiting() >= some.len and case.dead.waiting() <= mostFor(&case, some.len + DeadStorage.run_length));
    // The newest of the first, which nobody could take in the second, are the youngest that waited when so many went.
    for (newest) |inst| try testing.expect(SlabAllocator.isResting(inst));
    try testing.expectEqual(before, case.live());
    try testing.expectEqual(null, case.engine.takeViolation());
}

test "node650: what waits goes when the page went over to others and its maker made next to none, and stays when all is less" {
    for ([_]usize{ 0, 32, 600 }, [_]bool{ false, false, true }) |few, alone| {
        var case: Case = undefined;
        try case.start(heap.Config.production);
        defer case.end();
        const before = case.live();
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        try testing.expectEqual(@as(usize, plenty), case.freeNodes(&made));
        var some: [600]*runtime.Instance = undefined;
        try testing.expectEqual(few, try case.make(some[0..few]));
        if (!alone) try case.makeOthers(plenty);
        // As many died, those few among them.
        case.dead.openFor(plenty, plenty);
        const stayed = case.leave(some[0..few]);
        case.dead.close();
        errdefer std.debug.print("{d} made, {d} of them stayed, {d} wait\n", .{ few, stayed, case.dead.waiting() });
        try testing.expectEqual(if (alone) few else 0, stayed);
        try testing.expectEqual(@as(usize, if (alone) plenty else 0), case.dead.waiting());
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}

test "parse2: what waits goes after some collections in a row in which nobody took one or left one, and what was made still counts" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var case: Case = undefined;
        try case.start(config);
        defer case.end();
        const before = case.live();
        var busy: DeadStorage.Busy = .{};
        case.dead.busy = &busy;
        var made: [plenty]*runtime.Instance = undefined;
        _ = try case.make(&made);
        const rounds = 2 * DeadStorage.unused_most;
        const run = DeadStorage.run_length;
        // Some stand: as many more may stay later.
        const standing = made[plenty - rounds * run ..].*;
        const died = plenty - rounds * run;
        try testing.expectEqual(@as(usize, died), case.freeNodes(made[0..died]));
        // The collection that found them, and many in the middle of the maker's next ones: a run between two is enough.
        busy.collectionOver();
        try testing.expectEqual(@as(usize, died), case.dead.waiting());
        var kept: [rounds * run]*runtime.Instance = undefined;
        for (1..rounds + 1) |taken| {
            try testing.expectEqual(@as(usize, run), try case.make(kept[(taken - 1) * run ..][0..run]));
            busy.collectionOver();
            try testing.expectEqual(died - taken * run, case.dead.waiting());
        }
        // As many go and come each time: it stands as it stood before, and is used.
        const waits = died - rounds * run + run;
        for (0..rounds) |round| {
            try testing.expectEqual(@as(usize, waits), case.freeNodes(kept[0..run]));
            busy.collectionOver();
            if (round + 1 < rounds) try testing.expectEqual(@as(usize, run), try case.make(kept[0..run]));
        }
        // And as many as it takes that nobody did either before: all of it goes, but the maker made some, and those count when
        // they die.
        for (1..DeadStorage.unused_most) |_| {
            busy.collectionOver();
            try testing.expectEqual(@as(usize, waits), case.dead.waiting());
        }
        busy.collectionOver();
        try testing.expectEqual(@as(usize, 0), case.dead.waiting());
        try testing.expectEqual(before + kept.len - run + standing.len, case.live());
        try testing.expectEqual(@as(?*DeadStorage, &case.dead), busy.first);
        _ = try case.make(&made);
        try testing.expectEqual(made.len, case.freeNodes(&made));
        for (0..DeadStorage.unused_most) |_| busy.collectionOver();
        try testing.expectEqual(made.len, case.dead.waiting());
        busy.collectionOver();
        try testing.expectEqual(@as(usize, 0), case.dead.waiting());
        // Nothing was made since: no safe point has to do with it, and the list's memory went too.
        try testing.expectEqual(null, busy.first);
        try testing.expectEqual(@as(usize, 0), case.dead.dead.capacity);
        for (kept[run..]) |inst| SlabAllocator.freeWithState(inst, @sizeOf(State), @alignOf(State));
        for (standing) |inst| SlabAllocator.freeWithState(inst, @sizeOf(State), @alignOf(State));
        try testing.expectEqual(before, case.live());
        try testing.expectEqual(null, case.engine.takeViolation());
    }
}
