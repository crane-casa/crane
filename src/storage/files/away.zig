//! The files of a site for a page's process (GitHub #691): it has none, and asks the browser's process, which has those of the page's browser
//! context (`FileStore.away`). What crosses is one step, whole (calls.zig), and what came of it: the tree, its locks and their order are
//! where the files are.
//!
//! The browser trusts nothing that the page's process says: a name that no entry can have, a key that is none and an open file that it was not
//! given end it. What the process had open when it ends is let go then, whatever ended it (`FileRelay.destroy`), and its files are as they were.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const StorageKey = @import("../standard.zig").StorageKey;
const Job = @import("../sequence.zig").Job;
const calls = @import("calls.zig");
const store = @import("store.zig");
const FileStore = store.FileStore;

const log = std.log.scoped(.storage);

const Question = struct {
    /// The caller's storage key, serialized. Nobody looks at it where the work is about an open file.
    key: []const u8,
    work: calls.Work,
};

const Note = union(enum) {
    /// Nobody has the open file any more.
    let_go: store.Id,
    /// The answer to `Contended`.
    contention: struct { open: store.Id, breaks: bool },
};

/// Another wants the file that the process has open (`FileStore.makeWay`).
const Contended = struct { open: store.Id };

const Asker = ipc.asking.Asker(.files, Question, Note, calls.Outcome, Contended);
const Answerer = ipc.asking.Answerer(.files, Question, Note, calls.Outcome, Contended);

/// How much of a file's bytes the browser's process reads for one answer.
const most_read = 64 << 20;

/// The page's end. Any thread but the channel's own.
pub const FileChannel = struct {
    asker: *Asker,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: whose the files are that the process has open. OWNED.
    holders: std.AutoArrayHashMapUnmanaged(store.Id, store.Holder) = .empty,

    pub const Waiting = Asker.Waiting;
    pub const Answered = Asker.Answered;

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*FileChannel {
        const self = try allocator.create(FileChannel);
        errdefer allocator.destroy(self);
        self.* = .{ .asker = try .create(allocator, channel, .{ .context = self, .heard = contended }) };
        return self;
    }

    /// The channel runs no more, and nobody has the files.
    pub fn destroy(self: *FileChannel) void {
        const allocator = self.asker.allocator;
        self.asker.destroy();
        for (self.holders.values()) |holder| holder.deinit(holder.context);
        self.holders.deinit(allocator);
        allocator.destroy(self);
    }

    /// `files` are asked for here from now on. Before any realm has them.
    pub fn serve(self: *FileChannel, files: *FileStore) void {
        files.away = self;
    }

    /// Ask for `work` (BORROWED); `waiting` hears the outcome on the channel's thread.
    pub fn ask(self: *FileChannel, waiting: *Waiting, key: []const u8, work: *const calls.Work) store.Error!void {
        self.asker.ask(waiting, .{ .key = key, .work = work.* }) catch |err| return refusal(err);
    }

    /// The outcome of `work`, waited for.
    pub fn askAndWait(self: *FileChannel, key: []const u8, work: *const calls.Work) store.Error!Answered {
        const answer = self.asker.askAndWait(.{ .key = key, .work = work.* }) catch |err| return refusal(err);
        return answer orelse error.StoreFailed;
    }

    fn refusal(err: error{ OutOfMemory, TooLong }) store.Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLong => error.QuotaExceeded,
        };
    }

    pub fn letGo(self: *FileChannel, open: store.Id) void {
        self.asker.note(.{ .let_go = open });
        self.forget(open);
    }

    /// `holder`, taken, has `open`, which the browser's process has just given. The channel's thread, so before it is asked about it.
    pub fn hold(self: *FileChannel, open: store.Id, holder: store.Holder) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.holders.put(self.asker.allocator, open, holder) catch holder.deinit(holder.context);
    }

    /// `open` is no more.
    pub fn forget(self: *FileChannel, open: store.Id) void {
        const holder = holder: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            break :holder (self.holders.fetchSwapRemove(open) orelse return).value;
        };
        holder.deinit(holder.context);
    }

    fn contended(context: *anyopaque, news: Contended) void {
        const self: *FileChannel = @ptrCast(@alignCast(context));
        const breaks = breaks: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            const holder = self.holders.get(news.open) orelse break :breaks false;
            break :breaks holder.contend(holder.context, news.open) == .breaks;
        };
        self.asker.note(.{ .contention = .{ .open = news.open, .breaks = breaks } });
    }
};

/// The browser's end, one for each page's process: it runs what is asked where the steps of one process run, on the storage sequence of the
/// browser context or, for one that keeps nothing, on the thread that reads the process's channel. That is nobody's but this page's.
pub const FileRelay = struct {
    allocator: Allocator,
    /// The page's process has gone, but for what is still under way.
    refs: std.atomic.Value(u32) = .init(1),
    /// BORROWED, both: the browser context's, which outlives its pages.
    files: *FileStore,
    browser: *platform.BrowserPlatform,
    answerer: *Answerer,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the open files that the process has.
    opened: std.AutoArrayHashMapUnmanaged(store.Id, void) = .empty,
    /// Under `mutex`: how many answers the process owes of an open file (`Contended`), also of one that it has let go meanwhile.
    owed: std.AutoArrayHashMapUnmanaged(store.Id, u32) = .empty,
    is_over: bool = false,

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, files: *FileStore, browser: *platform.BrowserPlatform, channel: *ipc.Channel) Allocator.Error!*FileRelay {
        const self = try allocator.create(FileRelay);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .files = files, .browser = browser, .answerer = undefined };
        self.answerer = try .create(allocator, channel, .{ .context = self, .asked = asked, .noted = noted });
        return self;
    }

    /// Once the channel runs no more: what the process had open is let go, at once or behind what it asked.
    pub fn destroy(self: *FileRelay) void {
        // (`release` may be the last.)
        const allocator = self.allocator;
        var left: @FieldType(FileRelay, "opened") = .empty;
        defer left.deinit(allocator);
        var owed: @FieldType(FileRelay, "owed") = .empty;
        defer owed.deinit(allocator);
        {
            self.lock();
            defer self.unlock();
            self.is_over = true;
            std.mem.swap(@TypeOf(left), &left, &self.opened);
            std.mem.swap(@TypeOf(owed), &owed, &self.owed);
        }
        for (left.keys()) |open| self.files.holderGone(open);
        for (owed.keys()) |open| self.files.holderGone(open);
        self.release();
    }

    fn release(self: *FileRelay) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.answerer.release();
        self.opened.deinit(self.allocator);
        self.owed.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn lock(self: *FileRelay) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *FileRelay) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// A step on its way.
    const Asked = struct {
        job: Job = .{ .run = run, .drop = drop },
        /// A reference.
        relay: *FileRelay,
        id: ipc.asking.Id,
        question: Answerer.Asked,
        asking: store.Asking = .{},
        waiter: store.Waiter = .{ .ready = ready },

        fn start(self: *Asked) void {
            if (self.relay.files.sequence) |sequence| sequence.post(&self.job) else run(&self.job);
        }

        /// The processes of the pages that had what is in the way have said whether they give it up.
        fn ready(waiter: *store.Waiter, is_free: bool) void {
            const self: *Asked = @fieldParentPtr("waiter", waiter);
            // Nobody is asked twice for one step.
            self.asking.waiter = null;
            if (is_free) return self.start();
            self.relay.answerer.answer(self.id, .{ .failure = error.Locked });
            self.end();
        }

        fn run(job: *Job) void {
            const self: *Asked = @fieldParentPtr("job", job);
            const relay = self.relay;
            const its = &self.question.value;
            var outcome = calls.perform(relay.files, relay.browser, relay.allocator, its.key, &its.work, &self.asking) orelse return;
            if (outcome == .opened) relay.noteOpened(outcome.opened.open) catch |err| {
                relay.files.letGo(outcome.opened.open);
                outcome = .{ .failure = err };
            };
            if (its.work == .close) relay.forget(its.work.close);
            relay.answerer.answer(self.id, outcome);
            outcome.deinit(relay.allocator);
            self.end();
        }

        /// The sequence had stopped.
        fn drop(job: *Job) void {
            const self: *Asked = @fieldParentPtr("job", job);
            self.relay.answerer.answer(self.id, .{ .failure = error.StoreFailed });
            self.end();
        }

        fn end(self: *Asked) void {
            const relay = self.relay;
            self.question.deinit();
            self.asking.deinit(relay.files.allocator);
            relay.allocator.destroy(self);
            relay.release();
        }
    };

    /// The process has the open file `open` from here on. error.StoreFailed: it is gone.
    fn noteOpened(self: *FileRelay, open: store.Id) store.Error!void {
        self.lock();
        defer self.unlock();
        if (self.is_over) return error.StoreFailed;
        try self.opened.put(self.allocator, open, {});
    }

    fn forget(self: *FileRelay, open: store.Id) void {
        self.lock();
        defer self.unlock();
        _ = self.opened.swapRemove(open);
    }

    fn has(self: *FileRelay, open: store.Id) bool {
        self.lock();
        defer self.unlock();
        return self.opened.contains(open);
    }

    fn asked(context: *anyopaque, id: ipc.asking.Id, question: Answerer.Asked) ipc.wire.Error!void {
        const self: *FileRelay = @ptrCast(@alignCast(context));
        var its = question;
        errdefer its.deinit();
        const work = &its.value.work;
        const length = switch (work.*) {
            .read => |r| r.length,
            .read_handle => |r| r.length,
            else => 0,
        };
        if (length > most_read) return refused("more of a file than one answer has");
        if (work.openOf()) |open| {
            if (!self.has(open)) return refused("an open file that it has not");
        } else {
            const key = StorageKey.parse(its.value.key) orelse return refused("the files of no site");
            if (key.isOpaque() or std.mem.findScalar(u8, its.value.key, 0) != null) return refused("the files of no site");
            if (!work.hasValidNames()) return refused("a name that no file has");
        }
        const call = try self.allocator.create(Asked);
        _ = self.refs.fetchAdd(1, .monotonic);
        call.* = .{ .relay = self, .id = id, .question = its };
        call.asking.waiter = &call.waiter;
        if (work.* == .open_stream or work.* == .open_handle) {
            _ = self.refs.fetchAdd(1, .monotonic);
            call.asking.holder = .{ .context = self, .contend = contend, .deinit = letHolderGo };
        }
        call.start();
    }

    /// `store.Holder`: only the process knows whether its page is kept.
    fn contend(context: *anyopaque, open: store.Id) store.Contention {
        const self: *FileRelay = @ptrCast(@alignCast(context));
        self.lock();
        defer self.unlock();
        if (self.is_over) return .breaks;
        const owed = self.owed.getOrPutValue(self.allocator, open, 0) catch return .stays;
        owed.value_ptr.* += 1;
        self.answerer.tell(.{ .open = open });
        return .asked;
    }

    fn letHolderGo(context: *anyopaque) void {
        const self: *FileRelay = @ptrCast(@alignCast(context));
        self.release();
    }

    fn refused(what: []const u8) error{Malformed} {
        log.warn("a page's process asks for {s}", .{what});
        return error.Malformed;
    }

    fn noted(context: *anyopaque, note: Answerer.Noted) ipc.wire.Error!void {
        const self: *FileRelay = @ptrCast(@alignCast(context));
        var its = note;
        defer its.deinit();
        switch (its.value) {
            // (A stream that is being closed is the page's no more once that is done, and the page may not have heard of it.)
            .let_go => |open| if (self.has(open)) {
                self.forget(open);
                self.files.letGo(open);
            },
            // It is the page's until it lets it go: a script of it that runs still finds the file gone. And it may have let it go already, on
            // another thread than that which answers.
            .contention => |c| if (self.isOwed(c.open)) self.files.contentionAnswered(c.open, c.breaks),
        }
    }

    /// An answer about `open` has come. Whether one was asked for.
    fn isOwed(self: *FileRelay, open: store.Id) bool {
        self.lock();
        defer self.unlock();
        const owed = self.owed.getPtr(open) orelse return false;
        owed.* -= 1;
        if (owed.* == 0) _ = self.owed.swapRemove(open);
        return true;
    }
};
