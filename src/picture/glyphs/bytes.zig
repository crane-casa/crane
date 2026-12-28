//! Numbers of a font file, each read where it is or not at all: a font is a stranger's, and what is wrong with one is `BadFont`, never the end of the process.

const std = @import("std");

pub const Error = error{BadFont};

pub fn from(data: []const u8, at: usize) Error![]const u8 {
    return if (at > data.len) error.BadFont else data[at..];
}

pub fn some(data: []const u8, at: usize, len: usize) Error![]const u8 {
    const rest = try from(data, at);
    return if (len > rest.len) error.BadFont else rest[0..len];
}

fn int(comptime T: type, data: []const u8, at: usize) Error!T {
    const size = @divExact(@bitSizeOf(T), 8);
    return std.mem.readInt(T, (try some(data, at, size))[0..size], .big);
}

pub fn u8At(data: []const u8, at: usize) Error!u8 {
    return int(u8, data, at);
}

pub fn u16At(data: []const u8, at: usize) Error!u16 {
    return int(u16, data, at);
}

pub fn i16At(data: []const u8, at: usize) Error!i16 {
    return int(i16, data, at);
}

pub fn u24At(data: []const u8, at: usize) Error!u24 {
    return int(u24, data, at);
}

pub fn u32At(data: []const u8, at: usize) Error!u32 {
    return int(u32, data, at);
}

pub fn i32At(data: []const u8, at: usize) Error!i32 {
    return int(i32, data, at);
}

/// A number of 2.14 bits, -2 to 2.
pub fn f2dot14At(data: []const u8, at: usize) Error!f32 {
    return @as(f32, @floatFromInt(try i16At(data, at))) / 16384;
}

/// One of 16.16.
pub fn fixedAt(data: []const u8, at: usize) Error!f32 {
    return @floatCast(@as(f64, @floatFromInt(try i32At(data, at))) / 65536);
}

/// Reads on from a place.
pub const Cursor = struct {
    data: []const u8,
    at: usize = 0,

    pub fn next(self: *Cursor, comptime T: type) Error!T {
        const value = try int(T, self.data, self.at);
        self.at += @divExact(@bitSizeOf(T), 8);
        return value;
    }

    pub fn skip(self: *Cursor, len: usize) Error!void {
        _ = try some(self.data, self.at, len);
        self.at += len;
    }

    pub fn take(self: *Cursor, len: usize) Error![]const u8 {
        const bytes = try some(self.data, self.at, len);
        self.at += len;
        return bytes;
    }
};
