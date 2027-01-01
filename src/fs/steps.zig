//! A step of File System that runs "on the file system queue" and is answered by "queue a storage task": asked of the files of the realm's
//! browser context (storage.files), wherever those are, and heard in a task of the realm.
//!
//! - With a profile directory a step runs on the storage sequence, where it may wait for the disk.
//! - Without one it runs in the call, in memory, in the order called; its answer is a task all the same.
//! - In a page's process it is asked of the browser's process.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const storage = @import("storage");
const files = storage.files;
pub const Work = files.calls.Work;
pub const Outcome = files.calls.Outcome;
const FileStore = files.FileStore;
const FileChannel = files.FileChannel;
const Job = storage.sequence.Job;
const holder = @import("holder.zig");

const log = std.log.scoped(.storage);

/// The files that a realm asks. BORROWED, both: the browser context's, which outlives its realms.
pub const Source = struct {
    store: *FileStore,
    browser: *platform.BrowserPlatform,

    pub fn of(realm: runtime.Context) !Source {
        const scope = realm.browserScope() orelse return error.InvalidStateError;
        return .{ .store = try scope.of(FileStore), .browser = html.platform_state.storeOf(realm) orelse return error.InvalidStateError };
    }

    /// The thread-safe memory in which steps and what comes of them are made.
    pub fn allocator(self: Source) Allocator {
        return self.store.allocator;
    }

    /// Nobody has the open file `open` any more: it is as if it had never been opened. Any thread.
    pub fn letGo(self: Source, open: files.store.Id) void {
        if (self.store.away) |away| away.letGo(open) else self.store.letGo(open);
    }
};

/// Who waits for a step, on his realm's thread. Exactly one of the two is called, once, behind `ask`.
pub const Waiter = struct {
    context: *anyopaque,
    /// In a task, in the realm. What he takes of an `opened` he takes by setting `outcome.*` to `.done`; the rest is BORROWED.
    heard: *const fn (context: *anyopaque, outcome: *Outcome) void,
    /// The realm ended first.
    dropped: *const fn (context: *anyopaque) void,
};

fn globalOf(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    return @ptrCast(@alignCast(record.global_object orelse return null));
}

/// Run `work` (a `Work.clone` of `source.allocator()`, taken whatever happens) for the storage key `site` (BORROWED). Where this fails
/// `waiter` hears nothing.
pub fn ask(realm: runtime.Context, source: Source, site: []const u8, work: Work, waiter: Waiter) !void {
    const allocator = source.allocator();
    var its = work;
    errdefer its.deinit(allocator);
    const scope = realm.browserScope() orelse return error.InvalidStateError;
    const waiting = try scope.of(Waiting);
    const key = try allocator.dupe(u8, site);
    errdefer allocator.free(key);
    var asking: files.store.Asking = .{ .holder = if (work == .open_stream or work == .open_handle) try holder.of(realm, allocator) else null };
    errdefer asking.deinit(allocator);
    const step = try allocator.create(Step);
    errdefer allocator.destroy(step);
    step.* = .{ .asking = asking, .allocator = allocator, .source = source, .site = key, .work = its, .waiting = waiting, .id = try waiting.add(realm, waiter) };
    // Nothing below fails.
    if (source.store.away != null or source.store.sequence != null) step.sink = if (realm.task_sink) |sink| sink.retain() else null;
    if (source.store.away) |away| {
        if (step.sink == null) {
            if (away.askAndWait(key, &step.work)) |answer| step.take(answer) else |err| step.outcome = .{ .failure = err };
            return step.hearNow();
        }
        return away.ask(&step.asked, key, &step.work) catch |err| {
            step.outcome = .{ .failure = err };
            step.post();
        };
    }
    const sequence = source.store.sequence orelse {
        step.perform();
        const loop = realm.getOptionalEventLoop() orelse return step.hearNow();
        // (A Window's page that the back/forward cache keeps hears it when it is back: `Step.heard`.)
        return loop.queueTask(.{ .callback = Step.heard, .context = step, .drop = Step.unheard, .source = .dom_manipulation });
    };
    const posts = step.sink != null;
    sequence.post(&step.job);
    if (posts) return;
    // No loop to post the answer to, as of a bare test's realm: waited for.
    sequence.barrier();
    step.hearNow();
}

const Step = struct {
    job: Job = .{ .run = run, .drop = drop },
    asked: FileChannel.Waiting = .{ .answered = answered },
    /// `source.allocator()`, asked once: the last answer of a process that ends comes behind the end of its Browser.
    allocator: Allocator,
    source: Source,
    /// OWNED.
    site: []u8,
    work: Work,
    /// Whose what is opened will be.
    asking: files.store.Asking,
    outcome: Outcome = .{ .failure = error.StoreFailed },
    /// Of the browser's process, whose answer has the outcome's memory.
    received: ?FileChannel.Answered = null,
    /// A reference, where the answer comes from another thread.
    sink: ?*runtime.TaskSink = null,
    waiting: *Waiting,
    id: u64,
    /// Once its task has run, and while its page is kept for going back.
    entry: ?Waiting.Entry = null,

    fn perform(self: *Step) void {
        self.outcome = files.calls.perform(self.source.store, self.source.browser, self.allocator, self.site, &self.work, &self.asking).?;
    }

    /// The storage sequence.
    fn run(job: *Job) void {
        const self: *Step = @fieldParentPtr("job", job);
        self.perform();
        self.post();
    }

    /// The sequence has stopped.
    fn drop(job: *Job) void {
        const self: *Step = @fieldParentPtr("job", job);
        self.post();
    }

    /// The channel's thread. None: the browser's process has gone, and this one goes.
    fn answered(asked: *FileChannel.Waiting, answer: ?FileChannel.Answered) void {
        const self: *Step = @fieldParentPtr("asked", asked);
        if (answer) |its| self.take(its);
        const away = self.source.store.away.?;
        if (self.outcome == .opened) if (self.asking.holder) |its| {
            self.asking.holder = null;
            away.hold(self.outcome.opened.open, its);
        };
        if (self.work == .close) away.forget(self.work.close);
        self.post();
    }

    fn take(self: *Step, answer: FileChannel.Answered) void {
        self.received = answer;
        self.outcome = answer.value;
    }

    fn post(self: *Step) void {
        const sink = self.sink orelse return;
        _ = sink.post(.{ .run = heard, .drop = unheard, .data = self, .source = .dom_manipulation });
    }

    /// The realm's thread, in its script's own call: it has no loop.
    fn hearNow(self: *Step) void {
        defer self.destroy();
        const entry = self.waiting.take(self.id) orelse return;
        entry.waiter.heard(entry.waiter.context, &self.outcome);
    }

    /// The realm's thread, in a task.
    fn heard(data: ?*anyopaque) void {
        const self: *Step = @ptrCast(@alignCast(data.?));
        self.entry = self.waiting.take(self.id) orelse return self.destroy();
        const realm = self.entry.?.realm;
        if (realm.hasEngine()) if (globalOf(realm)) |global| {
            if (dom.document_activity.queuedUntilFullyActive(global, .dom_manipulation, heardAgain, evicted, self)) return;
        };
        hear(self);
    }

    fn heardAgain(data: ?*anyopaque) void {
        hear(@ptrCast(@alignCast(data.?)));
    }

    fn hear(self: *Step) void {
        defer self.destroy();
        const entry = self.entry.?;
        if (!entry.realm.hasEngine()) return entry.waiter.dropped(entry.waiter.context);
        engine.runTaskInRealm(entry.realm, inRealm, self) catch entry.waiter.dropped(entry.waiter.context);
    }

    fn inRealm(data: ?*anyopaque) void {
        const self: *Step = @ptrCast(@alignCast(data.?));
        const waiter = self.entry.?.waiter;
        waiter.heard(waiter.context, &self.outcome);
    }

    /// Its page was given up.
    fn evicted(data: ?*anyopaque) void {
        const self: *Step = @ptrCast(@alignCast(data.?));
        const waiter = self.entry.?.waiter;
        waiter.dropped(waiter.context);
        self.destroy();
    }

    /// The loop ended, and the realm before it (`environmentEnded`). Any thread.
    fn unheard(data: ?*anyopaque) void {
        const self: *Step = @ptrCast(@alignCast(data.?));
        self.destroy();
    }

    /// Any thread.
    fn destroy(self: *Step) void {
        const allocator = self.allocator;
        if (self.outcome == .opened) self.source.letGo(self.outcome.opened.open);
        if (self.received) |*received| received.deinit() else self.outcome.deinit(allocator);
        self.work.deinit(allocator);
        self.asking.deinit(allocator);
        allocator.free(self.site);
        if (self.sink) |sink| sink.release();
        allocator.destroy(self);
    }
};

/// The steps of a Browser's realms that are under way. What waits for one has handles of its realm's agent, and is let go on that thread alone.
const Waiting = struct {
    const Entry = struct { realm: runtime.Context, waiter: Waiter };

    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    entries: std.AutoArrayHashMapUnmanaged(u64, Entry) = .empty,
    last: u64 = 0,

    pub fn init(allocator: Allocator) Waiting {
        return .{ .allocator = allocator };
    }

    /// With the scope, after every realm.
    pub fn deinit(self: *Waiting) void {
        if (self.entries.count() != 0) log.warn("{d} steps of File System outlived their realms", .{self.entries.count()});
        self.entries.deinit(self.allocator);
    }

    fn add(self: *Waiting, realm: runtime.Context, waiter: Waiter) Allocator.Error!u64 {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.last += 1;
        try self.entries.put(self.allocator, self.last, .{ .realm = realm, .waiter = waiter });
        return self.last;
    }

    /// Null: its realm ended.
    fn take(self: *Waiting, id: u64) ?Entry {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return (self.entries.fetchSwapRemove(id) orelse return null).value;
    }

    fn takeOneOf(self: *Waiting, realm: runtime.Context) ?Entry {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.values(), 0..) |entry, i| if (entry.realm == realm) {
            self.entries.swapRemoveAt(i);
            return entry;
        };
        return null;
    }
};

/// The end of a document or a worker (dom.unloading_cleanup), on its thread: nobody waits any more. The steps themselves go on to their end.
pub fn environmentEnded(environment: runtime.Context) void {
    const scope = environment.browserScope() orelse return;
    const waiting = scope.existing(Waiting) orelse return;
    while (waiting.takeOneOf(environment)) |entry| entry.waiter.dropped(entry.waiter.context);
}

/// "A new promise" for what comes of `work` (taken, as by `ask`). `context`, plain data with `deinit(self: *@This(), realm) void`, is taken too.
/// `settle` makes the value that it is resolved with, of an outcome that is no failure, or fails (`exceptionOf`).
pub fn promise(
    realm: runtime.Context,
    source: Source,
    site: []const u8,
    work: Work,
    context: anytype,
    comptime settle: fn (context: *@TypeOf(context), realm: runtime.Context, outcome: *Outcome) anyerror!engine.Owned,
) !runtime.JSValue {
    const Context = @TypeOf(context);
    const Pending = struct {
        const Self = @This();
        realm: runtime.Context,
        context: Context,
        capability: engine.PromiseCapability,

        fn heard(data: *anyopaque, outcome: *Outcome) void {
            const self: *Self = @ptrCast(@alignCast(data));
            defer self.destroy();
            self.settled(outcome) catch |err| {
                const exception = exceptionOf(self.realm, err) catch return;
                defer exception.release();
                engine.rejectPromise(&self.capability, exception.borrow()) catch {};
            };
        }

        fn settled(self: *Self, outcome: *Outcome) anyerror!void {
            if (outcome.* == .failure) return outcome.failure;
            const value = try settle(&self.context, self.realm, outcome);
            defer value.release();
            try engine.resolvePromise(&self.capability, value.borrow());
        }

        fn dropped(data: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(data));
            self.destroy();
        }

        fn destroy(self: *Self) void {
            engine.releasePromiseCapability(&self.capability);
            self.context.deinit(self.realm);
            self.realm.allocator.destroy(self);
        }
    };
    var its_work = work;
    var is_asked = false;
    errdefer if (!is_asked) its_work.deinit(source.allocator());
    var its_context = context;
    var is_taken = false;
    errdefer if (!is_taken) its_context.deinit(realm);
    const self = try realm.allocator.create(Pending);
    errdefer if (!is_taken) realm.allocator.destroy(self);
    self.* = .{ .realm = realm, .context = its_context, .capability = try engine.createPromise(realm) };
    is_taken = true;
    errdefer if (is_taken) self.destroy();
    const its = try engine.retainValue(realm, self.capability.promiseValue().?);
    errdefer its.release();
    is_asked = true;
    try ask(realm, source, site, work, .{ .context = self, .heard = Pending.heard, .dropped = Pending.dropped });
    return its.take();
}

/// The exception of a step that failed. OWNED.
pub fn exceptionOf(realm: runtime.Context, err: anyerror) !engine.Owned {
    const name: []const u8, const message: []const u8 = switch (err) {
        error.NotFound => .{ "NotFoundError", "Nothing has this name, or what it is in is gone" },
        error.TypeMismatch => .{ "TypeMismatchError", "What has this name is of the other kind" },
        error.NotEmpty => .{ "InvalidModificationError", "The directory is not empty" },
        error.Locked => .{ "NoModificationAllowedError", "The file is open" },
        error.Changed => .{ "NotReadableError", "The file has changed since" },
        error.QuotaExceeded => .{ "QuotaExceededError", "The site has no room left" },
        error.SyntaxError => .{ "SyntaxError", "The command lacks what it needs" },
        error.SecurityError => .{ "SecurityError", "This page has no storage" },
        error.OutOfMemory => return error.OutOfMemory,
        error.TypeError => return engine.createSimpleException(realm, .TypeError, "The argument is not valid"),
        else => .{ "UnknownError", "The files could not be read or written" },
    };
    return engine.createDOMException(realm, name, message);
}

/// "A promise rejected with" the exception of `err`.
pub fn rejected(realm: runtime.Context, err: anyerror) !runtime.JSValue {
    const exception = try exceptionOf(realm, err);
    defer exception.release();
    return (try engine.createRejectedPromise(realm, exception.borrow())).take();
}
