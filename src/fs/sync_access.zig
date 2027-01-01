//! FileSystemSyncAccessHandle (File System 2.6): a file that a dedicated worker reads and writes in its own calls, as a database in WebAssembly does.
//!
//! In one process a call goes straight to the file's content (storage/files/store.zig), on the worker's thread; in a page's process it is asked of
//! the browser's and waited for. What is written is done whole when a call returns, also where the worker is ended meanwhile: that stops its
//! script, and no call of Crane's.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const storage = @import("storage");
const Id = storage.files.store.Id;
const Error = storage.files.store.Error;
const steps = @import("steps.zig");
const Source = steps.Source;

/// The farthest place of a file that a system has.
const last_place = std.math.maxInt(i64);

pub const Access = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    source: Source,
    /// [[file]], with its exclusive lock. Null: [[state]] is "closed".
    open: ?Id,
    /// The file position cursor.
    at: u64,

    pub fn deinit(self: *Access) void {
        self.close();
    }

    /// 2.6.6, steps 1 to 6. Whoever asks for the file behind this finds it free: the lock is given back in the order in which all else is asked for.
    fn close(self: *Access) void {
        const open = self.open orelse return;
        self.open = null;
        self.source.letGo(open);
    }

    /// Step 1 of every other method.
    fn file(self: *const Access) error{InvalidStateError}!Id {
        return self.open orelse error.InvalidStateError;
    }

    fn ask(self: *const Access, work: steps.Work) Error!void {
        const away = self.source.store.away orelse return switch (work) {
            .write => |w| self.source.store.write(w.open, w.offset, w.bytes),
            .resize => |r| self.source.store.resize(r.open, r.size),
            .flush_handle => |open| self.source.store.flushHandle(open),
            else => error.StoreFailed,
        };
        var answer = try away.askAndWait("", &work);
        defer answer.deinit();
        if (answer.value == .failure) return answer.value.failure;
    }

    fn size(self: *const Access, open: Id) Error!u64 {
        const away = self.source.store.away orelse return self.source.store.sizeOfHandle(open);
        var answer = try away.askAndWait("", &.{ .size_of_handle = open });
        defer answer.deinit();
        return switch (answer.value) {
            .size => |its| its,
            .failure => |err| err,
            else => error.StoreFailed,
        };
    }

    /// As many bytes from `offset` on as `into` takes and the file has.
    fn bytes(self: *const Access, open: Id, offset: u64, into: []u8) Error!usize {
        const away = self.source.store.away orelse return self.source.store.readHandle(open, offset, into);
        var done: usize = 0;
        while (true) {
            const length = @min(into.len - done, piece);
            var answer = try away.askAndWait("", &.{ .read_handle = .{ .open = open, .offset = offset + done, .length = @intCast(length) } });
            defer answer.deinit();
            const got = switch (answer.value) {
                .bytes => |got| got,
                .failure => |err| return err,
                else => return error.StoreFailed,
            };
            if (got.len > length) return error.StoreFailed;
            @memcpy(into[done..][0..got.len], got);
            done += got.len;
            if (got.len < length or done == into.len) return done;
        }
    }

    /// How much one answer of the browser's process has.
    const piece = 4 << 20;
};

const slots = runtime.OwnState(interfaces.FileSystemSyncAccessHandle.State, Access);

fn of(handle: *runtime.Instance) error{TypeError}!*Access {
    return slots.get(handle) orelse error.TypeError;
}

/// "Create a new FileSystemSyncAccessHandle" for the open file `open`, which is this one's whatever happens. OWNED.
pub fn create(realm: runtime.Context, source: Source, open: Id) !engine.Owned {
    const handle = interfaces.FileSystemSyncAccessHandle.init(realm.allocator, realm) catch |err| {
        source.letGo(open);
        return err;
    };
    const generation = runtime.SlabAllocator.generationOf(handle);
    errdefer handle.releaseIfUnwrapped(generation);
    (slots.create(handle) catch |err| {
        source.letGo(open);
        return err;
    }).* = .{ .source = source, .open = open, .at = 0 };
    return engine.retainValue(realm, runtime.JSValue.fromInstance(handle));
}

/// The interface's own part of the destruction chain: a handle that nobody has any more is closed.
pub fn deinit(handle: *runtime.Instance) void {
    const access = slots.get(handle) orelse return;
    access.deinit();
    slots.remove(handle);
}

/// The bytes that `buffer` has, in place.
fn bytesOf(handle: *runtime.Instance, buffer: typedefs.AllowSharedBufferSource) ![]u8 {
    return engine.borrowAllowSharedBufferSourceBytes(handle.ctx, buffer.jsValue(runtime.JSValue) orelse return error.TypeError) orelse error.TypeError;
}

/// read() (2.6.1).
pub fn read(handle: *runtime.Instance, buffer: typedefs.AllowSharedBufferSource, at: ?u64) !u64 {
    const access = try of(handle);
    // 1.
    const file = try access.file();
    // 2, 5-6.
    const into = try bytesOf(handle, buffer);
    const start = at orelse access.at;
    if (start > last_place) return error.TypeError;
    // 8-14. What fails has read nothing (12.2).
    const got = access.bytes(file, start, into) catch 0;
    // 7. Behind the file's end, where the cursor goes. 15-16.
    access.at = if (got == 0) @min(start, access.size(file) catch start) else start + got;
    return got;
}

/// write() (2.6.2).
pub fn write(handle: *runtime.Instance, buffer: typedefs.AllowSharedBufferSource, at: ?u64) !u64 {
    const access = try of(handle);
    // 1.
    const file = try access.file();
    // 2-3, 6.
    const data = try bytesOf(handle, buffer);
    const position = at orelse access.at;
    if (position > last_place) return error.TypeError;
    // 7-14. Nothing is written in part: a write is there whole, or has failed.
    access.ask(.{ .write = .{ .open = file, .offset = position, .bytes = data } }) catch |err| return refusal(err);
    // 15-16.
    access.at = position + data.len;
    return data.len;
}

/// truncate() (2.6.3).
pub fn truncate(handle: *runtime.Instance, size: u64) !void {
    const access = try of(handle);
    // 1.
    const file = try access.file();
    // 4.
    if (size > last_place) return error.TypeError;
    // 5-6.
    access.ask(.{ .resize = .{ .open = file, .size = size } }) catch |err| return refusal(err);
    // 7.
    access.at = @min(access.at, size);
}

/// getSize() (2.6.4).
pub fn getSize(handle: *runtime.Instance) !u64 {
    const access = try of(handle);
    return access.size(try access.file()) catch |err| return refusal(err);
}

/// flush() (2.6.5).
pub fn flush(handle: *runtime.Instance) !void {
    const access = try of(handle);
    access.ask(.{ .flush_handle = try access.file() }) catch |err| return refusal(err);
}

/// close() (2.6.6).
pub fn close(handle: *runtime.Instance) !void {
    (try of(handle)).close();
}

/// What a step throws that failed: the site has no room, or an InvalidStateError - also where the site's data was cleared under the handle, as in
/// Firefox 162 and Safari 27.3 (in Chrome 160 it goes on in a file that nobody else sees, and its close() never returns).
fn refusal(err: Error) anyerror {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.QuotaExceeded => error.QuotaExceededError,
        else => error.InvalidStateError,
    };
}
