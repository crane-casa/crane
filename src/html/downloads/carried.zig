//! The downloads of a browser context that have no need of their pages any more (GitHub #2560).
//!
//! Where a page is a process of its own, the folder and the network are the browser's process's. So as soon as a
//! body is on its way the page's has this one take the rest of it from the network by itself (away.zig,
//! NetworkRelay.divert), and has nothing to do with it from then on: the file is whole, whatever becomes of the
//! page. (In Chrome, Firefox and Safari a download is no page's either: html/downloads.zig.)
//!
//! The network's thread hands over what has come, its codings undone, in its own memory, and goes on with the requests
//! of every page: the files are written on a thread of the context's own, one for all of them, which is there while
//! there is such a download. What is not written yet holds its transfer up, as what an agent has not read does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dropping = @import("dropping");
const fetch = @import("fetch");
const html_core = @import("html_core");
const invariant = @import("invariant");
const platform = @import("platform");
const keeper = @import("keeper.zig");

const Change = html_core.navigation.download_events.Change;
const Diverted = fetch.network.relay.Diverted;
const NetworkRelay = fetch.network.NetworkRelay;
const NetworkError = fetch.network.NetworkError;
const Lent = fetch.network.relay.Lent;

const log = std.log.scoped(.downloads);

/// How many there may be at once: each is an open file of the browser's. One more stays its page's, whose process has
/// a limit of its own (DownloadRelay).
const most = 256;

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// Whether a host hears that `received` bytes have come of a download that says that it has `total` (0: it says nothing),
/// of which it heard last at `told`: some two hundred times for one that says its length, and ever more seldom for one
/// that does not.
pub fn isWorthTelling(received: u64, told: u64, total: u64) bool {
    return received - told >= @max(16 * 1024, if (total != 0) total / 200 else received / 20);
}

/// Those of one browser context: its store's (store.zig).
pub const Carrier = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// Protects what follows, and what each download says that it does. LOCK ORDER: behind a NetworkRelay's.
    mutex: std.Io.Mutex = .init,
    /// Who waits longest for the thread is first.
    list: std.ArrayListUnmanaged(*Carried) = .empty,
    watcher: ?Watcher = null,
    /// They end (`end`), and none begins.
    ends: bool = false,
    thread: ?platform.Thread = null,
    /// The thread looks at `list` once more before it ends.
    runs: bool = false,
    /// How many there are, those among them that only the network's thread knows yet.
    alive: u32 = 0,
    /// Somebody waits for `work`, which every change that one may wait for moves: the thread, or `deinit` once it has gone.
    waits: bool = false,
    work: std.atomic.Value(u32) = .init(0),

    /// The host, which hears of them in the pages' place. Both are called with the lock held, and wait for nothing.
    pub const Watcher = struct {
        context: *anyopaque,
        /// The page of `guid` has nothing to do with it any more. On the thread that reads what that page's process says.
        carried: *const fn (context: *anyopaque, guid: *const [36]u8) void,
        /// It went on, or ended. On the writing thread. (Its navigable, its tab, its URL and its name are not said again.)
        changed: *const fn (context: *anyopaque, change: *const Change) void,
    };

    pub fn init(allocator: Allocator) Carrier {
        return .{ .allocator = allocator };
    }

    /// Every process of the context has gone. It waits until the network's thread has dropped the last of what it was told to drop.
    pub fn deinit(self: *Carrier) void {
        self.end();
        {
            self.lock();
            defer self.unlock();
            invariant.assert(self.list.items.len == 0, @src());
            while (self.alive != 0) self.wait(self.work.load(.acquire));
        }
        self.list.deinit(self.allocator);
    }

    /// `watcher` hears of them from here on. Nothing is carried where nobody does.
    pub fn setWatcher(self: *Carrier, watcher: Watcher) void {
        self.lock();
        defer self.unlock();
        self.watcher = watcher;
    }

    /// `context` (`Watcher`) goes, and the browser context may outlive it: its downloads end, of which it still hears, and it is
    /// called no more once this returns.
    pub fn forgetWatcher(self: *Carrier, context: *const anyopaque) void {
        {
            self.lock();
            defer self.unlock();
            if ((self.watcher orelse return).context != context) return;
        }
        self.end();
    }

    /// They end, nothing is left of their files, and none begins any more until somebody watches.
    pub fn end(self: *Carrier) void {
        self.lock();
        self.ends = true;
        for (self.list.items) |one| one.is_cancelled = true;
        const thread = self.thread;
        self.thread = null;
        self.poke();
        self.unlock();
        if (thread) |its| platform.joinThread(its);
        self.lock();
        self.watcher = null;
        self.ends = false;
        self.unlock();
    }

    /// A client cancels `guid`. Whether it is one of these.
    pub fn cancel(self: *Carrier, guid: []const u8) bool {
        self.lock();
        defer self.unlock();
        for (self.list.items) |one| if (std.mem.eql(u8, &one.guid, guid)) {
            one.is_cancelled = true;
            self.poke();
            return true;
        };
        return false;
    }

    /// The download `guid`, which says that it has `total` bytes, is to be one of these: `Carried.takeOver`, and then `goOn` or
    /// `giveUp`. Null: it stays its page's.
    pub fn add(self: *Carrier, guid: *const [36]u8, total: u64) Allocator.Error!?*Carried {
        const one = try self.allocator.create(Carried);
        // (The list's, and the caller's.)
        one.* = .{ .of = self, .refs = .init(2), .guid = guid.*, .total = total };
        errdefer self.allocator.destroy(one);
        self.lock();
        defer self.unlock();
        try self.list.ensureUnusedCapacity(self.allocator, 1);
        if (self.watcher == null or self.ends or self.list.items.len >= most) {
            self.allocator.destroy(one);
            return null;
        }
        self.list.appendAssumeCapacity(one);
        self.alive += 1;
        return one;
    }

    fn lock(self: *Carrier) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Carrier) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// The lock held: there is something for the thread.
    fn poke(self: *Carrier) void {
        _ = self.work.fetchAdd(1, .release);
        if (self.waits) futexIo().futexWake(u32, &self.work.raw, 1);
    }

    /// The lock held, which is let go meanwhile: until `work` has moved on from `seen`.
    fn wait(self: *Carrier, seen: u32) void {
        self.waits = true;
        self.unlock();
        futexIo().futexWaitUncancelable(u32, &self.work.raw, seen);
        self.lock();
        self.waits = false;
    }

    /// The lock held. The list's reference is the caller's.
    fn remove(self: *Carrier, one: *Carried) void {
        _ = self.list.orderedRemove(std.mem.indexOfScalar(*Carried, self.list.items, one).?);
    }

    /// The lock held: the thread is there. False: there is none to be had.
    fn start(self: *Carrier) bool {
        if (self.runs) return true;
        // (The last one has let go of the lock for good.)
        if (self.thread) |last| platform.joinThread(last);
        self.thread = platform.spawnThread(.{ .name = .from("crane-downloads"), .stack_size = 512 * 1024 }, main, self) catch |err| {
            log.warn("no thread writes what is downloaded: {t}", .{err});
            self.thread = null;
            return false;
        };
        self.runs = true;
        return true;
    }

    // -- The writing thread ---------------------------------------------------

    fn main(context: ?*anyopaque) callconv(.c) void {
        const self: *Carrier = @ptrCast(@alignCast(context.?));
        self.lock();
        defer self.unlock();
        defer self.runs = false;
        while (self.hasOne()) {
            if (self.nextUp()) |one| one.serve() else self.wait(self.work.load(.acquire));
        }
    }

    /// Whether the thread has one to look after.
    fn hasOne(self: *const Carrier) bool {
        for (self.list.items) |one| if (one.kept != null) return true;
        return false;
    }

    /// One that has something for it, which is the last from here on.
    fn nextUp(self: *Carrier) ?*Carried {
        for (self.list.items, 0..) |one, i| {
            if (one.kept == null or !(one.is_cancelled or one.ended != null or one.waiting.items.len != 0)) continue;
            self.list.appendAssumeCapacity(self.list.orderedRemove(i));
            return one;
        }
        return null;
    }
};

/// One of them. The list has a reference, whoever brings it has one (`Carrier.add`), and the network has one until it has
/// said the last of it.
pub const Carried = struct {
    of: *Carrier,
    refs: std.atomic.Value(u32),
    guid: [36]u8,
    total: u64,

    // -- Under the carrier's lock --
    /// Its file, with all that the page's process had of it; null until then.
    kept: ?keeper.Kept = null,
    /// What the network has given it since, and nobody has written. Each piece has a reference to the transfer, which has one to this: whoever ends a download gives
    /// them back.
    waiting: std.ArrayListUnmanaged(Lent) = .empty,
    /// How its body ended.
    ended: ?enum { whole, lost } = null,
    is_cancelled: bool = false,
    transfer: ?Diverted = null,

    // -- The writing thread's --
    writing: std.ArrayListUnmanaged(Lent) = .empty,
    /// `Kept.received` when the host heard of it last.
    told: u64 = 0,
    refused: ?Change.Limit = null,

    /// The rest of the body of `transfer`, one of `network`'s, is this download's from here on. Returns how many bytes the
    /// page's process has of it, or is being sent: once they are in the file it says so (`goOn`). Null: there is no rest, and
    /// the download stays the page's.
    pub fn takeOver(self: *Carried, network: *NetworkRelay, transfer: u64) ?u64 {
        _ = self.refs.fetchAdd(1, .monotonic);
        const diverted = network.divert(transfer, .{ .context = self, .body = hasMore, .ended = hasEnded, .release = letGo }) orelse {
            self.release();
            return null;
        };
        self.of.lock();
        defer self.of.unlock();
        self.transfer = diverted;
        return diverted.at;
    }

    /// `kept` has what the page's process had: the rest is written here. The caller's reference goes.
    pub fn goOn(self: *Carried, kept: keeper.Kept) void {
        defer self.release();
        const of = self.of;
        of.lock();
        defer of.unlock();
        self.kept = kept;
        self.told = kept.received;
        if (of.watcher) |watcher| watcher.carried(watcher.context, &self.guid);
        if (!self.is_cancelled and of.start()) return of.poke();
        self.is_cancelled = true;
        self.finish();
    }

    /// The page's process has gone, or ends it itself, before all that it had was in the file. The caller's reference goes.
    pub fn giveUp(self: *Carried) void {
        defer self.release();
        const of = self.of;
        of.lock();
        self.is_cancelled = true;
        const left = self.letGoOfNetwork();
        of.remove(self);
        of.unlock();
        self.release();
        left.end(of.allocator);
    }

    /// What the network has given, and its transfer. Ended without the lock: the last of a transfer calls `letGo`.
    const Left = struct {
        pieces: std.ArrayListUnmanaged(Lent),
        transfer: ?Diverted,

        fn end(self: Left, allocator: Allocator) void {
            var pieces = self.pieces;
            for (pieces.items) |piece| piece.giveBack();
            pieces.deinit(allocator);
            if (self.transfer) |its| its.end();
        }
    };

    /// The lock held.
    fn letGoOfNetwork(self: *Carried) Left {
        defer {
            self.waiting = .empty;
            self.transfer = null;
        }
        return .{ .pieces = self.waiting, .transfer = self.transfer };
    }

    /// Without the lock.
    fn release(self: *Carried) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const of = self.of;
        self.waiting.deinit(of.allocator);
        self.writing.deinit(of.allocator);
        of.allocator.destroy(self);
        of.lock();
        defer of.unlock();
        of.alive -= 1;
        of.poke();
    }

    // -- The network's thread (fetch.network.relay.Taker) ---------------------

    fn from(context: *anyopaque) *Carried {
        return @ptrCast(@alignCast(context));
    }

    fn hasMore(context: *anyopaque, piece: Lent) void {
        const self = from(context);
        if (!self.keep(piece)) piece.giveBack();
    }

    fn keep(self: *Carried, piece: Lent) bool {
        self.of.lock();
        defer self.of.unlock();
        if (self.is_cancelled or self.ended != null) return false;
        defer self.of.poke();
        self.waiting.append(self.of.allocator, piece) catch {
            // What comes next would have a hole before it.
            self.ended = .lost;
            return false;
        };
        return true;
    }

    fn hasEnded(context: *anyopaque, result: NetworkError!void) void {
        const self = from(context);
        self.of.lock();
        defer self.of.unlock();
        if (self.ended == null) self.ended = if (result) |_| .whole else |_| .lost;
        self.of.poke();
    }

    /// The network has nothing more for it: an end that it did not hear of is none.
    fn letGo(context: *anyopaque) void {
        const self = from(context);
        {
            self.of.lock();
            defer self.of.unlock();
            if (self.ended == null) self.ended = .lost;
            self.of.poke();
        }
        self.release();
    }

    // -- The writing thread ---------------------------------------------------

    /// The lock held, which is let go while it writes: what has come is written, and the host hears of it.
    fn serve(self: *Carried) void {
        const of = self.of;
        if (self.is_cancelled) return self.finish();
        std.mem.swap(std.ArrayListUnmanaged(Lent), &self.waiting, &self.writing);
        const ended = self.ended;
        const transfer = self.transfer;
        of.unlock();
        const kept = &self.kept.?;
        var is_written = true;
        for (self.writing.items) |piece| {
            if (is_written) kept.append(piece.bytes) catch |err| {
                log.debug("a download is canceled: {t}", .{err});
                if (err == error.TooMuch) self.refused = .bytes;
                is_written = false;
            };
            piece.giveBack();
            if (transfer) |its| its.taken(piece.bytes.len);
        }
        dropping.all(&self.writing);
        of.lock();
        if (!is_written or ended == .lost) self.is_cancelled = true;
        if (self.is_cancelled or ended != null) return self.finish();
        if (isWorthTelling(kept.received, self.told, self.total)) self.tell(.in_progress, kept.received, null);
    }

    /// The lock held, which is let go while the file gets its name, or goes: this is the end of it.
    fn finish(self: *Carried) void {
        const of = self.of;
        // (Nobody else finishes it meanwhile.)
        var kept = self.kept.?;
        self.kept = null;
        const left = self.letGoOfNetwork();
        const is_whole = !self.is_cancelled;
        of.unlock();
        left.end(of.allocator);
        const received = kept.received;
        // (Whoever opened the file gave its memory.)
        const allocator = kept.file.allocator;
        const path: ?[]u8 = if (is_whole) kept.finish() catch |err| failed: {
            log.debug("a download is canceled: {t}", .{err});
            break :failed null;
        } else null;
        defer if (path) |one| allocator.free(one);
        if (!is_whole) kept.discard();
        of.lock();
        self.tell(if (path != null) .completed else .canceled, if (path != null) received else 0, path);
        of.remove(self);
        of.unlock();
        self.release();
        of.lock();
    }

    /// The lock held.
    fn tell(self: *Carried, state: Change.State, received: u64, path: ?[]const u8) void {
        const watcher = self.of.watcher orelse return;
        self.told = received;
        watcher.changed(watcher.context, &.{
            .guid = &self.guid,
            .navigable = 0,
            .tab = 0,
            .url = "",
            .suggested_filename = "",
            .state = state,
            .received = received,
            .total = self.total,
            .path = path,
            .refused = if (state == .canceled) self.refused else null,
        });
    }
};
