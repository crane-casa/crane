//! The bytes of one file of a site (File System 2.1, "binary data"): a file of the profile's folder, or blocks in memory where a Browser keeps
//! nothing on the disk. What was never written reads as zeros, in both: a hole takes no memory, a block that had another site's bytes before is
//! cleared, and what is behind a new and smaller size is gone, also when the content grows again.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const dropping = @import("dropping");
const platform = @import("platform");

pub const Error = error{
    OutOfMemory,
    /// The disk is full, or the memory that all such files have together is.
    QuotaExceeded,
    StoreFailed,
};

pub const OpenError = Error || error{NotFound};

pub const block_size = 64 << 10;
const Block = [block_size]u8;

/// How much memory the contents of a process have together. A page can ask for a file of any size in one call, and the memory that it is
/// given is everybody's.
pub const Bound = struct {
    /// In bytes. Changed only before anything is kept.
    limit: u64,
    used: std.atomic.Value(u64) = .init(0),

    /// `limit`, or a quarter of the memory that there is: the machine's, or the container's where that allows less.
    pub fn init(limit: ?u64) Bound {
        return .{ .limit = limit orelse @divFloor(memoryThere(), 4) };
    }

    fn memoryThere() u64 {
        if (comptime platform.capabilities.page_processes != .unsupported) return platform.pageProcessRoom().memory;
        return @intFromFloat(platform.deviceMemoryGiB() * (1 << 30));
    }

    fn take(self: *Bound) error{QuotaExceeded}!void {
        if (self.used.fetchAdd(block_size, .monotonic) + block_size <= self.limit) return;
        self.giveBack(1);
        return error.QuotaExceeded;
    }

    fn giveBack(self: *Bound, blocks: u64) void {
        const before = self.used.fetchSub(blocks * block_size, .monotonic);
        invariant.assert(before >= blocks * block_size, @src());
    }
};

pub const Content = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`, all below.
    size: u64 = 0,
    bytes: union(enum) {
        file: platform.OpenFile,
        blocks: struct {
            bound: *Bound,
            /// A null one is zeros that nobody has written.
            list: std.ArrayListUnmanaged(?*Block) = .empty,
        },
    },

    /// An empty one in memory.
    pub fn inMemory(allocator: Allocator, bound: *Bound) Allocator.Error!*Content {
        const self = try allocator.create(Content);
        self.* = .{ .allocator = allocator, .bytes = .{ .blocks = .{ .bound = bound } } };
        return self;
    }

    /// The one in the file `path`.
    pub fn onDisk(allocator: Allocator, path: []const u8, opening: platform.FileOpening) OpenError!*Content {
        const self = try allocator.create(Content);
        errdefer allocator.destroy(self);
        const file = platform.openFile(.from(path), opening) catch |err| return diskError(err);
        errdefer platform.closeFile(file) catch {};
        self.* = .{ .allocator = allocator, .bytes = .{ .file = file } };
        if (opening == .existing) self.size = (platform.fileInfo(.from(path)) catch |err| return diskError(err)).size;
        return self;
    }

    pub fn retain(self: *Content) *Content {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Content) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        switch (self.bytes) {
            .file => |file| platform.closeFile(file) catch {},
            .blocks => |*blocks| {
                self.dropBlocks(0);
                blocks.list.deinit(self.allocator);
            },
        }
        self.allocator.destroy(self);
    }

    fn lock(self: *Content) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Content) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    pub fn length(self: *Content) u64 {
        self.lock();
        defer self.unlock();
        return self.size;
    }

    /// Fills `into` from `offset` on. How many bytes there were: fewer than `into` takes only at the end.
    pub fn read(self: *Content, offset: u64, into: []u8) Error!usize {
        self.lock();
        defer self.unlock();
        if (offset >= self.size) return 0;
        const there = into[0..@intCast(@min(into.len, self.size - offset))];
        switch (self.bytes) {
            .file => |file| return platform.readFileAt(file, offset, there) catch |err| return withoutNotFound(diskError(err)),
            .blocks => |*blocks| {
                var done: usize = 0;
                while (done < there.len) {
                    const at = offset + done;
                    const inside: usize = @intCast(at % block_size);
                    const part = there[done..][0..@min(there.len - done, block_size - inside)];
                    if (blocks.list.items[@intCast(at / block_size)]) |block| @memcpy(part, block[inside..][0..part.len]) else @memset(part, 0);
                    done += part.len;
                }
                return done;
            },
        }
    }

    /// Writes all of `data` at `offset`; what is between the old end and that is zeros. On an error the size is what it was.
    pub fn write(self: *Content, offset: u64, data: []const u8) Error!void {
        if (data.len == 0) return;
        self.lock();
        defer self.unlock();
        const end = std.math.add(u64, offset, data.len) catch return error.QuotaExceeded;
        switch (self.bytes) {
            .file => |file| platform.writeFileAt(file, offset, .from(data)) catch |err| {
                if (end > self.size) platform.resizeFile(file, self.size) catch {};
                return withoutNotFound(diskError(err));
            },
            .blocks => |*blocks| {
                try self.reach(end);
                errdefer self.dropBlocks(blocksOf(self.size));
                // Each of them first, so that a write is there whole or not at all.
                for (blocks.list.items[@intCast(offset / block_size)..@intCast(blocksOf(end))]) |*block| if (block.* == null) {
                    try blocks.bound.take();
                    errdefer blocks.bound.giveBack(1);
                    const new = try self.allocator.create(Block);
                    @memset(new, 0);
                    block.* = new;
                };
                var done: usize = 0;
                while (done < data.len) {
                    const at = offset + done;
                    const inside: usize = @intCast(at % block_size);
                    const part = data[done..][0..@min(data.len - done, block_size - inside)];
                    @memcpy(blocks.list.items[@intCast(at / block_size)].?[inside..][0..part.len], part);
                    done += part.len;
                }
            },
        }
        self.size = @max(self.size, end);
    }

    /// It has `size` bytes from now on, what is new of them zeros.
    pub fn resize(self: *Content, size: u64) Error!void {
        self.lock();
        defer self.unlock();
        switch (self.bytes) {
            .file => |file| platform.resizeFile(file, size) catch |err| return withoutNotFound(diskError(err)),
            .blocks => |*blocks| if (size >= self.size) try self.reach(size) else {
                self.dropBlocks(blocksOf(size));
                const inside: usize = @intCast(size % block_size);
                if (inside != 0) if (blocks.list.items[@intCast(size / block_size)]) |block| @memset(block[inside..], 0);
            },
        }
        self.size = size;
    }

    /// What was written is on the disk, where there is one.
    pub fn sync(self: *Content) Error!void {
        switch (self.bytes) {
            .file => |file| platform.syncFile(file) catch |err| return withoutNotFound(diskError(err)),
            .blocks => {},
        }
    }

    /// Takes over the bytes of `other`, being empty itself.
    pub fn copyFrom(self: *Content, other: *Content) Error!void {
        const size = other.length();
        const buffer = try self.allocator.alloc(u8, @intCast(@min(size, 16 * block_size)));
        defer self.allocator.free(buffer);
        var offset: u64 = 0;
        while (offset < size) {
            const got = try other.read(offset, buffer);
            if (got == 0) break;
            // A hole stays one.
            if (!std.mem.allEqual(u8, buffer[0..got], 0)) try self.write(offset, buffer[0..got]);
            offset += got;
        }
        try self.resize(size);
    }

    fn blocksOf(size: u64) u64 {
        return size / block_size + @intFromBool(size % block_size != 0);
    }

    /// The list has a place for each block of a content of `size` bytes.
    fn reach(self: *Content, size: u64) Error!void {
        const list = &self.bytes.blocks.list;
        const count = blocksOf(size);
        if (count <= list.items.len) return;
        if (count > std.math.maxInt(u32)) return error.QuotaExceeded;
        try list.appendNTimes(self.allocator, null, @intCast(count - list.items.len));
    }

    /// The blocks from `first` on are gone.
    fn dropBlocks(self: *Content, first: u64) void {
        const blocks = &self.bytes.blocks;
        if (first >= blocks.list.items.len) return;
        for (blocks.list.items[@intCast(first)..]) |block| if (block) |gone| {
            self.allocator.destroy(gone);
            blocks.bound.giveBack(1);
        };
        dropping.from(&blocks.list, @intCast(first));
    }
};

fn diskError(err: platform.Error) OpenError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoSpace => error.QuotaExceeded,
        error.NotFound => error.NotFound,
        else => error.StoreFailed,
    };
}

fn withoutNotFound(err: OpenError) Error {
    return switch (err) {
        error.NotFound => error.StoreFailed,
        else => |e| e,
    };
}
