//! The sources of the browsers that Crane's comments name, for the programs that compare Crane with them: tools/lint_foreign_comments.zig and
//! tools/near_functions.zig (GitHub #2220). They fetch them into a directory of their own and delete it when they are done; nobody opens a file
//! of theirs with them. (`foreign_source` shows one file, if its licence lets Crane follow it.) No others are added without "main"'s word.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const foreign_source = @import("foreign_source.zig");

pub const Tree = struct {
    repository: []const u8,
    /// The directories that are looked at; none: all.
    parts: []const []const u8,
    /// Who has code of whom: of what two of one family have in common nothing follows.
    family: Family,

    /// Its directory in `work`.
    pub fn place(self: *const Tree, arena: Allocator, work: []const u8) ![]const u8 {
        return std.fs.path.join(arena, &.{ work, std.fs.path.basename(self.repository) });
    }
};

pub const Family = enum { webkit_and_blink, gecko, servo };

/// The projects of which Crane's comments name files that it may not open, and of those what the comments name.
pub const all = [_]Tree{
    .{ .repository = "chromium/chromium", .family = .webkit_and_blink, .parts = &.{ "third_party/blink/renderer", "content/browser", "ui/accessibility", "ui/gfx", "ui/events", "net", "services/network" } },
    .{ .repository = "WebKit/WebKit", .family = .webkit_and_blink, .parts = &.{ "Source/JavaScriptCore", "Source/WTF", "Source/WebCore", "Source/WebDriver", "Source/WebKit" } },
    .{ .repository = "mozilla-firefox/firefox", .family = .gecko, .parts = &.{ "accessible", "docshell", "dom", "editor", "gfx", "image", "intl", "js/src", "layout", "netwerk", "parser", "remote", "toolkit/components", "widget", "xpcom" } },
    .{ .repository = "servo/servo", .family = .servo, .parts = &.{"components"} },
    .{ .repository = "servo/stylo", .family = .servo, .parts = &.{} },
};

/// Fetches the newest of `tree` into `work`. The commit.
pub fn fetch(arena: Allocator, io: Io, tree: *const Tree, work: []const u8) ![]const u8 {
    const place = try tree.place(arena, work);
    _ = try run(arena, io, &.{ "git", "clone", "-q", "--depth", "1", "--filter=blob:none", "--sparse", "--no-checkout", try std.fmt.allocPrint(arena, "https://github.com/{s}", .{tree.repository}), place });
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.appendSlice(arena, &.{ "git", "-C", place, "sparse-checkout" });
    try parts.appendSlice(arena, if (tree.parts.len == 0) &.{"disable"} else &.{ "set", "--cone" });
    try parts.appendSlice(arena, tree.parts);
    _ = try run(arena, io, parts.items);
    _ = try run(arena, io, &.{ "git", "-C", place, "checkout", "-q" });
    return std.mem.trim(u8, try run(arena, io, &.{ "git", "-C", place, "rev-parse", "HEAD" }), "\n");
}

/// What the program `argv` says.
pub fn run(arena: Allocator, io: Io, argv: []const []const u8) ![]const u8 {
    const r = try std.process.run(arena, io, .{ .argv = argv });
    if (r.term.success()) return r.stdout;
    std.debug.print("{s} {s}: {s}\n", .{ argv[0], argv[1], r.stderr[0..@min(400, r.stderr.len)] });
    return error.CommandFailed;
}

const programs = [_][]const u8{ ".cc", ".cpp", ".cxx", ".c", ".h", ".hh", ".hpp", ".mm", ".m", ".rs", ".js", ".mjs", ".ts", ".tq", ".idl", ".webidl", ".inc" };

/// Calls `what.file(path, text)` for each program of `tree` in `work`.
pub fn eachProgram(gpa: Allocator, io: Io, tree: *const Tree, work: []const u8, what: anytype) !void {
    const place = try tree.place(gpa, work);
    defer gpa.free(place);
    var dir = try Io.Dir.cwd().openDir(io, place, .{ .iterate = true });
    defer dir.close(io);
    try eachFile(gpa, io, dir, most_of_a_program, &programs, what);
}

/// (None that somebody has written is as large.)
pub const most_of_a_program = 4 << 20;

/// Calls `what.file(path, text)` for each file of `dir` whose name ends as one of `ends` and that has no more than `most` bytes.
pub fn eachFile(gpa: Allocator, io: Io, dir: Io.Dir, comptime most: usize, ends: []const []const u8, what: anytype) !void {
    var walker = try dir.walkSelectively(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind == .directory and !std.mem.eql(u8, entry.basename, ".git")) try walker.enter(io, entry);
        if (entry.kind != .file) continue;
        for (ends) |end| {
            if (std.mem.endsWith(u8, entry.path, end)) break;
        } else continue;
        const text = dir.readFileAlloc(io, entry.path, gpa, .limited(most)) catch |err| switch (err) {
            error.StreamTooLong => continue,
            else => return err,
        };
        defer gpa.free(text);
        try what.file(entry.path, text);
    }
}

/// Whether MIT can carry the licence that `text`, a file of `repository`, has at its head.
pub fn isOpen(gpa: Allocator, repository: []const u8, text: []const u8) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    return try foreign_source.verdictOf(arena_state.allocator(), repository, text) == .open;
}
