//! curl's memory, where a test asks what curl does with it: every block has
//! pages of its own, and nobody can read or write them after its free, until
//! the test ends. A read of a freed block is a fault at its address then,
//! where another block would have its place or the old bytes would still be
//! there. It counts what is allocated, too, so that a test can say what a
//! transfer leaves behind.
//!
//! None of the test build's own checks sees such a read: libcurl's C code is
//! compiled without the C sanitizer (curl_build.zig `libcurl_sanitize_c`),
//! ThreadSanitizer instruments Crane's modules alone, and the poison that
//! glibc writes over a freed block only changes what the read finds.
//!
//! curl takes its memory functions once, when its global state is made
//! (curl_global_init_mem), and they take no context: one `CurlMemory` at a
//! time in a process. `start` ends the global state if somebody still holds
//! it - a transfer made with no process started holds it to the process's
//! end (curl_backend.zig `ensureGlobalInit`) - and `end` makes it again, on
//! libc's functions, for as many holders.

const std = @import("std");
const network = @import("fetch").network;
const curl_backend = network.curl_backend;
const posix = std.posix;

const Malloc = *const fn (size: usize) callconv(.c) ?*anyopaque;
const Free = *const fn (block: ?*anyopaque) callconv(.c) void;
const Realloc = *const fn (block: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque;
const Strdup = *const fn (text: [*:0]const u8) callconv(.c) ?[*:0]u8;
const Calloc = *const fn (count: usize, size: usize) callconv(.c) ?*anyopaque;
extern fn curl_global_init_mem(flags: c_long, m: Malloc, f: Free, r: Realloc, s: Strdup, c: Calloc) c_uint;
extern fn curl_global_cleanup() void;
extern fn curl_easy_init() ?*anyopaque;
extern fn curl_easy_cleanup(easy: *anyopaque) void;

const CURL_GLOBAL_DEFAULT: c_long = 3;

const Block = struct {
    len: usize,
    mapped: usize,
    freed: bool = false,
};

pub const CurlMemory = struct {
    /// Every block since the start, by its address: a freed one keeps its
    /// pages, with no access, so that no later block gets its address.
    blocks: std.AutoHashMapUnmanaged(usize, Block) = .empty,
    lock: std.Io.Mutex = .init,
    live: usize = 0,
    /// How long curl's record of a transfer is, and how many there are.
    easy_len: usize = 0,
    live_easies: usize = 0,
    /// How many held curl's global state as the test began.
    holders: usize = 0,

    // The one that curl's functions, which take no context, belong to.
    var current: ?*CurlMemory = null;

    pub fn start(self: *CurlMemory) !void {
        std.debug.assert(current == null);
        self.* = .{};
        while (curl_backend.globalReferences() > 0) : (self.holders += 1) network.globalCleanup();
        current = self;
        if (curl_global_init_mem(CURL_GLOBAL_DEFAULT, malloc, free, realloc, strdup, calloc) != 0) return error.CurlGlobalInitFailed;
        // A handle's address is its record's.
        const easy = curl_easy_init() orelse return error.OutOfMemory;
        const record = self.blocks.get(@intFromPtr(easy)) orelse return error.CurlHasOtherMemory;
        self.easy_len = record.len;
        self.live_easies = 1;
        curl_easy_cleanup(easy);
    }

    /// The test has ended every transfer: curl gives back what it still has,
    /// and the pages go. How many blocks curl never gave back.
    pub fn end(self: *CurlMemory) usize {
        curl_global_cleanup();
        current = null;
        for (0..self.holders) |_| network.globalInit() catch {};
        var it = self.blocks.iterator();
        while (it.next()) |entry| posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(entry.key_ptr.*))[0..entry.value_ptr.mapped]);
        self.blocks.deinit(std.heap.page_allocator);
        return self.live;
    }

    /// Blocks shorter than a page that curl has now: its records, and not
    /// the buffers that a connection keeps to use again.
    pub fn liveSmallBlocks(self: *CurlMemory) usize {
        self.take();
        defer self.give();
        var n: usize = 0;
        var it = self.blocks.valueIterator();
        while (it.next()) |block| {
            if (!block.freed and block.len < 4096) n += 1;
        }
        return n;
    }

    /// Transfers that curl has a record of now - its own among them.
    pub fn liveTransfers(self: *CurlMemory) usize {
        self.take();
        defer self.give();
        return self.live_easies;
    }

    fn take(self: *CurlMemory) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    fn give(self: *CurlMemory) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    fn allocate(self: *CurlMemory, len: usize) ?[*]u8 {
        const mapped = std.mem.alignForward(usize, @max(len, 1), std.heap.pageSize());
        const pages = posix.mmap(null, mapped, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
        self.take();
        defer self.give();
        self.blocks.put(std.heap.page_allocator, @intFromPtr(pages.ptr), .{ .len = len, .mapped = mapped }) catch {
            posix.munmap(pages);
            return null;
        };
        self.live += 1;
        if (self.easy_len != 0 and len == self.easy_len) self.live_easies += 1;
        return pages.ptr;
    }

    fn release(self: *CurlMemory, address: usize) void {
        self.take();
        defer self.give();
        const block = self.blocks.getPtr(address) orelse std.debug.panic("curl frees 0x{x}, which it never got", .{address});
        if (block.freed) std.debug.panic("curl frees 0x{x} a second time", .{address});
        block.freed = true;
        self.live -= 1;
        if (self.easy_len != 0 and block.len == self.easy_len) self.live_easies -= 1;
        // The same pages, with no access and nothing in them.
        const gone: *align(std.heap.page_size_min) u8 = @ptrFromInt(address);
        _ = posix.mmap(@ptrCast(gone), block.mapped, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .FIXED = true }, -1, 0) catch
            std.debug.panic("0x{x} keeps its pages", .{address});
    }

    fn lenOf(self: *CurlMemory, address: usize) usize {
        self.take();
        defer self.give();
        return (self.blocks.get(address) orelse std.debug.panic("curl has no block at 0x{x}", .{address})).len;
    }

    fn malloc(size: usize) callconv(.c) ?*anyopaque {
        const block = current.?.allocate(size) orelse return null;
        // As libc's under the test launcher: a read before a write is seen.
        @memset(block[0..size], 0xaa);
        return block;
    }

    fn calloc(count: usize, size: usize) callconv(.c) ?*anyopaque {
        return current.?.allocate(std.math.mul(usize, count, size) catch return null);
    }

    fn free(block: ?*anyopaque) callconv(.c) void {
        current.?.release(@intFromPtr(block orelse return));
    }

    fn realloc(block: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
        const self = current.?;
        const old = block orelse return malloc(size);
        const new = self.allocate(size) orelse return null;
        const kept = @min(size, self.lenOf(@intFromPtr(old)));
        @memcpy(new[0..kept], @as([*]const u8, @ptrCast(old))[0..kept]);
        self.release(@intFromPtr(old));
        return new;
    }

    fn strdup(text: [*:0]const u8) callconv(.c) ?[*:0]u8 {
        const len = std.mem.len(text);
        const new = current.?.allocate(len + 1) orelse return null;
        @memcpy(new[0..len], text[0..len]);
        new[len] = 0;
        return @ptrCast(new);
    }
};
