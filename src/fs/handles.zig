//! FileSystemHandle, FileSystemFileHandle and FileSystemDirectoryHandle (File System 2.2 to 2.4), and the root that navigator.storage gives.
//!
//! A handle is its locator and nothing else: the storage key of who got the root, and a path below it. What a step finds there is what has that
//! path when it runs. Every method's "permission state" is "granted": the files are the site's own (3, step 3.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const storage = @import("storage");
const files = storage.files;
const Kind = files.store.Kind;
const steps = @import("steps.zig");
const Source = steps.Source;
const Outcome = steps.Outcome;
const writable = @import("writable.zig");
const sync_access = @import("sync_access.zig");
const blob_bytes = dom.blob_bytes;

/// "File system locator" (2.1). Its root is the site: `site` is the storage key, serialized, whose files they are.
pub const Locator = struct {
    /// Kept in the handle's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    allocator: Allocator,
    /// OWNED, and all of `path`.
    site: []const u8,
    kind: Kind,
    /// Without the empty name of the root that the specification's has first.
    path: []const []const u8,

    /// A copy, of `name` in the directory `parent` where it is given.
    fn init(allocator: Allocator, site: []const u8, kind: Kind, path: []const []const u8, name: ?[]const u8) Allocator.Error!Locator {
        const its_path = try allocator.alloc([]const u8, path.len + @intFromBool(name != null));
        var made: usize = 0;
        errdefer {
            for (its_path[0..made]) |one| allocator.free(one);
            allocator.free(its_path);
        }
        for (path) |one| {
            its_path[made] = try allocator.dupe(u8, one);
            made += 1;
        }
        if (name) |last| {
            its_path[made] = try allocator.dupe(u8, last);
            made += 1;
        }
        return .{ .allocator = allocator, .site = try allocator.dupe(u8, site), .kind = kind, .path = its_path };
    }

    pub fn deinit(self: *Locator) void {
        for (self.path) |one| self.allocator.free(one);
        self.allocator.free(self.path);
        self.allocator.free(self.site);
    }

    /// "The same locator as".
    fn equals(self: *const Locator, other: *const Locator) bool {
        return self.kind == other.kind and std.mem.eql(u8, self.site, other.site) and self.path.len == other.path.len and self.holds(other);
    }

    /// Whether the path of `other` begins with this one.
    fn holds(self: *const Locator, other: *const Locator) bool {
        if (self.path.len > other.path.len) return false;
        for (self.path, other.path[0..self.path.len]) |mine, its| if (!std.mem.eql(u8, mine, its)) return false;
        return true;
    }
};

const slots = runtime.OwnState(interfaces.FileSystemHandle.State, Locator);

/// The locator of `handle`. BORROWED. Null: an instance that no steps made.
pub fn locatorOf(handle: *runtime.Instance) ?*Locator {
    return slots.get(handle);
}

/// FileSystemHandle's own part of the destruction chain.
pub fn deinit(handle: *runtime.Instance) void {
    const locator = slots.get(handle) orelse return;
    locator.deinit();
    slots.remove(handle);
}

/// "Create a child FileSystemFileHandle", "... FileSystemDirectoryHandle", and a new one: of `path`, and of `name` in it where that is given.
/// Wrapped, so that what fails before script has it leaves nothing behind. OWNED.
pub fn create(realm: runtime.Context, site: []const u8, kind: Kind, path: []const []const u8, name: ?[]const u8) !engine.Owned {
    const handle = switch (kind) {
        .file => try interfaces.FileSystemFileHandle.init(realm.allocator, realm),
        .directory => try interfaces.FileSystemDirectoryHandle.init(realm.allocator, realm),
    };
    const generation = runtime.SlabAllocator.generationOf(handle);
    errdefer handle.releaseIfUnwrapped(generation);
    var locator = try Locator.init(realm.allocator, site, kind, path, name);
    (slots.create(handle) catch |err| {
        locator.deinit();
        return err;
    }).* = locator;
    return engine.retainValue(realm, runtime.JSValue.fromInstance(handle));
}

// ----------------------------------------------------------------------
// navigator.storage.getDirectory() (3)
// ----------------------------------------------------------------------

pub fn getDirectory(manager: *runtime.Instance) !runtime.JSValue {
    const realm = manager.ctx;
    // 1-2. "Obtain a local storage bottle map": failure is a SecurityError.
    const site = siteOf(realm) catch |err| return steps.rejected(realm, err);
    defer realm.allocator.free(site);
    // 3. Every site has a root, which nothing has to make (storage/files/store.zig).
    // 4-7.
    const root = try create(realm, site, .directory, &.{}, null);
    defer root.release();
    // 8.
    return (try engine.createResolvedPromise(realm, root.borrow())).take();
}

/// The storage key of `realm`'s global, serialized. OWNED (`realm.allocator`).
fn siteOf(realm: runtime.Context) ![]u8 {
    const global = globalOf(realm) orelse return error.InvalidStateError;
    const key = (try dom.global_settings.storageKeyOf(global)) orelse return error.SecurityError;
    return key.serialize(realm.allocator);
}

// ----------------------------------------------------------------------
// FileSystemHandle (2.2)
// ----------------------------------------------------------------------

/// "The last item of this's locator's path": of the root the empty name. BORROWED.
pub fn nameOf(handle: *runtime.Instance) ![]const u8 {
    const locator = locatorOf(handle) orelse return error.InvalidStateError;
    return if (locator.path.len == 0) "" else locator.path[locator.path.len - 1];
}

/// isSameEntry() (2.2.1).
pub fn isSameEntry(handle: *runtime.Instance, other: *runtime.Instance) !runtime.JSValue {
    const mine = locatorOf(handle) orelse return error.InvalidStateError;
    const its = locatorOf(other) orelse return error.InvalidStateError;
    return (try engine.createResolvedPromise(handle.ctx, .fromBoolean(mine.equals(its)))).take();
}

/// move(): what the handle stands for is the entry `name` of the directory `parent` from here on - its own name or its own directory where one is
/// not given - and so is the handle. In no standard yet (specs/supplementary/file-system-move.idl).
pub fn move(handle: *runtime.Instance, parent: ?*runtime.Instance, name: ?[]const u8) !runtime.JSValue {
    const realm = handle.ctx;
    const locator = locatorOf(handle) orelse return error.InvalidStateError;
    if (name) |its| if (!files.calls.isValidName(its)) return steps.rejected(realm, error.TypeError);
    // The root has no name, and no directory.
    if (locator.path.len == 0) return steps.rejected(realm, error.NotEmpty);
    const into = if (parent) |directory| into: {
        const its = locatorOf(directory) orelse return error.InvalidStateError;
        // Another site's, as a page of the same origin below another one may have sent it.
        if (!std.mem.eql(u8, its.site, locator.site)) return steps.rejected(realm, error.NotEmpty);
        break :into its.path;
    } else locator.path[0 .. locator.path.len - 1];
    const source = try Source.of(realm);
    const Moved = struct {
        /// The handle, which a page may have let go meanwhile.
        hold: runtime.ObjectHold,
        /// Where it stands then. OWNED, until it is the handle's.
        locator: ?Locator,

        fn settle(self: *@This(), _: runtime.Context, _: *Outcome) anyerror!engine.Owned {
            if (self.hold.alive()) if (locatorOf(self.hold.instance)) |its| {
                its.deinit();
                its.* = self.locator.?;
                self.locator = null;
            };
            return .{ .value = .undefined };
        }

        pub fn deinit(self: *@This(), _: runtime.Context) void {
            if (self.locator) |*its| its.deinit();
            self.hold.give();
        }
    };
    const new_name = name orelse locator.path[locator.path.len - 1];
    const work = try (steps.Work{ .move = .{ .path = locator.path, .into = into, .name = new_name } }).clone(source.allocator());
    const moved: Moved = made: {
        errdefer {
            var its = work;
            its.deinit(source.allocator());
        }
        var its = try Locator.init(realm.allocator, locator.site, locator.kind, into, new_name);
        errdefer its.deinit();
        break :made .{ .hold = try .take(handle), .locator = its };
    };
    return steps.promise(realm, source, locator.site, work, moved, Moved.settle);
}

/// The serialization steps (2.2), of both heirs: the origin, and the locator, whose root is the site.
pub fn serialize(handle: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    const locator = locatorOf(handle) orelse return error.DataCloneError;
    const origin = try originOf(handle.ctx);
    defer handle.ctx.allocator.free(origin);
    try serialized.writeString(origin);
    try serialized.writeString(locator.site);
    try serialized.writeUint32(@backingInt(locator.kind));
    try serialized.writeUint32(@intCast(locator.path.len));
    for (locator.path) |name| try serialized.writeString(name);
}

/// The deserialization steps, for `handle`, a new one of `kind`.
pub fn deserialize(serialized: *runtime.DeserializationRecord, handle: *runtime.Instance, kind: Kind, target_realm: runtime.Context) !void {
    // HTML StructuredDeserialize step 22.2: where the interface is not exposed. It is [SecureContext].
    if (!isSecureContext(target_realm)) return error.DataCloneError;
    // 1. Another origin's.
    const origin = try originOf(target_realm);
    defer target_realm.allocator.free(origin);
    if (!std.mem.eql(u8, try serialized.readString(), origin)) return error.DataCloneError;
    // 2.
    const site = try serialized.readString();
    if (try serialized.readUint32() != @backingInt(kind)) return error.DataCloneError;
    const length = try serialized.readUint32();
    if (length > serialized.remaining().len) return error.DataCloneError;
    const path = try target_realm.allocator.alloc([]const u8, length);
    defer target_realm.allocator.free(path);
    for (path) |*name| {
        name.* = try serialized.readString();
        // (The record may come from another process, or from a database.)
        if (!files.calls.isValidName(name.*)) return error.DataCloneError;
    }
    var locator = try Locator.init(target_realm.allocator, site, kind, path, null);
    (slots.create(handle) catch |err| {
        locator.deinit();
        return err;
    }).* = locator;
}

fn isSecureContext(realm: runtime.Context) bool {
    const global = globalOf(realm) orelse return false;
    return (dom.global_settings.of(global) orelse return false).is_secure_context(global);
}

/// The serialized origin of `realm`'s settings object. OWNED (`realm.allocator`).
fn originOf(realm: runtime.Context) ![]const u8 {
    const global = globalOf(realm) orelse return error.DataCloneError;
    return (dom.global_settings.of(global) orelse return error.DataCloneError).origin(global);
}

fn globalOf(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    return @ptrCast(@alignCast(record.global_object orelse return null));
}

// ----------------------------------------------------------------------
// FileSystemDirectoryHandle (2.4)
// ----------------------------------------------------------------------

/// getFileHandle() (2.4.2) and getDirectoryHandle() (2.4.3).
pub fn getChild(directory: *runtime.Instance, name: []const u8, kind: Kind, create_it: bool) !runtime.JSValue {
    const realm = directory.ctx;
    const locator = locatorOf(directory) orelse return error.InvalidStateError;
    // 5.1.
    if (!files.calls.isValidName(name)) return steps.rejected(realm, error.TypeError);
    const source = try Source.of(realm);
    const Child = struct {
        /// The child's. OWNED.
        locator: Locator,

        fn settle(self: *@This(), its_realm: runtime.Context, _: *Outcome) anyerror!engine.Owned {
            return create(its_realm, self.locator.site, self.locator.kind, self.locator.path, null);
        }

        pub fn deinit(self: *@This(), _: runtime.Context) void {
            self.locator.deinit();
        }
    };
    var child: Child = .{ .locator = try .init(realm.allocator, locator.site, kind, locator.path, name) };
    const work = (steps.Work{ .child = .{ .path = locator.path, .name = name, .kind = kind, .create = create_it } }).clone(source.allocator()) catch |err| {
        child.deinit(realm);
        return err;
    };
    return steps.promise(realm, source, locator.site, work, child, Child.settle);
}

/// What needs nothing but its outcome.
const Nothing = struct {
    fn settle(_: *Nothing, _: runtime.Context, _: *Outcome) anyerror!engine.Owned {
        return .{ .value = .undefined };
    }

    pub fn deinit(_: *Nothing, _: runtime.Context) void {}
};

/// removeEntry() (2.4.4).
pub fn removeEntry(directory: *runtime.Instance, name: []const u8, recursive: bool) !runtime.JSValue {
    const realm = directory.ctx;
    const locator = locatorOf(directory) orelse return error.InvalidStateError;
    // 4.1.
    if (!files.calls.isValidName(name)) return steps.rejected(realm, error.TypeError);
    const source = try Source.of(realm);
    const work = try (steps.Work{ .remove = .{ .path = locator.path, .name = name, .recursive = recursive } }).clone(source.allocator());
    return steps.promise(realm, source, locator.site, work, Nothing{}, Nothing.settle);
}

/// resolve() (2.4.5), "resolve" of 2.1: where `descendant` is below `directory`.
pub fn resolve(directory: *runtime.Instance, descendant: *runtime.Instance) !runtime.JSValue {
    const realm = directory.ctx;
    const root = locatorOf(directory) orelse return error.InvalidStateError;
    const child = locatorOf(descendant) orelse return error.InvalidStateError;
    // 2.1, 2.5, 2.6. (2.4: a file has no directory's path.)
    const is_below = std.mem.eql(u8, root.site, child.site) and root.holds(child) and !(child.kind == .file and child.path.len == root.path.len);
    if (!is_below) return (try engine.createResolvedPromise(realm, .null)).take();
    // 2.7-2.9.
    const names = child.path[root.path.len..];
    const values = try realm.allocator.alloc(runtime.JSValue, names.len);
    defer realm.allocator.free(values);
    for (names, values) |name, *value| value.* = .fromStringRef(name);
    const array = try engine.createSequenceOfValues(realm, values);
    defer array.release();
    return (try engine.createResolvedPromise(realm, array.borrow())).take();
}

// ----------------------------------------------------------------------
// FileSystemFileHandle (2.3)
// ----------------------------------------------------------------------

/// createWritable() (2.3.2).
pub fn createWritable(file: *runtime.Instance, keep_existing: bool) !runtime.JSValue {
    const realm = file.ctx;
    const locator = locatorOf(file) orelse return error.InvalidStateError;
    const source = try Source.of(realm);
    const work = try (steps.Work{ .open_stream = .{ .path = locator.path, .keep = keep_existing } }).clone(source.allocator());
    const Stream = struct {
        source: Source,

        // 5.7.2-4.
        fn settle(self: *@This(), its_realm: runtime.Context, outcome: *Outcome) anyerror!engine.Owned {
            const open = outcome.opened.open;
            // The stream's from here on, whatever comes of it.
            outcome.* = .done;
            return writable.create(its_realm, self.source, open);
        }

        pub fn deinit(_: *@This(), _: runtime.Context) void {}
    };
    return steps.promise(realm, source, locator.site, work, Stream{ .source = source }, Stream.settle);
}

/// createSyncAccessHandle() (2.3.3). (5: it is in a bucket file system, as every handle is here.)
pub fn createSyncAccessHandle(file: *runtime.Instance) !runtime.JSValue {
    const realm = file.ctx;
    const locator = locatorOf(file) orelse return error.InvalidStateError;
    const source = try Source.of(realm);
    const work = try (steps.Work{ .open_handle = locator.path }).clone(source.allocator());
    const Handle = struct {
        source: Source,

        // 6.8.2-3.
        fn settle(self: *@This(), its_realm: runtime.Context, outcome: *Outcome) anyerror!engine.Owned {
            const open = outcome.opened.open;
            // The handle's from here on, whatever comes of it.
            outcome.* = .done;
            return sync_access.create(its_realm, self.source, open);
        }

        pub fn deinit(_: *@This(), _: runtime.Context) void {}
    };
    return steps.promise(realm, source, locator.site, work, Handle{ .source = source }, Handle.settle);
}

/// getFile() (2.3.1).
pub fn getFile(file: *runtime.Instance) !runtime.JSValue {
    const realm = file.ctx;
    const locator = locatorOf(file) orelse return error.InvalidStateError;
    const source = try Source.of(realm);
    const Snapshot = struct {
        source: Source,
        /// OWNED.
        locator: Locator,

        fn settle(self: *@This(), its_realm: runtime.Context, outcome: *Outcome) anyerror!engine.Owned {
            const made = try fileOf(its_realm, self.source, &self.locator, outcome.state);
            return engine.retainValue(its_realm, runtime.JSValue.fromInstance(made)) catch |err| {
                made.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(made));
                return err;
            };
        }

        pub fn deinit(self: *@This(), _: runtime.Context) void {
            self.locator.deinit();
        }
    };
    var snapshot: Snapshot = .{ .source = source, .locator = try .init(realm.allocator, locator.site, .file, locator.path, null) };
    const work = (steps.Work{ .state = locator.path }).clone(source.allocator()) catch |err| {
        snapshot.deinit(realm);
        return err;
    };
    return steps.promise(realm, source, locator.site, work, snapshot, Snapshot.settle);
}

/// 4.3.4-9: a File whose bytes are read when somebody asks for them, and are an error once the file has others. Unwrapped.
fn fileOf(realm: runtime.Context, source: Source, locator: *const Locator, state: files.store.State) !*runtime.Instance {
    const name = locator.path[locator.path.len - 1];
    const memory = source.allocator();
    const bytes = try memory.create(Bytes);
    bytes.* = .{ .allocator = memory, .source = source, .content = state.content, .change = state.change, .locator = Locator.init(memory, locator.site, .file, locator.path, null) catch |err| {
        memory.destroy(bytes);
        return err;
    } };
    const backing = blob_bytes.FileBacking.init(memory, bytes, &Bytes.ops, state.size, state.modified_ms *| std.time.ns_per_ms) catch |err| {
        Bytes.release(bytes);
        return err;
    };
    defer backing.release();
    const data = try blob_bytes.BlobData.initFile(realm.allocator, backing, html.file_selection.wellKnownTypeForName(name));
    errdefer data.deinit();
    return blob_bytes.createFileFromData(realm, data, name, state.modified_ms, "");
}

/// The bytes of a File of getFile().
const Bytes = struct {
    /// `source.allocator()`, asked once: a blob URL may have the File until the browser context's end, and the files go in no order with it.
    allocator: Allocator,
    source: Source,
    content: files.store.Id,
    change: u64,
    /// OWNED (`allocator`).
    locator: Locator,

    const ops: blob_bytes.FileSourceOps = .{ .read = read, .read_into = readInto, .release = release };

    /// How much one answer of the browser's process has.
    const piece = 4 << 20;

    fn of(context: *anyopaque) *Bytes {
        return @ptrCast(@alignCast(context));
    }

    fn read(context: *anyopaque, offset: u64, length: u32, allocator: Allocator) blob_bytes.FileReadError![]u8 {
        const bytes = try allocator.alloc(u8, length);
        errdefer allocator.free(bytes);
        const got = try readInto(context, offset, bytes, .snapshot);
        return if (got == bytes.len) bytes else allocator.realloc(bytes, got);
    }

    /// (A file of a site that has changed has no other bytes to give: its old ones are gone, and `as_is` is what an upload of a person's own
    /// file asks for.)
    fn readInto(context: *anyopaque, offset: u64, into: []u8, _: blob_bytes.ReadMode) blob_bytes.FileReadError!usize {
        const self = of(context);
        const store = self.source.store;
        const away = store.away orelse return store.read(self.source.browser, self.locator.site, self.locator.path, self.content, self.change, offset, into) catch |err| return refusal(err);
        var done: usize = 0;
        while (true) {
            const length = @min(into.len - done, piece);
            var answer = away.askAndWait(self.locator.site, &.{ .read = .{ .path = self.locator.path, .content = self.content, .change = self.change, .offset = offset + done, .length = @intCast(length) } }) catch |err| return refusal(err);
            defer answer.deinit();
            const got = switch (answer.value) {
                .bytes => |got| got,
                .failure => |err| return refusal(err),
                else => return error.NotReadableError,
            };
            if (got.len > length) return error.NotReadableError;
            @memcpy(into[done..][0..got.len], got);
            done += got.len;
            if (got.len < length or done == into.len) return done;
        }
    }

    fn refusal(err: files.store.Error) blob_bytes.FileReadError {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NotFound => error.NotFoundError,
            else => error.NotReadableError,
        };
    }

    /// Any thread.
    fn release(context: *anyopaque) void {
        const self = of(context);
        const allocator = self.allocator;
        self.locator.deinit();
        allocator.destroy(self);
    }
};
