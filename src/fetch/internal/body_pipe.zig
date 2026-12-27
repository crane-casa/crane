//! A response body still arriving from the network.
//!
//! Fetch hands a response on as soon as its headers are in, and its body's
//! stream fills as the bytes arrive (HTTP-network fetch, step 20: "enqueue
//! bytes into stream" as they are transmitted). This is that stream's source
//! on the Zig side, with no JavaScript in it: the network end pushes bytes
//! and says how the body ended; each reader - the ReadableStream a Response's
//! `body` is, an XMLHttpRequest - takes them when it is told there are some.
//!
//! A clone tees the body, so one network end (`PipeSource`) can feed several
//! readers (`BodyPipe`s, one per body). Each reader has its own copy of what
//! it has not taken yet. The transfer is cancelled when the last reader goes;
//! a reader that goes early takes nothing with it. One exception: a reader
//! that goes because its owner was garbage collected (`releaseCollected`)
//! stopped nothing, and the transfer goes on without it (GitHub #739). Fetch
//! 5.7 "Garbage collection" lets a user agent terminate it there ("may ... if
//! that termination is not observable through script", which leaves the server
//! out). Crane does not use the permission: the connection would close, the
//! HTTP cache lose the response and Resource Timing its entry whenever the
//! collector happened to run. No browser uses it either:
//! - Chromium: FetchManager::Fetch puts the FetchManager::Loader in
//!   `loaders_`, and only OnLoaderFinished takes it out (core/fetch/
//!   fetch_manager.cc);
//! - Gecko: FetchDriver itself holds the InternalResponse, whose body is the
//!   pipe it writes (HttpFetch's OnStartRequest and OnDataAvailable,
//!   dom/fetch/FetchDriver.cpp), so the DOM Response's end closes nothing;
//! - WebKit: FetchResponse::Loader holds a PendingActivity on its
//!   FetchResponse until the load ends (Modules/fetch/FetchResponse.cpp).
//! Crane's is Gecko's shape: the source needs no Response, so the Response
//! is collected as any object is. Unlike Gecko it keeps none of the bytes,
//! which nobody can read any more; it counts them, so that the producer
//! pauses where it would for a reader that takes nothing. (Gecko never
//! pauses; Chromium does for a no-store response alone, and reads any other
//! into memory: Loader::DidStartLoadingResponseBody's BufferingBytesConsumer.)
//!
//! A cancel is another matter: once some reader let the body go (`release`),
//! the transfer ends when no reader is left, also when the others were only
//! collected ([ruling bst598-33]; docs/deviations.md). In Streams' tee the
//! source is cancelled only when both branches are, and Chrome 159, Firefox
//! 161 and Safari 27.3 all keep the connection when script cancels one copy
//! of a Response and drops the other (Blink's TeeHelper::Cancel, core/fetch/
//! bytes_consumer_tee.cc, asks both destinations; probed 2026-12-22). Here
//! nobody can read the rest and the page asked for it to stop; and an opaque
//! response a service worker passed on, which is teed, must be stoppable.
//! What script sees does not hang on the collector: the cancelled copy's
//! promise is settled by a cancel or by the body's end, never by a
//! collection.
//!
//! Blink's equivalent is the BytesConsumer a FetchDataLoader reads, and
//! WebKit's is FetchBodyOwner's ReadableStreamSource: a native producer, a
//! stream-shaped consumer, and cancellation that runs from the consumer back
//! to the network.
//!
//! Single-threaded: both ends run on the thread that runs the page's script.
//!
//! Backpressure: once every reader has `high_water_mark` bytes it has not
//! taken, the producer is asked to pause (the transfer stops reading from
//! its socket, CURLPAUSE_RECV), and once the reader furthest ahead is below
//! `low_water_mark` again, to go on. The reader furthest ahead decides, so
//! a clone nobody reads never stalls the one that is read - its copy grows,
//! as a ReadableStream tee's does. Blink's DataPipe and WebKit's
//! NetworkLoad pause the same way, on a reader that falls behind.

const std = @import("std");
const infra = @import("infra");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub const State = enum { open, closed, errored };

/// The unread bytes at which the producer is paused - when every reader has
/// this many.
pub const high_water_mark: usize = 1024 * 1024;
/// The unread bytes below which it goes on - when any reader is under.
pub const low_water_mark: usize = 256 * 1024;

/// Why a body ended in error.
pub const Failure = struct {
    kind: Kind,
    /// An abort's reason, opaque here: the realm's value, which only a reader
    /// in that realm can use. Freed with the source, by `release_reason`.
    reason: ?*anyopaque = null,
    release_reason: ?*const fn (reason: *anyopaque) void = null,

    pub const Kind = enum { network, aborted };
};

/// Stops the network end - cancels the transfer - when no reader is left,
/// and holds it back while every reader is behind.
pub const Producer = struct {
    context: *anyopaque,
    /// After this the producer must not touch the source again.
    cancel: *const fn (context: *anyopaque) void,
    /// Stop producing for now: every reader is at the high-water mark. Null
    /// for a producer that must not pause - one whose reader takes nothing
    /// until the end, which would never come.
    pause: ?*const fn (context: *anyopaque) void = null,
    /// Go on after `pause`.
    unpause: ?*const fn (context: *anyopaque) void = null,
};

/// Sees a body as the network delivers it - each chunk, then its end -
/// without being one of its readers: it holds nothing back (backpressure is
/// the readers'), and the body stops when the readers go, whatever it
/// wants. The HTTP cache's writer stores a body this way once it has ended
/// (fetch/cache/transaction.zig; Chromium's HttpCache::Writers likewise sit
/// between the network and the reader).
pub const Observer = struct {
    context: *anyopaque,
    /// More of the body, before any reader has it. Borrowed for the call.
    data: *const fn (context: *anyopaque, bytes: []const u8) void,
    /// The body's end, once - `complete` when it finished; false when it
    /// failed, was cancelled because no reader was left, or the source went
    /// first. The observer is dropped after.
    end: *const fn (context: *anyopaque, complete: bool) void,
};

/// Hears that a reader's pipe has something new: bytes, or its end.
pub const Consumer = struct {
    context: *anyopaque,
    notify: *const fn (context: *anyopaque) void,
};

/// The network end of a body, shared by every reader of it.
pub const PipeSource = struct {
    allocator: Allocator,
    branches: std.ArrayListUnmanaged(*BodyPipe) = .empty,
    producer: ?Producer = null,
    state: State = .open,
    failure: ?Failure = null,
    /// The producer is paused (`pause` ran, `unpause` has not).
    paused: bool = false,
    /// A reader let the open body go: read enough of it, or cancelled it.
    /// Once no reader is left the producer stops - and only then does it: if
    /// every reader's owner was collected, nobody stopped the body.
    let_go: bool = false,
    /// With no reader left and the producer running: the bytes no reader took,
    /// which backpressure counts as it would for a reader that takes nothing.
    unread_by_none: usize = 0,
    /// Sees the body without reading it (`Observer`).
    observer: ?Observer = null,
    /// Deliveries under way (`push`, `finish`, `fail`), each of which holds
    /// the source until it returns. A reader told of news inside one may let
    /// its pipe go right there - the last reader, even: a service worker's
    /// opaque-body pump does when the page's reader went
    /// (service_worker/fetch_event.zig InternalBodyPump) - and a source left
    /// with no reader is then freed by the delivery as it returns, never
    /// under it: the delivery still reads the source after each reader it
    /// tells (lane crashes8: the release runner's libc malloc faulted there).
    delivering: u32 = 0,

    /// A source with one reader. The producer, if any, is attached next.
    pub fn create(allocator: Allocator) !*PipeSource {
        const self = try allocator.create(PipeSource);
        self.* = .{ .allocator = allocator };
        return self;
    }

    /// A new reader of this source, starting from now.
    pub fn branch(self: *PipeSource) !*BodyPipe {
        const pipe = try self.allocator.create(BodyPipe);
        errdefer self.allocator.destroy(pipe);
        pipe.* = .{ .allocator = self.allocator, .source = self, .state = self.state };
        try self.branches.append(self.allocator, pipe);
        return pipe;
    }

    /// More of the body, for every reader.
    pub fn push(self: *PipeSource, bytes: []const u8) void {
        if (self.state != .open) return;
        self.delivering += 1;
        defer self.endDelivery();
        if (self.observer) |o| o.data(o.context, bytes);
        // Appended to all first, notified after: a reader's notification may
        // release another reader.
        for (self.branches.items) |pipe| {
            pipe.buffered.appendSlice(pipe.allocator, bytes) catch {
                pipe.state = .errored;
                continue;
            };
            pipe.received += bytes.len;
        }
        if (self.branches.items.len == 0) self.unread_by_none +|= bytes.len;
        self.holdBackIfBehind();
        self.notifyAll();
    }

    /// The least any reader has not taken: what decides backpressure.
    fn leastUnread(self: *const PipeSource) usize {
        if (self.branches.items.len == 0) return self.unread_by_none;
        var least: usize = std.math.maxInt(usize);
        for (self.branches.items) |pipe| least = @min(least, pipe.buffered.items.len);
        return least;
    }

    /// Pause the producer once every reader is at the high-water mark.
    fn holdBackIfBehind(self: *PipeSource) void {
        if (self.paused or self.state != .open) return;
        const producer = self.producer orelse return;
        const pause = producer.pause orelse return;
        if (self.leastUnread() < high_water_mark) return;
        self.paused = true;
        pause(producer.context);
    }

    /// Let the producer go on once a reader is below the low-water mark.
    fn goOnIfCaughtUp(self: *PipeSource) void {
        if (!self.paused) return;
        if (self.leastUnread() >= low_water_mark and self.branches.items.len > 0) return;
        self.paused = false;
        const producer = self.producer orelse return;
        if (producer.unpause) |unpause| unpause(producer.context);
    }

    /// The body ended cleanly. The producer is done with this source.
    pub fn finish(self: *PipeSource) void {
        self.producer = null;
        if (self.state != .open) return self.freeIfUnused();
        self.delivering += 1;
        defer self.endDelivery();
        self.state = .closed;
        // Before the readers hear it: a reader that fetches the same URL on
        // hearing the end finds the body stored.
        self.endObserver(true);
        for (self.branches.items) |pipe| {
            if (pipe.state == .open) pipe.state = .closed;
        }
        self.notifyAll();
    }

    /// The body ended in error. The producer is done with this source, and
    /// `failure`'s reason is the source's from here.
    pub fn fail(self: *PipeSource, failure: Failure) void {
        self.producer = null;
        if (self.state != .open) {
            if (failure.reason) |r| if (failure.release_reason) |f| f(r);
            return self.freeIfUnused();
        }
        self.delivering += 1;
        defer self.endDelivery();
        self.state = .errored;
        self.failure = failure;
        self.endObserver(false);
        for (self.branches.items) |pipe| {
            if (pipe.state == .open) pipe.state = .errored;
        }
        self.notifyAll();
    }

    /// A delivery returns: the source is freed now if it holds nothing - no
    /// reader, no producer, no other delivery.
    fn endDelivery(self: *PipeSource) void {
        self.delivering -= 1;
        self.freeIfUnused();
    }

    fn endObserver(self: *PipeSource, complete: bool) void {
        const observer = self.observer orelse return;
        self.observer = null;
        observer.end(observer.context, complete);
    }

    fn notifyAll(self: *PipeSource) void {
        // Copied: a notification may release a branch, which edits the list.
        const copy = self.allocator.dupe(*BodyPipe, self.branches.items) catch return;
        defer self.allocator.free(copy);
        for (copy) |pipe| {
            if (!self.contains(pipe)) continue;
            if (pipe.consumer) |c| c.notify(c.context);
        }
    }

    fn contains(self: *const PipeSource, pipe: *const BodyPipe) bool {
        for (self.branches.items) |b| {
            if (b == pipe) return true;
        }
        return false;
    }

    fn detachBranch(self: *PipeSource, pipe: *BodyPipe) void {
        for (self.branches.items, 0..) |b, i| {
            if (b == pipe) {
                _ = self.branches.orderedRemove(i);
                break;
            }
        }
    }

    fn stopIfUnread(self: *PipeSource) void {
        if (self.branches.items.len > 0) return;
        // Every reader's owner was collected: the producer goes on, and has
        // this source until the body ends (`finish`, `fail`).
        if (self.state == .open and self.producer != null and !self.let_go) return;
        // Nobody is reading: the network can stop, and an observer has seen
        // all it will.
        if (self.producer) |p| {
            self.producer = null;
            self.endObserver(false);
            p.cancel(p.context);
        }
        self.freeIfUnused();
    }

    fn freeIfUnused(self: *PipeSource) void {
        if (self.branches.items.len > 0 or self.producer != null or self.delivering > 0) return;
        self.endObserver(false);
        if (self.failure) |f| {
            if (f.reason) |r| if (f.release_reason) |release| release(r);
        }
        self.branches.deinit(self.allocator);
        self.allocator.destroy(self);
    }
};

/// One reader's view of a body arriving from the network.
pub const BodyPipe = struct {
    allocator: Allocator,
    /// Non-null for the pipe's whole life: the source outlives its branches.
    source: *PipeSource,
    /// Received and not yet taken.
    buffered: std.ArrayListUnmanaged(u8) = .empty,
    state: State,
    /// Every byte received so far, taken or not.
    received: u64 = 0,
    consumer: ?Consumer = null,

    /// Take what has arrived since the last take. The bytes are the caller's,
    /// to give back to this pipe's `allocator`, which is not always that of
    /// the body that has the pipe, or of the reader: the clone of a response
    /// that a service worker made has the Profile's, and its pipe is from the
    /// fetch's. The reader can let the pipe go before it is done with them,
    /// so it reads `allocator` first.
    /// A paused producer goes on once this reader has caught up.
    pub fn take(self: *BodyPipe) ![]u8 {
        const bytes = try self.buffered.toOwnedSlice(self.allocator);
        self.source.goOnIfCaughtUp();
        return bytes;
    }

    /// `take`, with the room that they came in, for a reader that is done with them at once and has more to come: `giveRoom` gives it back.
    pub fn takeWithRoom(self: *BodyPipe) std.ArrayListUnmanaged(u8) {
        const bytes = self.buffered;
        self.buffered = .empty;
        self.source.goOnIfCaughtUp();
        return bytes;
    }

    /// The most room that waits for more.
    const most_room = 256 << 10;

    /// `room` is `takeWithRoom`'s, of this pipe.
    pub fn giveRoom(self: *BodyPipe, room: std.ArrayListUnmanaged(u8)) void {
        if (self.state != .open or self.buffered.capacity != 0 or room.capacity > most_room) return infra.bytes.freePayload(self.allocator, room.allocatedSlice());
        self.buffered = room;
        self.buffered.items.len = 0;
    }

    /// `bytes`, this pipe's `allocator`'s, are what has arrived so far: a body that had been here, whose source has pushed nothing.
    pub fn begin(self: *BodyPipe, bytes: std.ArrayListUnmanaged(u8)) void {
        invariant.assert(self.buffered.capacity == 0 and self.received == 0, @src());
        self.buffered = bytes;
        self.received = bytes.items.len;
    }

    /// Whether there is anything to take.
    pub fn hasBytes(self: *const BodyPipe) bool {
        return self.buffered.items.len > 0;
    }

    /// Why the body failed, once `state` is errored.
    pub fn failure(self: *const BodyPipe) Failure {
        return self.source.failure orelse .{ .kind = .network };
    }

    /// A second reader, for a clone: it starts with a copy of what this one
    /// has not taken - all of it, since a clone needs an undisturbed body.
    pub fn tee(self: *BodyPipe) !*BodyPipe {
        const other = try self.source.branch();
        errdefer other.release();
        try other.buffered.appendSlice(other.allocator, self.buffered.items);
        other.received = self.received;
        other.state = self.state;
        return other;
    }

    /// The owner of this reader was garbage collected, and nothing had read
    /// it or cancelled it: the reader goes, and the body goes on arriving. The
    /// last reader to go this way leaves the producer running, unless another
    /// reader of the body let it go (`release`).
    pub fn releaseCollected(self: *BodyPipe) void {
        const source = self.source;
        // What the producer is held to from here, if this is the last reader.
        source.unread_by_none = self.buffered.items.len;
        self.leave();
    }

    /// This reader is done - read to the end, cancelled, or its body freed.
    /// The last reader to go stops the network.
    pub fn release(self: *BodyPipe) void {
        self.source.let_go = true;
        self.leave();
    }

    fn leave(self: *BodyPipe) void {
        const source = self.source;
        self.consumer = null;
        source.detachBranch(self);
        infra.bytes.freePayload(self.allocator, self.buffered.allocatedSlice());
        self.allocator.destroy(self);
        // The reader that held it back may be the one that went.
        if (source.branches.items.len > 0) source.goOnIfCaughtUp();
        source.stopIfUnread();
    }
};

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

const CountingConsumer = struct {
    notified: usize = 0,
    fn notify(context: *anyopaque) void {
        const self: *CountingConsumer = @ptrCast(@alignCast(context));
        self.notified += 1;
    }
};

const CountingProducer = struct {
    cancelled: usize = 0,
    fn cancel(context: *anyopaque) void {
        const self: *CountingProducer = @ptrCast(@alignCast(context));
        self.cancelled += 1;
    }
};

test "bytes pushed reach the reader, which is told, and the end closes it" {
    const source = try PipeSource.create(testing.allocator);
    var producer: CountingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = CountingProducer.cancel };
    const pipe = try source.branch();
    var consumer: CountingConsumer = .{};
    pipe.consumer = .{ .context = &consumer, .notify = CountingConsumer.notify };

    source.push("ab");
    source.push("cd");
    try testing.expectEqual(@as(usize, 2), consumer.notified);
    const bytes = try pipe.take();
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("abcd", bytes);
    try testing.expect(!pipe.hasBytes());

    source.finish();
    try testing.expectEqual(State.closed, pipe.state);
    try testing.expectEqual(@as(usize, 3), consumer.notified);
    pipe.release();
    // The body ended on its own: nothing to cancel.
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
}

test "the last reader to go cancels the producer" {
    const source = try PipeSource.create(testing.allocator);
    var producer: CountingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = CountingProducer.cancel };
    const pipe = try source.branch();
    source.push("abc");
    const clone = try pipe.tee();

    pipe.release();
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
    // The clone still has everything the original had not read.
    try testing.expectEqualStrings("abc", clone.buffered.items);
    clone.release();
    try testing.expectEqual(@as(usize, 1), producer.cancelled);
}

test "a failure reaches every reader, and its reason goes with the source" {
    const Reason = struct {
        var released: usize = 0;
        fn release(_: *anyopaque) void {
            released += 1;
        }
    };
    Reason.released = 0;
    const source = try PipeSource.create(testing.allocator);
    var producer: CountingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = CountingProducer.cancel };
    const a = try source.branch();
    const b = try a.tee();

    var token: u8 = 0;
    source.fail(.{ .kind = .aborted, .reason = &token, .release_reason = Reason.release });
    try testing.expectEqual(State.errored, a.state);
    try testing.expectEqual(State.errored, b.state);
    try testing.expectEqual(Failure.Kind.aborted, a.failure().kind);
    a.release();
    try testing.expectEqual(@as(usize, 0), Reason.released);
    b.release();
    try testing.expectEqual(@as(usize, 1), Reason.released);
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
}

const RecordingObserver = struct {
    seen: std.ArrayListUnmanaged(u8) = .empty,
    ended: ?bool = null,
    ends: usize = 0,
    fn data(context: *anyopaque, bytes: []const u8) void {
        const self: *RecordingObserver = @ptrCast(@alignCast(context));
        self.seen.appendSlice(testing.allocator, bytes) catch unreachable;
    }
    fn end(context: *anyopaque, complete: bool) void {
        const self: *RecordingObserver = @ptrCast(@alignCast(context));
        self.ended = complete;
        self.ends += 1;
    }
    fn observer(self: *RecordingObserver) Observer {
        return .{ .context = self, .data = data, .end = end };
    }
};

const PausingProducer = struct {
    paused: bool = false,
    cancelled: usize = 0,
    fn cancel(context: *anyopaque) void {
        const self: *PausingProducer = @ptrCast(@alignCast(context));
        self.cancelled += 1;
    }
    fn pause(context: *anyopaque) void {
        const self: *PausingProducer = @ptrCast(@alignCast(context));
        self.paused = true;
    }
    fn unpause(context: *anyopaque) void {
        const self: *PausingProducer = @ptrCast(@alignCast(context));
        self.paused = false;
    }
};

test "an observer sees every byte while a slow reader still pauses the producer, then a complete end" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel, .pause = PausingProducer.pause, .unpause = PausingProducer.unpause };
    var watcher: RecordingObserver = .{};
    defer watcher.seen.deinit(testing.allocator);
    source.observer = watcher.observer();
    const pipe = try source.branch();
    // The reader takes nothing: the producer is paused at the high-water
    // mark exactly as without an observer.
    const chunk = @as([(64 * 1024)]u8, @splat('z'));
    var pushed: usize = 0;
    while (!producer.paused) : (pushed += chunk.len) source.push(&chunk);
    try testing.expectEqual(high_water_mark, pushed);
    try testing.expectEqual(pushed, watcher.seen.items.len);
    try testing.expect(watcher.ended == null);
    source.finish();
    try testing.expectEqual(@as(?bool, true), watcher.ended);
    try testing.expectEqual(@as(usize, 1), watcher.ends);
    pipe.release();
    try testing.expectEqual(@as(usize, 1), watcher.ends);
}

test "an observer's end is incomplete on a failure and when the last reader goes" {
    {
        const source = try PipeSource.create(testing.allocator);
        var producer: PausingProducer = .{};
        source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
        var watcher: RecordingObserver = .{};
        defer watcher.seen.deinit(testing.allocator);
        source.observer = watcher.observer();
        const pipe = try source.branch();
        source.push("ab");
        source.fail(.{ .kind = .network });
        try testing.expectEqual(@as(?bool, false), watcher.ended);
        pipe.release();
        try testing.expectEqual(@as(usize, 1), watcher.ends);
    }
    {
        const source = try PipeSource.create(testing.allocator);
        var producer: PausingProducer = .{};
        source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
        var watcher: RecordingObserver = .{};
        defer watcher.seen.deinit(testing.allocator);
        source.observer = watcher.observer();
        const pipe = try source.branch();
        source.push("ab");
        // The reader goes: the transfer is cancelled, and the observer has
        // seen all it will - an incomplete body. The observer kept nothing
        // going.
        pipe.release();
        try testing.expectEqual(@as(usize, 1), producer.cancelled);
        try testing.expectEqual(@as(?bool, false), watcher.ended);
        try testing.expectEqual(@as(usize, 1), watcher.ends);
    }
}

/// What the producer of the collected-reader tests was told.
const Told = struct { paused: bool, cancelled: usize };

fn told(producer: *const PausingProducer) Told {
    return .{ .paused = producer.paused, .cancelled = producer.cancelled };
}

test "a reader whose owner was collected leaves the producer running: the observer sees the whole body and its complete end" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel, .pause = PausingProducer.pause, .unpause = PausingProducer.unpause };
    var watcher: RecordingObserver = .{};
    defer watcher.seen.deinit(testing.allocator);
    source.observer = watcher.observer();
    const pipe = try source.branch();
    source.push("ab");
    pipe.releaseCollected();
    try testing.expectEqual(Told{ .paused = false, .cancelled = 0 }, told(&producer));
    // The producer still has the source to deliver into, and to end.
    source.push("cd");
    try testing.expectEqualStrings("abcd", watcher.seen.items);
    try testing.expectEqual(@as(?bool, null), watcher.ended);
    source.finish();
    try testing.expectEqual(@as(?bool, true), watcher.ended);
    try testing.expectEqual(@as(usize, 1), watcher.ends);
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
}

test "a body nobody is left to read pauses its producer at the high-water mark, counting what the collected reader had not taken" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel, .pause = PausingProducer.pause, .unpause = PausingProducer.unpause };
    const pipe = try source.branch();
    const chunk = @as([(64 * 1024)]u8, @splat('z'));
    var pushed: usize = 0;
    while (pushed < high_water_mark / 2) : (pushed += chunk.len) source.push(&chunk);
    pipe.releaseCollected();
    try testing.expectEqual(Told{ .paused = false, .cancelled = 0 }, told(&producer));
    while (!producer.paused and pushed < 2 * high_water_mark) : (pushed += chunk.len) source.push(&chunk);
    // Where it pauses for a reader that takes nothing.
    try testing.expectEqual(high_water_mark, pushed);
    try testing.expectEqual(Told{ .paused = true, .cancelled = 0 }, told(&producer));
    // Paused with nobody to go on for: it stays so until its end.
    source.fail(.{ .kind = .aborted });
    try testing.expectEqual(Told{ .paused = true, .cancelled = 0 }, told(&producer));
}

test "a paused producer stays paused when its reader is collected" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel, .pause = PausingProducer.pause, .unpause = PausingProducer.unpause };
    const pipe = try source.branch();
    const chunk = @as([(64 * 1024)]u8, @splat('z'));
    while (!producer.paused) source.push(&chunk);
    pipe.releaseCollected();
    try testing.expectEqual(Told{ .paused = true, .cancelled = 0 }, told(&producer));
    source.finish();
}

test "a reader that cancels ends the producer once no reader is left, whichever of it and a collected one went first" {
    for ([_]bool{ true, false }) |collected_first| {
        const source = try PipeSource.create(testing.allocator);
        var producer: PausingProducer = .{};
        source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
        const a = try source.branch();
        source.push("ab");
        const b = try a.tee();
        if (collected_first) a.releaseCollected() else b.release();
        try testing.expectEqual(@as(usize, 0), producer.cancelled);
        if (collected_first) b.release() else a.releaseCollected();
        try testing.expectEqual(@as(usize, 1), producer.cancelled);
    }
}

test "two readers both collected leave the producer running" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
    const a = try source.branch();
    const b = try a.tee();
    a.releaseCollected();
    b.releaseCollected();
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
    source.push("ab");
    source.finish();
}

test "a failure after the reader was collected ends the source with its reason" {
    const Reason = struct {
        var released: usize = 0;
        fn release(_: *anyopaque) void {
            released += 1;
        }
    };
    Reason.released = 0;
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
    const pipe = try source.branch();
    pipe.releaseCollected();
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
    var token: u8 = 0;
    source.fail(.{ .kind = .aborted, .reason = &token, .release_reason = Reason.release });
    try testing.expectEqual(@as(usize, 1), Reason.released);
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
}

test "a collected reader of a body that has ended frees its source" {
    const source = try PipeSource.create(testing.allocator);
    var producer: PausingProducer = .{};
    source.producer = .{ .context = &producer, .cancel = PausingProducer.cancel };
    const pipe = try source.branch();
    source.push("ab");
    source.finish();
    pipe.releaseCollected();
    try testing.expectEqual(@as(usize, 0), producer.cancelled);
}
