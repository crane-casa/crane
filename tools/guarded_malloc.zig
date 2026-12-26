//! guarded_malloc: malloc and its like for a program of ours that looks for faults (tools/damaged_pictures.zig), in the C library's place. Each block ends where
//! the next page may not be touched, so that whoever reads or writes behind its end is ended there and then; and it is given back to the system when it is
//! freed, so that whoever goes on using it is too. What the program that ships has instead goes on with what stands there.
//!
//! A block begins at a multiple of 16, as C promises, so up to 15 bytes lie between its end and the page: they, and some before it, have a pattern that is looked
//! at when the block is freed. A new block is full of another byte, not of zeros, which is what memory looks like that somebody had before; `guarded_fill` says
//! of which.
//!
//! It is slow: three calls of the system for a block. A process may have some 65,000 mappings, so of more than `most_guarded` blocks at once the rest stand
//! side by side, with the patterns around them alone.
//!
//! For Linux: on another system it stands in nobody's place, and the program that asks for it says so.

const std = @import("std");
const posix = std.posix;

comptime {
    if (@import("builtin").os.tag == .linux) {
        @export(&malloc, .{ .name = "malloc" });
        @export(&calloc, .{ .name = "calloc" });
        @export(&realloc, .{ .name = "realloc" });
        @export(&free, .{ .name = "free" });
        @export(&posix_memalign, .{ .name = "posix_memalign" });
        @export(&aligned_alloc, .{ .name = "aligned_alloc" });
        @export(&aligned_alloc, .{ .name = "memalign" });
        @export(&malloc_usable_size, .{ .name = "malloc_usable_size" });
        @export(&guarded_fill, .{ .name = "guarded_fill" });
        @export(&guarded_exact, .{ .name = "guarded_exact" });
    }
}

/// Stands in a page of its own before the block.
const Header = extern struct {
    magic: u64,
    /// The whole mapping, and the block in it.
    mapping: usize,
    pages: usize,
    len: usize,

    const known: u64 = 0x6775_6172_6465_6421;
};

const around: u8 = 0xA5;
/// How many bytes before a block have the pattern.
const before = 64;

fn round(len: usize, to: usize) usize {
    return std.mem.alignForward(usize, len, to);
}

const most_guarded = 20_000;

// process-wide: how many blocks have a mapping of their own, what a new one is full of, and the memory that the others are cut from: malloc's, which has nobody
// else to keep it.
var guarded: std.atomic.Value(usize) = .init(0);
var fresh: std.atomic.Value(u8) = .init(0x5A);
var plain_from: std.atomic.Value(usize) = .init(0);
var plain_left: std.atomic.Value(usize) = .init(0);

/// A block among others. (By one thread at a time: a worker has one that asks for so many.)
fn allocatePlain(len: usize, alignment: usize, zeroed: bool) ?[*]u8 {
    const room = round(len + before + @sizeOf(Header) + alignment, 64);
    if (plain_left.load(.monotonic) < room) {
        const size = @max(room, 64 << 20);
        const mapping = posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
        plain_from.store(@intFromPtr(mapping.ptr), .monotonic);
        plain_left.store(size, .monotonic);
    }
    const at = plain_from.fetchAdd(room, .monotonic);
    _ = plain_left.fetchSub(room, .monotonic);
    const header: *Header = @ptrFromInt(round(at, @alignOf(Header)));
    const block = round(@intFromPtr(header) + @sizeOf(Header) + before, alignment);
    header.* = .{ .magic = Header.known, .mapping = at, .pages = 0, .len = len };
    const start: [*]u8 = @ptrFromInt(block);
    @memset((start - before)[0..before], around);
    @as(*align(1) usize, @ptrCast(start - before)).* = @intFromPtr(header);
    @memset(start[0..@min(len, 1 << 20)], if (zeroed) 0 else fresh.load(.monotonic));
    return start;
}

fn allocate(len: usize, alignment: usize, zeroed: bool) ?[*]u8 {
    const page = std.heap.pageSize();
    if (len > 1 << 40 or alignment > page) return null;
    if (guarded.load(.monotonic) >= most_guarded and len < 1 << 20) return allocatePlain(len, alignment, zeroed);
    const pages = round(len + before, page) + 2 * page;
    const mapping = posix.mmap(null, pages, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
    const guard = mapping[pages - page ..];
    if (std.os.linux.errno(std.os.linux.mprotect(guard.ptr, page, .{})) != .SUCCESS) {
        posix.munmap(mapping);
        return null;
    }
    _ = guarded.fetchAdd(1, .monotonic);
    const block = std.mem.alignBackward(usize, @intFromPtr(guard.ptr) - len, alignment);
    const header: *Header = @ptrCast(mapping.ptr);
    header.* = .{ .magic = Header.known, .mapping = @intFromPtr(mapping.ptr), .pages = pages, .len = len };
    // Where the block's own header is: the page before it, by a pointer that stands before the pattern.
    const start: [*]u8 = @ptrFromInt(block);
    @memset((start - before)[0..before], around);
    @as(*align(1) usize, @ptrCast(start - before)).* = @intFromPtr(header);
    const slack = @intFromPtr(guard.ptr) - block - len;
    @memset(start[len..][0..slack], around);
    if (!zeroed) @memset(start[0..@min(len, 1 << 20)], fresh.load(.monotonic));
    return start;
}

fn headerOf(block: [*]u8) *Header {
    const header: *Header = @ptrFromInt(@as(*align(1) usize, @ptrCast(block - before)).*);
    if (header.magic != Header.known) fail("a block that is none is freed, or what stands before one was written to\n");
    return header;
}

fn fail(comptime words: []const u8) noreturn {
    _ = std.os.linux.write(2, "guarded_malloc panic: " ++ words, words.len + 22);
    @trap();
}

fn release(block: [*]u8) void {
    const header = headerOf(block);
    const page = std.heap.pageSize();
    for ((block - before)[@sizeOf(usize)..before]) |byte| if (byte != around) fail("something was written before a block\n");
    // (One among others stays: what a turn leaves of them is little, and a worker's turns end.)
    if (header.pages == 0) {
        header.magic = 0;
        return;
    }
    _ = guarded.fetchSub(1, .monotonic);
    const end = header.mapping + header.pages - page;
    for (block[header.len..][0 .. end - @intFromPtr(block) - header.len]) |byte| if (byte != around) fail("something was written behind a block\n");
    posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(header.mapping))[0..header.pages]);
}

fn malloc(len: usize) callconv(.c) ?*anyopaque {
    return allocate(len, 16, false);
}

fn calloc(count: usize, len: usize) callconv(.c) ?*anyopaque {
    return allocate(std.math.mul(usize, count, len) catch return null, 16, true);
}

fn realloc(old: ?*anyopaque, len: usize) callconv(.c) ?*anyopaque {
    const block = allocate(len, 16, false) orelse return null;
    const from: [*]u8 = @ptrCast(old orelse return block);
    const kept = @min(len, headerOf(from).len);
    @memcpy(block[0..kept], from[0..kept]);
    release(from);
    return block;
}

fn free(block: ?*anyopaque) callconv(.c) void {
    release(@ptrCast(block orelse return));
}

fn posix_memalign(out: *?*anyopaque, alignment: usize, len: usize) callconv(.c) c_int {
    out.* = allocate(len, @max(alignment, 16), false) orelse return @backingInt(std.os.linux.E.NOMEM);
    return 0;
}

fn aligned_alloc(alignment: usize, len: usize) callconv(.c) ?*anyopaque {
    return allocate(len, @max(alignment, 16), false);
}

fn malloc_usable_size(block: ?*anyopaque) callconv(.c) usize {
    return headerOf(@ptrCast(block orelse return 0)).len;
}

/// New blocks are full of `byte` from here on.
fn guarded_fill(byte: u8) callconv(.c) void {
    fresh.store(byte, .monotonic);
}

/// `len` bytes that end at the page itself, wherever they begin: for what a program is given to read.
fn guarded_exact(len: usize) callconv(.c) ?*anyopaque {
    return allocate(len, 1, false);
}
