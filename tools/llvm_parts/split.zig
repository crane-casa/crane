//! One file of LLVM's bitcode in several files that LLVM can compile apart from each
//! other (GitHub #1818). Nothing is split yet: each part is the whole file.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const Allocator = std.mem.Allocator;

pub const magic = "BC\xC0\xDE";

/// Record numbers of LLVM's bitcode (llvm/Bitcode/LLVMBitCodes.h).
pub const module_code = struct {
    pub const triple = 2;
    pub const data_layout = 3;
};

pub const Error = error{ Malformed, UnknownLinkage, TooManyParts, NameTaken } || Allocator.Error;

pub const Counts = struct {
    functions: usize = 0,
    variables: usize = 0,
    /// Constants without a name: every part has its own.
    copied: usize = 0,
    made_visible: usize = 0,
    aliases: usize = 0,
    renamed: usize = 0,
};

/// The bytes of each part.
pub const Parts = struct { texts: [][]const u8, counts: Counts };

/// Splits `text` into `parts` parts, all at once.
pub fn split(arena: Allocator, text: []const u8, parts: u32) Error!Parts {
    const texts = try arena.alloc([]const u8, parts);
    @memset(texts, text);
    return .{ .texts = texts, .counts = .{} };
}

/// One file, and each of its parts in turn.
pub const Splitter = struct {
    text: []const u8,
    out: bitstream.Writer,
    counts: Counts = .{},

    /// `text`: the file and `bitstream.padding` zeros after it.
    pub fn init(arena: Allocator, text: []const u8, parts: u32) Error!Splitter {
        _ = parts;
        return .{ .text = text[0 .. text.len - bitstream.padding], .out = .{ .gpa = arena } };
    }

    /// The bytes of part `number`.
    pub fn part(self: *Splitter, number: u32) Error![]const u8 {
        _ = number;
        return self.text;
    }
};

/// A file for the same machine as `text` with nothing in it.
pub fn nothing(arena: Allocator, text: []const u8) Error![]const u8 {
    return arena.dupe(u8, text);
}
