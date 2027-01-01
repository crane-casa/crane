//! The asynchronous iteration of a FileSystemDirectoryHandle (File System 2.4.1): `for await`, entries(), keys() and values().
//!
//! "Past results" is the last name: a directory gives its entries in the order of their names, and the next ones are those behind it. So nothing
//! comes twice, whatever is made and removed meanwhile, and an iteration has little to keep however large the directory is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const storage = @import("storage");
const steps = @import("steps.zig");
const handles = @import("handles.zig");
const Outcome = steps.Outcome;
const Child = storage.files.store.Child;

/// How many entries are asked for at once.
const at_once = 128;

pub const What = enum { entries, keys, values };

/// The iterator object and a step that is under way have one each.
const Iteration = struct {
    allocator: Allocator,
    realm: runtime.Context,
    source: steps.Source,
    what: What,
    refs: u32 = 1,
    /// OWNED: a handle that goes meanwhile takes nothing with it.
    site: []const u8,
    path: []const []const u8,
    /// Those that were asked for and not given yet, from `given` on. OWNED.
    ready: []Child = &.{},
    given: usize = 0,
    /// The directory has no more behind `ready`.
    is_last: bool = false,

    /// A copy of `got` is ready, and what was before is given.
    fn take(self: *Iteration, got: []const Child) Allocator.Error!void {
        const copy = try self.allocator.alloc(Child, got.len);
        var made: usize = 0;
        errdefer {
            for (copy[0..made]) |child| self.allocator.free(child.name);
            self.allocator.free(copy);
        }
        for (got, copy) |child, *slot| {
            slot.* = .{ .name = try self.allocator.dupe(u8, child.name), .kind = child.kind };
            made += 1;
        }
        self.letReadyGo();
        self.ready = copy;
        self.is_last = got.len < at_once;
    }

    fn letReadyGo(self: *Iteration) void {
        for (self.ready) |child| self.allocator.free(child.name);
        self.allocator.free(self.ready);
        self.ready = &.{};
        self.given = 0;
    }

    fn release(self: *Iteration) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        const allocator = self.allocator;
        self.letReadyGo();
        for (self.path) |one| allocator.free(one);
        allocator.free(self.path);
        allocator.free(self.site);
        allocator.destroy(self);
    }

    /// 2.3.3-8: the iterator result of the next child. OWNED. Null: none is ready.
    fn nextOf(self: *Iteration, realm: runtime.Context) !?engine.Owned {
        if (self.given == self.ready.len) return if (self.is_last) try result(realm, .undefined, true) else null;
        const child = self.ready[self.given];
        const name: runtime.JSValue = .fromStringRef(child.name);
        // 5. It is a past result from here on.
        self.given += 1;
        if (self.what == .keys) return try result(realm, name, false);
        // 6-7.
        const handle = try handles.create(realm, self.site, child.kind, self.path, child.name);
        defer handle.release();
        if (self.what == .values) return try result(realm, handle.borrow(), false);
        const both = try engine.createSequenceOfValues(realm, &.{ name, handle.borrow() });
        defer both.release();
        return try result(realm, both.borrow(), false);
    }
};

/// ECMA-262 CreateIterResultObject. OWNED.
fn result(realm: runtime.Context, value: runtime.JSValue, is_done: bool) !engine.Owned {
    return engine.createDictionaryObject(realm, &.{ .{ .name = "value", .value = value }, .{ .name = "done", .value = .fromBoolean(is_done) } });
}

const iterator_steps: engine.AsyncIteratorSteps = .{ .next = next, .finalize = finalize };

/// "Asynchronous iterator initialization steps", and the iterator object. OWNED by who gets it.
pub fn start(directory: *runtime.Instance, what: What) !runtime.JSValue {
    const realm = directory.ctx;
    const locator = handles.locatorOf(directory) orelse return error.TypeError;
    if (locator.kind != .directory) return error.TypeError;
    const source = try steps.Source.of(realm);
    const allocator = realm.allocator;
    const self = try allocator.create(Iteration);
    self.* = .{ .allocator = allocator, .realm = realm, .source = source, .what = what, .site = &.{}, .path = &.{} };
    errdefer self.release();
    self.site = try allocator.dupe(u8, locator.site);
    const path = try allocator.alloc([]const u8, locator.path.len);
    for (path) |*one| one.* = &.{};
    self.path = path;
    for (path, locator.path) |*one, its| one.* = try allocator.dupe(u8, its);
    return (try engine.createAsyncIterator(realm, &iterator_steps, self, null)).take();
}

fn finalize(data: ?*anyopaque) void {
    const self: *Iteration = @ptrCast(@alignCast(data.?));
    self.release();
}

/// "Get the next iteration result". (One at a time: the engine waits for the one before, WebIDL 3.7.10.2.)
fn next(data: ?*anyopaque) engine.Error!engine.Owned {
    const self: *Iteration = @ptrCast(@alignCast(data.?));
    return nextOrFail(self) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ExceptionPending => error.ExceptionPending,
        else => error.OperationFailed,
    };
}

fn nextOrFail(self: *Iteration) !engine.Owned {
    const realm = self.realm;
    if (try self.nextOf(realm)) |ready| {
        defer ready.release();
        return engine.createResolvedPromise(realm, ready.borrow());
    }
    const Asked = struct {
        /// A reference.
        iteration: *Iteration,

        fn settle(its: *@This(), its_realm: runtime.Context, outcome: *Outcome) anyerror!engine.Owned {
            const iteration = its.iteration;
            try iteration.take(outcome.children);
            return (try iteration.nextOf(its_realm)) orelse error.InvalidStateError;
        }

        pub fn deinit(its: *@This(), _: runtime.Context) void {
            its.iteration.release();
        }
    };
    const after: ?[]const u8 = if (self.ready.len == 0) null else self.ready[self.ready.len - 1].name;
    const work = try (steps.Work{ .children = .{ .path = self.path, .after = after, .most = at_once } }).clone(self.source.allocator());
    self.refs += 1;
    return .{ .value = try steps.promise(realm, self.source, self.site, work, Asked{ .iteration = self }, Asked.settle) };
}
