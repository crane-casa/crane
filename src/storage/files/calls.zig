//! What the interfaces of File System ask of a Browser's files (store.zig): one step as plain data, and what came of it. It runs where the
//! files are: on the storage sequence, on the caller's thread, or in the browser's process for a page that has one of its own (away.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const store = @import("store.zig");
const FileStore = store.FileStore;
const dropping = @import("dropping");

/// A locator's path (File System 2.1) without the empty name of the root.
pub const Path = []const []const u8;

pub const Work = union(enum) {
    /// The directory `path` has an entry `name` of this kind, or gets one.
    child: struct { path: Path, name: []const u8, kind: store.Kind, create: bool },
    remove: struct { path: Path, name: []const u8, recursive: bool },
    /// What has the path `path` is the entry `name` of the directory `into`.
    move: struct { path: Path, into: Path, name: []const u8 },
    /// The entries of the directory `path` after the name `after`, up to `most`.
    children: struct { path: Path, after: ?[]const u8, most: u32 },
    state: Path,
    /// Of a `File` that getFile() made.
    read: struct { path: Path, content: store.Id, change: u64, offset: u64, length: u32 },
    open_stream: struct { path: Path, keep: bool },
    /// Of a synchronous handle.
    open_handle: Path,
    /// Into a stream or a handle, and its size.
    write: struct { open: store.Id, offset: u64, bytes: []const u8 },
    resize: struct { open: store.Id, size: u64 },
    /// A stream's.
    close: store.Id,
    /// Of a handle.
    read_handle: struct { open: store.Id, offset: u64, length: u32 },
    size_of_handle: store.Id,
    flush_handle: store.Id,

    /// A copy. OWNED.
    pub fn clone(self: Work, allocator: Allocator) Allocator.Error!Work {
        return copyOf(Work, allocator, self);
    }

    /// Of a `clone`.
    pub fn deinit(self: *Work, allocator: Allocator) void {
        freeOf(Work, allocator, self.*);
        self.* = .{ .close = 0 };
    }

    /// The open file that it is about, if it is about one.
    pub fn openOf(self: *const Work) ?store.Id {
        return switch (self.*) {
            .write => |w| w.open,
            .resize => |r| r.open,
            .read_handle => |r| r.open,
            .close, .size_of_handle, .flush_handle => |open| open,
            .child, .remove, .move, .children, .state, .read, .open_stream, .open_handle => null,
        };
    }

    /// Whether each name in it is one that an entry can have.
    pub fn hasValidNames(self: *const Work) bool {
        const path: Path, const name: ?[]const u8 = switch (self.*) {
            .child => |c| .{ c.path, c.name },
            .remove => |r| .{ r.path, r.name },
            .move => |m| {
                for (m.into) |one| if (!isValidName(one)) return false;
                for (m.path) |one| if (!isValidName(one)) return false;
                return isValidName(m.name);
            },
            .children => |c| .{ c.path, null },
            .state, .open_handle => |path| .{ path, null },
            .read => |r| .{ r.path, null },
            .open_stream => |o| .{ o.path, null },
            .write, .resize, .close, .read_handle, .size_of_handle, .flush_handle => return true,
        };
        for (path) |one| if (!isValidName(one)) return false;
        return if (name) |its| isValidName(its) else true;
    }
};

pub const Outcome = union(enum) {
    done,
    failure: store.Error,
    children: []const store.Child,
    state: store.State,
    bytes: []const u8,
    /// Whoever gets it ends it: `close`, or `FileStore.letGo`.
    opened: FileStore.Opened,
    size: u64,

    /// Not what `opened` holds.
    pub fn deinit(self: *Outcome, allocator: Allocator) void {
        freeOf(Outcome, allocator, self.*);
        self.* = .done;
    }
};

/// "Valid file name" (2.1). A backslash separates nothing on any system that Crane has the files of a site on, for no such name ever reaches
/// the disk (store.zig); Chrome, Firefox and Safari refuse it all the same, so that a page finds one rule on every system.
pub fn isValidName(name: []const u8) bool {
    return name.len != 0 and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..") and std.mem.findAny(u8, name, "/\\") == null;
}

/// `work` on `files`, whose store is `browser`'s, for the storage key `site`. The outcome is OWNED by `allocator`. Null: `asking.waiter` hears
/// whether it may be tried again, and may have by now: nothing of this step is the caller's any more.
pub fn perform(files: *FileStore, browser: *platform.BrowserPlatform, allocator: Allocator, site: []const u8, work: *const Work, asking: *store.Asking) ?Outcome {
    for (0..2) |_| {
        dropping.all(&asking.in_way);
        return performOrFail(files, browser, allocator, site, work, asking) catch |err| {
            if (err == error.Locked) switch (files.makeWay(asking.in_way.items, asking.waiter)) {
                .free => continue,
                .closed => {},
                .asked => return null,
            };
            return .{ .failure = err };
        };
    }
    return .{ .failure = error.Locked };
}

fn performOrFail(files: *FileStore, browser: *platform.BrowserPlatform, allocator: Allocator, site: []const u8, work: *const Work, asking: *store.Asking) store.Error!Outcome {
    switch (work.*) {
        .child => |c| try files.getChild(browser, site, c.path, c.name, c.kind, c.create),
        .remove => |r| try files.removeChild(browser, site, r.path, r.name, r.recursive, asking),
        .move => |m| try files.moveChild(browser, site, m.path, m.into, m.name, asking),
        .children => |c| return .{ .children = try files.children(browser, allocator, site, c.path, c.after, c.most) },
        .state => |path| return .{ .state = try files.stateOf(browser, site, path) },
        .read => |r| {
            const bytes = try allocator.alloc(u8, r.length);
            errdefer allocator.free(bytes);
            const got = try files.read(browser, site, r.path, r.content, r.change, r.offset, bytes);
            return .{ .bytes = if (got == bytes.len) bytes else try allocator.realloc(bytes, got) };
        },
        .open_stream => |o| return .{ .opened = try files.openStream(browser, site, o.path, o.keep, asking) },
        .open_handle => |path| return .{ .opened = try files.openHandle(browser, site, path, asking) },
        .read_handle => |r| {
            const bytes = try allocator.alloc(u8, r.length);
            errdefer allocator.free(bytes);
            const got = try files.readHandle(r.open, r.offset, bytes);
            return .{ .bytes = if (got == bytes.len) bytes else try allocator.realloc(bytes, got) };
        },
        .size_of_handle => |open| return .{ .size = try files.sizeOfHandle(open) },
        .flush_handle => |open| try files.flushHandle(open),
        .write => |w| try files.write(w.open, w.offset, w.bytes),
        .resize => |r| try files.resize(r.open, r.size),
        .close => |open| try files.closeStream(browser, open),
    }
    return .done;
}

fn copyOf(comptime T: type, allocator: Allocator, value: T) Allocator.Error!T {
    switch (@typeInfo(T)) {
        .pointer => |info| {
            const out = try allocator.alloc(info.child, value.len);
            if (info.child == u8) {
                @memcpy(out, value);
                return out;
            }
            var made: usize = 0;
            errdefer {
                for (out[0..made]) |one| freeOf(info.child, allocator, one);
                allocator.free(out);
            }
            for (value, out) |one, *slot| {
                slot.* = try copyOf(info.child, allocator, one);
                made += 1;
            }
            return out;
        },
        .optional => |info| return if (value) |its| try copyOf(info.child, allocator, its) else null,
        .@"struct" => {
            var out = value;
            const fields = comptime std.meta.fieldNames(T);
            inline for (fields, 0..) |name, i| {
                errdefer inline for (fields[0..i]) |before| freeOf(@FieldType(T, before), allocator, @field(out, before));
                @field(out, name) = try copyOf(@FieldType(T, name), allocator, @field(value, name));
            }
            return out;
        },
        .@"union" => switch (value) {
            inline else => |its, tag| return @unionInit(T, @tagName(tag), try copyOf(@TypeOf(its), allocator, its)),
        },
        else => return value,
    }
}

fn freeOf(comptime T: type, allocator: Allocator, value: T) void {
    switch (@typeInfo(T)) {
        .pointer => |info| {
            if (info.child != u8) for (value) |one| freeOf(info.child, allocator, one);
            allocator.free(value);
        },
        .optional => |info| if (value) |its| freeOf(info.child, allocator, its),
        .@"struct" => inline for (comptime std.meta.fieldNames(T)) |name| freeOf(@FieldType(T, name), allocator, @field(value, name)),
        .@"union" => switch (value) {
            inline else => |its| freeOf(@TypeOf(its), allocator, its),
        },
        else => {},
    }
}
