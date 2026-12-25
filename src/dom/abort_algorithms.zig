//! DOM § 3.3 "abort algorithms", as the hook other specifications reach.
//!
//! An AbortSignal's abort algorithms are spec-internal: no IDL member adds
//! one, yet Streams (`pipeTo`'s step 14), Fetch and `addEventListener`'s
//! `signal` option all need to. The list itself lives in the AbortSignal
//! impl's state and is freed with it; this module is only the seam between
//! that impl and its consumers, so neither imports the other's impl - the
//! same shape as `mutation.zig`'s insertion-steps registry.
//!
//! AbortSignal installs the implementation once, at process start
//! (process_start.zig) - before any page runs. Installed by the first signal
//! instead, `fetch(url)`, which asks for a dependent signal from « » (the
//! Request constructor's step 30), found none on a page that had made no
//! signal yet (docs/lessons/architecture-a-threadlocal-hook-installed-by-the-first-owner.md).
//!
//! lint-impls: hook for AbortSignal

const std = @import("std");
const AddressPlaces = @import("infra").AddressPlaces;
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;
const invariant = @import("invariant");
const runtime = @import("runtime");

/// An abort algorithm: `run(ctx)` once, when the signal is aborted. `ctx`
/// identifies it for removal. The signal holds the algorithm until it runs
/// or is removed; `drop(ctx)`, when given, is called instead of `run` for an
/// algorithm the signal discards unrun because the signal itself is going
/// away - the one place that can free a `ctx` nobody else holds.
pub const Algorithm = struct {
    ctx: *anyopaque,
    run: *const fn (ctx: *anyopaque) void,
    drop: ?*const fn (ctx: *anyopaque) void = null,
};

/// A signal's abort algorithms, in the order they were added, each under its `ctx`, which is no other's.
///
/// One leaves in as many steps however many there are (GitHub #891): the signal that a page gives all its requests and listeners has
/// thousands, and each of them went over the others. From among many one leaves its place empty, till half the places are and the
/// others move together. Blink's are in a linked hash set (core/dom/abort_signal.h `abort_algorithms_`); WebKit's in a Vector that
/// is searched for an identifier (dom/AbortSignal.h `m_algorithms`).
pub const List = struct {
    items: std.ArrayListUnmanaged(Algorithm) = .empty,
    /// How many the abort steps have run or are running, the first ones (`next`): they are over, and nobody's to take off.
    begun: u32 = 0,
    /// How many places behind those are empty.
    empty: u32 = 0,
    /// Where each of many is, by its `ctx`. With fewer, one is searched for from the end, where most of those that leave are.
    places: ?*AddressPlaces = null,

    pub fn add(self: *List, allocator: std.mem.Allocator, algorithm: Algorithm) std.mem.Allocator.Error!void {
        try self.items.append(allocator, algorithm);
        AddressPlaces.added(&self.places, allocator, Algorithm, self.items.items, self.begun, addressOf);
        // Without one no place is empty.
        if (self.places == null) self.settle();
    }

    fn addressOf(algorithm: Algorithm) usize {
        return @intFromPtr(algorithm.ctx);
    }

    /// Take the algorithm of `ctx` off, if it is there and has not begun: whether it was.
    pub fn remove(self: *List, ctx: *anyopaque) bool {
        const places = self.places orelse {
            var place = self.items.items.len;
            while (place > self.begun) {
                place -= 1;
                if (self.items.items[place].ctx != ctx) continue;
                _ = self.items.orderedRemove(place);
                return true;
            }
            return false;
        };
        const place = places.take(@intFromPtr(ctx)) orelse return false;
        self.items.items[place].run = &vacated;
        self.empty += 1;
        // The last place is an algorithm's.
        while (self.items.items.len > self.begun and self.items.items[self.items.items.len - 1].run == &vacated) {
            self.items.items.len -= 1;
            self.empty -= 1;
        }
        if (self.empty > self.count()) self.settle();
        return true;
    }

    fn vacated(_: *anyopaque) void {
        invariant.fail(@src(), "an abort algorithm that was taken off its signal is never run");
    }

    /// Move the algorithms that have not begun together, in their order.
    fn settle(self: *List) void {
        if (self.empty == 0) return;
        var to: usize = self.begun;
        for (self.items.items[self.begun..]) |algorithm| {
            if (algorithm.run == &vacated) continue;
            self.items.items[to] = algorithm;
            if (self.places) |places| places.moved(addressOf(algorithm), to);
            to += 1;
        }
        self.items.items.len = to;
        self.empty = 0;
    }

    /// The first algorithm that has not begun, which begins now; null when all have. What the caller does with it may take others
    /// off, and adds none.
    pub fn next(self: *List) ?Algorithm {
        while (self.begun < self.items.items.len) {
            const algorithm = self.items.items[self.begun];
            self.begun += 1;
            if (algorithm.run == &vacated) {
                self.empty -= 1;
                continue;
            }
            if (self.places) |places| _ = places.take(addressOf(algorithm));
            return algorithm;
        }
        return null;
    }

    /// Whether it has never held one, and so has no memory of its own to give back.
    pub inline fn isUntouched(self: *const List) bool {
        return self.items.capacity == 0;
    }

    /// How many have not begun.
    pub fn count(self: *const List) usize {
        return self.items.items.len - self.begun - self.empty;
    }

    /// Forget them all, with the list's memory.
    pub fn clearAndFree(self: *List, allocator: std.mem.Allocator) void {
        AddressPlaces.forget(&self.places, allocator);
        self.items.deinit(allocator);
        self.* = .{};
    }
};

/// What AbortSignal supplies.
pub const Implementation = struct {
    add: *const fn (signal: *runtime.Instance, algorithm: Algorithm) anyerror!void,
    remove: *const fn (signal: *runtime.Instance, ctx: *anyopaque) void,
    remove_listed: *const fn (signal: *runtime.Instance, ctx: *anyopaque) bool,
    create_dependent: *const fn (ctx: runtime.Context, signals: []const *runtime.Instance) anyerror!*runtime.Instance,
    make_dependent: *const fn (signal: *runtime.Instance, signals: []const *runtime.Instance) anyerror!void,
    /// DOM "signal abort" on `signal` with `reason` (borrowed; undefined for
    /// none, which makes a new "AbortError" DOMException).
    signal_abort: *const fn (signal: *runtime.Instance, reason: runtime.JSValue, kept: Kept) anyerror!void,
    /// The same of a new signal, whose own wrapper has the reason in `reason_place` already (`signalAbortInPlace`).
    signal_abort_in_place: *const fn (signal: *runtime.Instance) void,
};

/// The place that every signal's wrapper has for its abort reason (engine.keepValueInPlace).
pub const reason_place: u8 = 0;

/// Whether the caller of "signal abort" says that the signal stays to the end
/// of the steps, whatever the script that they run lets go of: a page's script
/// that calls `controller.abort()` has the controller's wrapper in its frame,
/// and that names the signal's.
pub const Kept = enum { by_caller, unasked };

/// The message of abort()'s reason, a new "AbortError" DOMException: DOM
/// leaves it to the implementation. Probed 2026-11-22 (lane react1): Chrome
/// "signal is aborted without reason", Firefox "The operation was aborted. ",
/// Safari "The operation was aborted."; golden rule 2 with all three
/// differing, mechanism by mechanism (the wording Firefox's and Safari's, no
/// trailing space Chrome's and Safari's): Safari's string.
/// tests/wpt/crane/react1-abort-reason-messages.html.
pub const default_message = "The operation was aborted.";

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by AbortSignal's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// "Add an algorithm to an AbortSignal": does nothing if the signal is
/// already aborted (step 1), otherwise appends it (step 2).
pub fn add(signal: *runtime.Instance, algorithm: Algorithm) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.add(signal, algorithm);
}

/// DOM § 3.3 "create a dependent abort signal" from `signals`, using
/// AbortSignal, in `ctx`'s realm - as Fetch's Request constructor and
/// clone() do.
pub fn createDependent(ctx: runtime.Context, signals: []const *runtime.Instance) !*runtime.Instance {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.create_dependent(ctx, signals);
}

/// The same, using another interface that inherits from AbortSignal: `signal`,
/// a new object of it, is made the dependent signal (steps 2 to 4).
pub fn makeDependent(signal: *runtime.Instance, signals: []const *runtime.Instance) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.make_dependent(signal, signals);
}

/// DOM § 3.3 "signal abort" given `signal` and `reason` (borrowed; undefined
/// when not given): AbortController's abort() runs it on its signal. An error
/// is one from before the first step was taken.
pub fn signalAbort(signal: *runtime.Instance, reason: runtime.JSValue, kept: Kept) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.signal_abort(signal, reason, kept);
}

/// "Signal abort" of `signal`, a new one that nobody listens to and nobody follows, whose wrapper has the reason in `reason_place`: a
/// controller's that a page aborted before anybody asked for its signal (AbortController's `first_signal`).
pub fn signalAbortInPlace(signal: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    impl.signal_abort_in_place(signal);
}

/// "Remove an algorithm from an AbortSignal": every algorithm whose `ctx`
/// is `ctx`. One the abort steps have not come to is not run any more.
pub fn remove(signal: *runtime.Instance, ctx: *anyopaque) void {
    const impl = implementation.get() orelse return;
    impl.remove(signal, ctx);
}

/// "Remove an algorithm from an AbortSignal" for an owner that frees `ctx`
/// once it is off the signal: removes the algorithm whose `ctx` is `ctx`,
/// and says whether the signal still listed it. True means it never runs, also
/// while the signal's abort steps go over the list ("run the abort steps" step
/// 1) and have yet to come to it. False for one that runs or has run, one the
/// signal never held and one it dropped. The owner frees `ctx` only on true; on
/// false the algorithm's `run` (or no one) holds it.
pub fn removeListed(signal: *runtime.Instance, ctx: *anyopaque) bool {
    const impl = implementation.get() orelse return false;
    return impl.remove_listed(signal, ctx);
}

test "add without an installed implementation reports NotSupported, remove is a no-op" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation neither call reaches it.
    var signal: runtime.Instance = undefined;
    var ctx: u8 = 0;
    const noop = struct {
        fn run(_: *anyopaque) void {}
    }.run;
    try std.testing.expectError(error.NotSupported, add(&signal, .{ .ctx = &ctx, .run = noop }));
    remove(&signal, &ctx);
    try std.testing.expect(!removeListed(&signal, &ctx));
}

/// An algorithm of the list's tests: `ctx` is where its number stands, and `run` writes it down.
const Numbered = struct {
    number: u32,
    ran: *std.ArrayListUnmanaged(u32),

    fn run(ctx: *anyopaque) void {
        const self: *Numbered = @ptrCast(@alignCast(ctx));
        self.ran.appendAssumeCapacity(self.number);
    }

    fn algorithm(self: *Numbered) Algorithm {
        return .{ .ctx = self, .run = run };
    }
};

test "algorithms run in the order they were added, whichever of them were taken off, before and meanwhile" {
    const allocator = std.testing.allocator;
    var random_state = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = random_state.random();
    // Few, whose places nothing keeps, and many.
    for ([_]usize{ 3, AddressPlaces.from - 1, AddressPlaces.from, 500 }) |many| {
        var ran: std.ArrayListUnmanaged(u32) = try .initCapacity(allocator, many);
        defer ran.deinit(allocator);
        const all = try allocator.alloc(Numbered, many);
        defer allocator.free(all);
        for (all, 0..) |*one, i| one.* = .{ .number = @intCast(i), .ran = &ran };
        var list: List = .{};
        defer list.clearAndFree(allocator);
        // What it holds, by the standard's own steps.
        var expected: std.ArrayListUnmanaged(u32) = .empty;
        defer expected.deinit(allocator);
        for (0..6 * many) |_| {
            const one = &all[random.uintLessThan(usize, many)];
            const at = std.mem.indexOfScalar(u32, expected.items, one.number);
            try std.testing.expectEqual(at != null, list.remove(one));
            if (at) |i| _ = expected.orderedRemove(i);
            if (random.uintLessThan(u32, 3) != 0) {
                try list.add(allocator, one.algorithm());
                try expected.append(allocator, one.number);
            }
            try std.testing.expectEqual(expected.items.len, list.count());
        }
        // Each one that runs takes one off that has yet to, or tries to.
        var begun: usize = 0;
        while (list.next()) |algorithm| {
            try std.testing.expect(!list.isUntouched());
            algorithm.run(algorithm.ctx);
            begun += 1;
            const other = &all[random.uintLessThan(usize, many)];
            const at = std.mem.indexOfScalar(u32, expected.items[begun..], other.number);
            try std.testing.expectEqual(at != null, list.remove(other));
            if (at) |i| _ = expected.orderedRemove(begun + i);
            try std.testing.expectEqual(expected.items.len - begun, list.count());
        }
        try std.testing.expectEqualSlices(u32, expected.items, ran.items);
    }
}

test "a list of algorithms goes on without a table there is no memory for" {
    var all: [3 * AddressPlaces.from]Numbered = undefined;
    var ran: std.ArrayListUnmanaged(u32) = .empty;
    for (&all, 0..) |*one, i| one.* = .{ .number = @intCast(i), .ran = &ran };
    // Every allocation from the one with this number on fails.
    for (0..24) |fail_index| {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_index });
        const allocator = failing.allocator();
        var list: List = .{};
        defer list.clearAndFree(allocator);
        var added: usize = 0;
        for (&all) |*one| {
            list.add(allocator, one.algorithm()) catch break;
            added += 1;
        }
        for (all[0..added], 0..) |*one, i| if (i % 3 != 0) try std.testing.expect(list.remove(one));
        for (all[0..added], 0..) |*one, i| try std.testing.expectEqual(i % 3 == 0, list.remove(one));
        try std.testing.expectEqual(0, list.count());
    }
}
