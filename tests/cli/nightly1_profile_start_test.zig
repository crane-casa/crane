//! What `crane` says when it cannot start on its profile directory
//! (`--user-data-dir`): a client that starts the program - Playwright, Puppeteer -
//! shows its user these words. A profile of a newer Crane's form is one of the two
//! reasons (GitHub #1699), another Crane on the directory the second, and a
//! directory that nobody can write the third.

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const cli = crane.browser_cli;

const Directory = struct {
    tmp: testing.TmpDir,
    path: []u8,
    option: []u8,

    fn init() !Directory {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const path = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        errdefer testing.allocator.free(path);
        return .{ .tmp = tmp, .path = path, .option = try std.fmt.allocPrint(testing.allocator, "--user-data-dir={s}", .{path}) };
    }

    fn deinit(self: *Directory) void {
        testing.allocator.free(self.option);
        testing.allocator.free(self.path);
        self.tmp.cleanup();
    }

    /// A dump on the directory: it fails, prints nothing, and says each of `words`.
    fn expectRefused(self: *const Directory, words: []const []const u8) !void {
        for ([_][]const []const u8{ &.{}, &.{"--renderer-process-limit=1"} }) |more| {
            var args: std.ArrayListUnmanaged([]const u8) = .empty;
            defer args.deinit(testing.allocator);
            try args.appendSlice(testing.allocator, &.{ "--dump-dom", self.option });
            try args.appendSlice(testing.allocator, more);
            try args.append(testing.allocator, "data:text/html,opened");
            var bad: []const u8 = "";
            const options = try cli.parse(args.items, &bad);
            var out: std.Io.Writer.Allocating = .init(testing.allocator);
            defer out.deinit();
            var err: std.Io.Writer.Allocating = .init(testing.allocator);
            defer err.deinit();
            try testing.expectEqual(@as(u8, 1), try cli.runDump(testing.allocator, "crane", options, &out.writer, &err.writer));
            errdefer std.debug.print("said: {s}\n", .{err.written()});
            try testing.expectEqualStrings("", out.written());
            try testing.expect(std.mem.startsWith(u8, err.written(), "crane: "));
            try testing.expectEqual(@as(usize, 1), std.mem.count(u8, err.written(), "\n"));
            try testing.expect(std.mem.indexOf(u8, err.written(), self.path) != null);
            for (words) |word| try testing.expect(std.mem.indexOf(u8, err.written(), word) != null);
        }
    }
};

test "a profile of a newer Crane's form: which Crane used it, that nothing was changed, and the way out" {
    var directory = try Directory.init();
    defer directory.deinit();
    try directory.tmp.dir.createDirPath(testing.io, "profile");
    try directory.tmp.dir.writeFile(testing.io, .{ .sub_path = "profile/CRANE_VERSION", .data = "2\n9.8.7\n" });
    try directory.expectRefused(&.{ "9.8.7", "Nothing in it was changed", "a directory of its own", "--user-data-dir=" });
    // One that does not say which.
    try directory.tmp.dir.writeFile(testing.io, .{ .sub_path = "profile/CRANE_VERSION", .data = "2" });
    try directory.expectRefused(&.{ "a newer Crane", "Nothing in it was changed" });
}

test "a profile that another Crane has open: that it is, and the way out" {
    var directory = try Directory.init();
    defer directory.deinit();
    var bad: []const u8 = "";
    const options = try cli.parse(&.{ "--dump-dom", directory.option, "data:text/html,held" }, &bad);
    const held = (try cli.defaultProfile(testing.allocator, options)) orelse return error.NoProfile;
    defer held.release();
    try directory.expectRefused(&.{ "another Crane", "--user-data-dir=", chromes });
}

/// Puppeteer looks for these words of Chrome's in what a browser that ended has said, and tells its user then that the browser is already running for the
/// directory, or that it cannot write there (packages/puppeteer-core/src/node/BrowserLauncher.ts at 26.3.0; GitHub #1563).
const chromes = "Failed to create a ProcessSingleton for your profile directory";

test "a profile directory that cannot be written: that it is, and the way out" {
    var directory = try Directory.init();
    defer directory.deinit();
    // A file has its name.
    try directory.tmp.dir.writeFile(testing.io, .{ .sub_path = "profile", .data = "" });
    try directory.expectRefused(&.{ "cannot write to the profile directory", "--user-data-dir=", chromes });
}
