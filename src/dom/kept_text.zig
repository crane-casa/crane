//! A text an object keeps for itself: in the object while it is short, in a block of its own when it is longer (GitHub #650).
//!
//! `new KeyboardEvent('keydown', { key: 'a', code: 'KeyA' })` copied its two texts into two blocks, freed with the event: the
//! dearest part of an event that is made for one listener and dropped. No name of a key or of a code is longer than the room
//! here, nor is what one key types or the name of nearly any kind of input. An object whose texts are all short has nothing
//! to give back when it ends (`isInPlace`; runtime.VTable.ends_plainly). Blink and WebKit keep a counted StringImpl for each
//! (KeyboardEvent's key and code), Gecko an nsString, whose characters are in place only where the string is on the stack.

const std = @import("std");

/// 24 bytes, all zero for the empty text.
pub const KeptText = struct {
    /// The text, or the address and the length of its block.
    room: [most]u8 = @splat(0),
    /// How long the text here is; `in_block` for a longer one.
    len: u8 = 0,

    /// The longest text that needs no block.
    pub const most = 23;
    const in_block = 0xFF;
    const word = @sizeOf(usize);

    /// Keep a copy of `text` in place of the one it has. On an error the one it has stays.
    pub fn set(self: *KeptText, allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}!void {
        var next: KeptText = .{};
        if (text.len <= most) {
            @memcpy(next.room[0..text.len], text);
            next.len = @intCast(text.len);
        } else {
            const copy = try allocator.dupe(u8, text);
            next.room[0..word].* = @bitCast(@intFromPtr(copy.ptr));
            next.room[word..][0..word].* = @bitCast(copy.len);
            next.len = in_block;
        }
        self.deinit(allocator);
        self.* = next;
    }

    /// BORROWED: valid until it is set again, or its object goes.
    pub fn slice(self: *const KeptText) []const u8 {
        if (self.len != in_block) return self.room[0..self.len];
        const address: usize = @bitCast(self.room[0..word].*);
        const len: usize = @bitCast(self.room[word..][0..word].*);
        return @as([*]const u8, @ptrFromInt(address))[0..len];
    }

    /// Whether there is no block to give back.
    pub fn isInPlace(self: *const KeptText) bool {
        return self.len != in_block;
    }

    /// Its block goes, and it is the empty text.
    pub fn deinit(self: *KeptText, allocator: std.mem.Allocator) void {
        if (self.len == in_block) allocator.free(self.slice());
        self.* = .{};
    }
};

// Tests: tests/dom/node650_kept_text_test.zig.
