//! The two tags of a night, the program's and the library's (GitHub #2207).
//!
//! GitHub makes the tag of a release with the release where there is none, and refuses it to
//! a token without the "workflow" scope when the files under .github/workflows of the
//! tagged commit are not those of main's newest one. The nightly's token has no such scope,
//! and gets none. A night's build takes an hour or more, and main goes on meanwhile; and a
//! nightly may be made from an older commit that has passed every check (`proven`).
//!
//! So the tags are made when the night begins (`begin`), where main's workflows are most
//! often still those of the commit. What GitHub refuses there is wanted from somebody who may:
//! it stands in a file of the release's directory, a tag and its commit in a line, and whoever
//! moves `proven` pushes it with git (tools/lander/, `night_tags` of its settings). A
//! release is made from the tag that is there, and that nobody has to be asked for
//! (`gh release create --verify-tag`). A night that fails before its files are finished takes
//! its tags away again (`takeBack`). When only the tags are missing in the end, the files stay,
//! and `crane_release publish <tag>` publishes them once the tags are there.
//!
//! std only: what GitHub has and does is behind `World`, and tests/release/night_tags_test.zig
//! has one of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const World = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// The commit that a tag of the repository names, or null.
        commitOf: *const fn (ctx: *anyopaque, tag: []const u8) anyerror!?[]const u8,
        /// Whether a release has this tag.
        isPublished: *const fn (ctx: *anyopaque, tag: []const u8) anyerror!bool,
        /// False when it was refused.
        make: *const fn (ctx: *anyopaque, tag: []const u8, commit: []const u8) anyerror!bool,
        take: *const fn (ctx: *anyopaque, tag: []const u8) anyerror!void,
    };
};

/// Makes the tags of a night at `commit`. Answers those that somebody else has to make.
pub fn begin(a: Allocator, w: World, tags: []const []const u8, commit: []const u8) ![]const []const u8 {
    for (tags) |tag| {
        const at = (try w.vtable.commitOf(w.ctx, tag)) orelse continue;
        // Of another run of this night, which nobody has got anything from.
        if (!std.mem.eql(u8, at, commit) and !try w.vtable.isPublished(w.ctx, tag)) try w.vtable.take(w.ctx, tag);
    }
    return missing(a, w, tags, commit);
}

/// The tags that are not there, and that GitHub refuses still.
pub fn missing(a: Allocator, w: World, tags: []const []const u8, commit: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (tags) |tag| {
        if (try w.vtable.commitOf(w.ctx, tag)) |at| {
            // A published one stays where it is, and gets this run's files.
            if (std.mem.eql(u8, at, commit) or try w.vtable.isPublished(w.ctx, tag)) continue;
            return error.TagOfAnotherCommit;
        }
        if (!try w.vtable.make(w.ctx, tag, commit)) try out.append(a, tag);
    }
    return out.items;
}

/// Takes away the tags that no release has.
pub fn takeBack(w: World, tags: []const []const u8) !void {
    for (tags) |tag| {
        if (try w.vtable.commitOf(w.ctx, tag) == null or try w.vtable.isPublished(w.ctx, tag)) continue;
        try w.vtable.take(w.ctx, tag);
    }
}

/// A line for each tag that is wanted, "<tag> <commit>".
pub fn wantedText(a: Allocator, tags: []const []const u8, commit: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (tags) |tag| try out.print(a, "{s} {s}\n", .{ tag, commit });
    return out.items;
}

/// What makes the tags, for somebody whose key may.
pub fn pushCommand(a: Allocator, tags: []const []const u8, commit: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "git push origin");
    for (tags) |tag| try out.print(a, " {s}:refs/tags/{s}", .{ commit, tag });
    return out.items;
}

/// The whole name of the commit that begins with `short`, where `notes` has it.
pub fn commitIn(notes: []const u8, short: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.mem.findPos(u8, notes, from, short)) |at| : (from = at + 1) {
        if (at + 40 > notes.len) return null;
        const name = notes[at..][0..40];
        for (name) |c| {
            if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) break;
        } else return name;
    }
    return null;
}

pub const Sum = struct { hex: []const u8, file: []const u8 };

/// The lines of a SHA256SUMS.txt.
pub fn sumsOf(a: Allocator, text: []const u8) ![]const Sum {
    var out: std.ArrayList(Sum) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const cut = std.mem.find(u8, line, "  ") orelse return error.BadSums;
        try out.append(a, .{ .hex = line[0..cut], .file = line[cut + 2 ..] });
    }
    return out.items;
}
