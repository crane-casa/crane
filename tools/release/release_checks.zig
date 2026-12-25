//! What a release's steps ask of a host (tools/release/steps.zig `Work.hosts`
//! and `Work.check`; GitHub #1506): shell scripts, for this host or another one
//! over ssh, and what their answers mean.
//!
//! std only. tools/release/main.zig runs them.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn problems(a: Allocator, out: []const u8, wanted: []const []const u8) ![]const []const u8 {
    _ = .{ a, out, wanted };
    return &.{};
}

/// An archive as GitHub has it: its target, and the sum of its tarball.
pub const Archive = struct { target: []const u8, sum: []const u8 };

pub fn engineScript(a: Allocator, engine: []const u8, archives: []const Archive) ![]const u8 {
    _ = .{ a, engine, archives };
    return "";
}

pub fn publishedArchives(a: Allocator, engine: []const u8, target_names: []const []const u8, listed: []const u8) ![]const Archive {
    _ = .{ a, engine, target_names, listed };
    return &.{};
}

pub const Version = struct {
    /// "9.8.7"
    version: []const u8,
    /// The first nine digits of its commit.
    short: []const u8,
    /// The release before it.
    previous: ?[]const u8,
};

pub const Linux = enum { container, home };

pub fn linuxScript(a: Allocator, where: Linux, v: Version) ![]const u8 {
    _ = .{ a, where, v };
    return "";
}

pub fn macScript(a: Allocator, v: Version) ![]const u8 {
    _ = .{ a, v };
    return "";
}

pub fn linuxAnswers(v: Version) []const []const u8 {
    _ = v;
    return &.{"install"};
}

pub const mac_answers = [_][]const u8{"install"};
