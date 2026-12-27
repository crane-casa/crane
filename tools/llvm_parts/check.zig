//! Whether the parts of a file of LLVM's bitcode are that file (GitHub #1818). Nothing is
//! compared yet.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Fault = struct {
    part: usize,
    what: []const u8,
    /// The value number, or the number of the body, that it is about.
    at: usize = 0,
};

/// The first fault of `parts` as the parts of `file`; null when they are that.
pub fn check(gpa: Allocator, file: []const u8, parts: []const []const u8) !?Fault {
    _ = .{ gpa, file, parts };
    return null;
}

/// The parts of `file` one after the other.
pub const Checker = struct {
    pub fn init(gpa: Allocator, file: []const u8) Checker {
        _ = .{ gpa, file };
        return .{};
    }

    pub fn deinit(self: *Checker) void {
        _ = self;
    }

    pub fn next(self: *Checker, part: []const u8) !?Fault {
        _ = .{ self, part };
        return null;
    }

    pub fn end(self: *const Checker) ?Fault {
        _ = self;
        return null;
    }
};
