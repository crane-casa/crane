//! The files of a site (File System; GitHub #273), as a page's handles ask for them: in memory, and in a profile's folder, where the next
//! Browser finds them again. Each test runs both ways.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const storage = @import("storage");
const FileStore = storage.FileStore;

const site = "https://a.example";
const other = "https://b.example";

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

/// A Browser's files, with a profile's folder or without one.
const Desk = struct {
    tmp: testing.TmpDir,
    profile: ?[]u8,
    browser: *platform.BrowserPlatform,
    sequence: storage.StorageSequence,
    files: FileStore,

    /// `self` stays where it is until `end`.
    fn start(self: *Desk, with_profile: bool) !void {
        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        self.profile = null;
        if (with_profile) {
            const base = try self.tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
            defer testing.allocator.free(base);
            self.profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        }
        try self.begin();
    }

    fn begin(self: *Desk) !void {
        self.browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = if (self.profile) |path| .from(path) else null }, .{ .context = null, .post = ignoreEvent });
        self.sequence = .init(testing.allocator);
        self.files = .init(testing.allocator);
        if (self.profile) |path| {
            try self.sequence.start();
            try self.files.attachProfile(self.browser, &self.sequence, path);
            self.sequence.barrier();
        }
    }

    fn over(self: *Desk) void {
        self.sequence.deinit();
        self.files.deinit();
        platform.destroyBrowserPlatform(self.browser);
    }

    /// The Browser ends, and another one starts on its profile.
    fn again(self: *Desk) !void {
        self.over();
        try self.begin();
    }

    fn end(self: *Desk) void {
        self.over();
        if (self.profile) |path| testing.allocator.free(path);
        self.tmp.cleanup();
    }

    fn make(self: *Desk, path: []const []const u8, name: []const u8, kind: storage.files.store.Kind) !void {
        return self.files.getChild(self.browser, site, path, name, kind, true);
    }

    /// The file `path`, made if need be, has `text` from now on.
    fn write(self: *Desk, path: []const []const u8, text: []const u8) !void {
        try self.make(path[0 .. path.len - 1], path[path.len - 1], .file);
        const stream = try self.files.openStream(self.browser, site, path, false, null);
        try self.files.write(stream.open, 0, text);
        try self.files.closeStream(self.browser, stream.open);
    }

    fn expect(self: *Desk, path: []const []const u8, text: []const u8) !void {
        const state = try self.files.stateOf(self.browser, site, path);
        try testing.expectEqual(text.len, state.size);
        var buffer: [256]u8 = undefined;
        const got = try self.files.read(self.browser, site, path, state.content, state.change, 0, &buffer);
        try testing.expectEqualStrings(text, buffer[0..got]);
    }

    fn expectNames(self: *Desk, path: []const []const u8, names: []const []const u8) !void {
        const got = try self.files.children(self.browser, testing.allocator, site, path, null, 100);
        defer freeChildren(got);
        try testing.expectEqual(names.len, got.len);
        for (names, got) |name, child| try testing.expectEqualStrings(name, child.name);
    }

    /// How many contents the profile's folder has.
    fn contentsOnDisk(self: *Desk) !usize {
        const folder = try std.fs.path.join(testing.allocator, &.{ self.profile.?, "files" });
        defer testing.allocator.free(folder);
        const entries = try platform.listDirectory(testing.allocator, .from(folder));
        defer {
            for (entries) |entry| testing.allocator.free(entry.name.slice());
            testing.allocator.free(entries);
        }
        return entries.len;
    }

    fn usage(self: *Desk) !u64 {
        return self.files.usage(self.browser, site);
    }
};

fn freeChildren(children: []storage.files.store.Child) void {
    for (children) |child| testing.allocator.free(child.name);
    testing.allocator.free(children);
}

/// `steps` without a profile's folder, and with one.
fn bothWays(steps: *const fn (desk: *Desk) anyerror!void) !void {
    for ([_]bool{ false, true }) |with_profile| {
        var desk: Desk = undefined;
        try desk.start(with_profile);
        defer desk.end();
        steps(&desk) catch |err| {
            std.debug.print("{s} a profile's folder\n", .{if (with_profile) "with" else "without"});
            return err;
        };
    }
}

test "a directory has the files and directories that are made in it, each of its own kind, and only for its site" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            // The root is there, and looking makes nothing.
            try desk.expectNames(&.{}, &.{});
            try testing.expectError(error.NotFound, files.getChild(desk.browser, site, &.{}, "a", .file, false));
            try testing.expectError(error.NotFound, files.getChild(desk.browser, site, &.{"none"}, "a", .file, true));
            try desk.make(&.{}, "b", .directory);
            try desk.make(&.{}, "a", .file);
            try desk.make(&.{}, "a", .file);
            try desk.make(&.{"b"}, "c", .directory);
            try desk.make(&.{ "b", "c" }, "a", .file);
            try testing.expectError(error.TypeMismatch, files.getChild(desk.browser, site, &.{}, "a", .directory, true));
            try testing.expectError(error.TypeMismatch, files.getChild(desk.browser, site, &.{}, "b", .file, false));
            try testing.expectError(error.NotFound, files.getChild(desk.browser, site, &.{"a"}, "x", .file, true));
            try desk.expectNames(&.{}, &.{ "a", "b" });
            try desk.expectNames(&.{"b"}, &.{"c"});
            try desk.expectNames(&.{ "b", "c" }, &.{"a"});
            try testing.expectError(error.NotFound, files.getChild(desk.browser, other, &.{}, "a", .file, false));
            // Its name is a part of another's, which has the same key otherwise.
            try testing.expectError(error.NotFound, files.getChild(desk.browser, site ++ ".org", &.{}, "a", .file, false));
        }
    }.steps);
}

test "a directory is gone through a few names at a time, and what comes and goes meanwhile does not come twice" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            for ([_][]const u8{ "d", "a", "c", "ab", "\xff\xfe" }) |name| try desk.make(&.{}, name, .file);
            const first = try desk.files.children(desk.browser, testing.allocator, site, &.{}, null, 2);
            defer freeChildren(first);
            try testing.expectEqualStrings("a", first[0].name);
            try testing.expectEqualStrings("ab", first[1].name);
            try desk.files.removeChild(desk.browser, site, &.{}, "ab", false, null);
            try desk.make(&.{}, "aa", .file);
            try desk.make(&.{}, "b", .directory);
            const rest = try desk.files.children(desk.browser, testing.allocator, site, &.{}, "ab", 100);
            defer freeChildren(rest);
            try testing.expectEqual(4, rest.len);
            try testing.expectEqualStrings("b", rest[0].name);
            try testing.expectEqual(.directory, rest[0].kind);
            try testing.expectEqualStrings("\xff\xfe", rest[3].name);
        }
    }.steps);
}

test "what is removed goes with all that is in it, if that is asked for, and not while a file of it is open" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try testing.expectError(error.NotFound, files.removeChild(desk.browser, site, &.{}, "a", true, null));
            try desk.write(&.{"a"}, "text");
            try desk.make(&.{}, "b", .directory);
            try desk.make(&.{"b"}, "c", .directory);
            try desk.write(&.{ "b", "c", "d" }, "deep");
            const of_three = try desk.usage();
            try testing.expectError(error.NotEmpty, files.removeChild(desk.browser, site, &.{}, "b", false, null));
            const stream = try files.openStream(desk.browser, site, &.{ "b", "c", "d" }, false, null);
            for ([_]bool{ true, false }) |recursive| try testing.expectError(error.Locked, files.removeChild(desk.browser, site, &.{}, "b", recursive, null));
            files.letGo(stream.open);
            try desk.expect(&.{ "b", "c", "d" }, "deep");
            try files.removeChild(desk.browser, site, &.{}, "b", true, null);
            try desk.expectNames(&.{}, &.{"a"});
            try testing.expect(try desk.usage() < of_three);
            // Made again, it is empty.
            try desk.make(&.{}, "b", .directory);
            try desk.expectNames(&.{"b"}, &.{});
            try files.removeChild(desk.browser, site, &.{}, "b", false, null);
            try files.removeChild(desk.browser, site, &.{}, "a", false, null);
            try testing.expectEqual(0, try desk.usage());
        }
    }.steps);
}

test "a stream's text is the file's when it is closed and not before, and nobody else's stream is in the way" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try testing.expectError(error.NotFound, files.openStream(desk.browser, site, &.{"a"}, false, null));
            try desk.write(&.{"a"}, "old text");
            const before = try files.stateOf(desk.browser, site, &.{"a"});
            const one = try files.openStream(desk.browser, site, &.{"a"}, true, null);
            try testing.expectEqual(8, one.size);
            const two = try files.openStream(desk.browser, site, &.{"a"}, false, null);
            try testing.expectEqual(0, two.size);
            try files.write(one.open, 4, "TEXT and more");
            try files.write(two.open, 3, "x");
            try desk.expect(&.{"a"}, "old text");
            try files.closeStream(desk.browser, one.open);
            try desk.expect(&.{"a"}, "old TEXT and more");
            // A File of the old one is no more.
            var buffer: [8]u8 = undefined;
            try testing.expectError(error.Changed, files.read(desk.browser, site, &.{"a"}, before.content, 0, 0, &buffer));
            // What nobody wrote is zeros.
            try files.closeStream(desk.browser, two.open);
            try desk.expect(&.{"a"}, "\x00\x00\x00x");
            try testing.expectError(error.NotFound, files.closeStream(desk.browser, two.open));
            try testing.expectError(error.NotFound, files.write(two.open, 0, "late"));
            // One that is let go has changed nothing.
            const three = try files.openStream(desk.browser, site, &.{"a"}, false, null);
            try files.write(three.open, 0, "never");
            files.letGo(three.open);
            try desk.expect(&.{"a"}, "\x00\x00\x00x");
            try files.removeChild(desk.browser, site, &.{}, "a", false, null);
            try testing.expectError(error.NotFound, files.stateOf(desk.browser, site, &.{"a"}));
            try testing.expectError(error.NotFound, files.read(desk.browser, site, &.{"a"}, before.content, 0, 0, &buffer));
        }
    }.steps);
}

test "what was cut off a stream's content is zeros when it grows again, over the ends of the blocks too" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try desk.make(&.{}, "a", .file);
            const stream = try files.openStream(desk.browser, site, &.{"a"}, false, null);
            const text = try testing.allocator.alloc(u8, 200_000);
            defer testing.allocator.free(text);
            @memset(text, 's');
            try files.write(stream.open, 0, text);
            try files.resize(stream.open, 70_000);
            try files.resize(stream.open, 150_000);
            try files.write(stream.open, 180_000, "!");
            try files.closeStream(desk.browser, stream.open);
            const state = try files.stateOf(desk.browser, site, &.{"a"});
            try testing.expectEqual(180_001, state.size);
            const back = try testing.allocator.alloc(u8, 200_000);
            defer testing.allocator.free(back);
            try testing.expectEqual(180_001, try files.read(desk.browser, site, &.{"a"}, state.content, 0, 0, back));
            try testing.expect(std.mem.allEqual(u8, back[0..70_000], 's'));
            try testing.expect(std.mem.allEqual(u8, back[70_000..180_000], 0));
            try testing.expectEqual('!', back[180_000]);
            try testing.expectEqual(2, try files.read(desk.browser, site, &.{"a"}, state.content, 0, 179_999, back));
            try testing.expectEqual(0, try files.read(desk.browser, site, &.{"a"}, state.content, 0, 180_001, back));
        }
    }.steps);
}

test "a site has what its files and their names take, and no more than it may" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try testing.expectEqual(0, try desk.usage());
            try desk.make(&.{}, "a", .file);
            const name = try desk.usage();
            try testing.expect(name > 0 and name < 200);
            try desk.write(&.{"a"}, "0123456789");
            try testing.expectEqual(name + 10, try desk.usage());
            try files.setQuota(site, name + 50);
            try testing.expectEqual(name + 50, files.quotaOf(site));
            const stream = try files.openStream(desk.browser, site, &.{"a"}, false, null);
            // The old text and the new one are both there until it is closed.
            try testing.expectError(error.QuotaExceeded, files.write(stream.open, 0, &@as([41]u8, @splat('x'))));
            try testing.expectError(error.QuotaExceeded, files.resize(stream.open, 1 << 40));
            try testing.expectError(error.QuotaExceeded, files.write(stream.open, 1 << 62, "x"));
            try files.write(stream.open, 0, &@as([40]u8, @splat('x')));
            try testing.expectError(error.QuotaExceeded, files.getChild(desk.browser, site, &.{}, "b", .file, true));
            try files.write(stream.open, 0, "y");
            try testing.expectEqual(name + 50, try desk.usage());
            try files.closeStream(desk.browser, stream.open);
            try testing.expectEqual(name + 40, try desk.usage());
            try files.getChild(desk.browser, other, &.{}, "b", .file, true);
            try files.setQuota(site, null);
            try testing.expect(files.quotaOf(site) > 1 << 29);
            try desk.make(&.{}, "b", .file);
        }
    }.steps);
}

test "a site's files are cleared whole, and who has one open writes nowhere" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try desk.write(&.{"a"}, "text");
            try desk.make(&.{}, "b", .directory);
            try desk.write(&.{ "b", "c" }, "text");
            try files.getChild(desk.browser, other, &.{}, "kept", .file, true);
            const stream = try files.openStream(desk.browser, site, &.{"a"}, true, null);
            const state = try files.stateOf(desk.browser, site, &.{"a"});
            files.clear(desk.browser, site);
            if (desk.profile != null) desk.sequence.barrier();
            try desk.expectNames(&.{}, &.{});
            try testing.expectEqual(0, try desk.usage());
            try testing.expectError(error.NotFound, files.write(stream.open, 0, "x"));
            var buffer: [8]u8 = undefined;
            try testing.expectError(error.NotFound, files.read(desk.browser, site, &.{"a"}, state.content, 0, 0, &buffer));
            try desk.write(&.{"a"}, "new");
            try testing.expectError(error.NotFound, files.closeStream(desk.browser, stream.open));
            try desk.expect(&.{"a"}, "new");
            try files.removeChild(desk.browser, site, &.{}, "a", false, null);
            try files.getChild(desk.browser, other, &.{}, "kept", .file, false);
        }
    }.steps);
}

test "what is moved is there and no more where it was, with all that is in it, and nothing that is open is moved or replaced" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try desk.write(&.{"a"}, "one");
            try desk.write(&.{"b"}, "two");
            for ([_][]const u8{ "d", "e" }) |name| try desk.make(&.{}, name, .directory);
            try desk.make(&.{"d"}, "in", .directory);
            try desk.write(&.{ "d", "in", "c" }, "deep");
            const usage = try desk.usage();
            try files.moveChild(desk.browser, site, &.{"a"}, &.{}, "a", null);
            try files.moveChild(desk.browser, site, &.{"a"}, &.{"e"}, "longer", null);
            try testing.expectEqual(usage + 5, try desk.usage());
            try desk.expect(&.{ "e", "longer" }, "one");
            try testing.expectError(error.NotFound, files.stateOf(desk.browser, site, &.{"a"}));
            // Onto a file, which is gone then.
            try files.moveChild(desk.browser, site, &.{ "e", "longer" }, &.{}, "b", null);
            try desk.expect(&.{"b"}, "one");
            try desk.expectNames(&.{"e"}, &.{});
            try testing.expect(try desk.usage() < usage);
            // A directory with what is in it, onto an empty one.
            try files.moveChild(desk.browser, site, &.{"d"}, &.{}, "e", null);
            try desk.expect(&.{ "e", "in", "c" }, "deep");
            try desk.expectNames(&.{}, &.{ "b", "e" });
            try testing.expectError(error.NotEmpty, files.moveChild(desk.browser, site, &.{"e"}, &.{ "e", "in" }, "x", null));
            try testing.expectError(error.NotEmpty, files.moveChild(desk.browser, site, &.{"e"}, &.{"e"}, "x", null));
            try testing.expectError(error.NotEmpty, files.moveChild(desk.browser, site, &.{}, &.{"e"}, "x", null));
            try testing.expectError(error.TypeMismatch, files.moveChild(desk.browser, site, &.{"b"}, &.{}, "e", null));
            try testing.expectError(error.NotFound, files.moveChild(desk.browser, site, &.{"b"}, &.{"none"}, "b", null));
            try desk.make(&.{}, "f", .directory);
            try testing.expectError(error.NotEmpty, files.moveChild(desk.browser, site, &.{"f"}, &.{}, "e", null));
            const stream = try files.openStream(desk.browser, site, &.{ "e", "in", "c" }, false, null);
            try testing.expectError(error.Locked, files.moveChild(desk.browser, site, &.{ "e", "in", "c" }, &.{}, "c", null));
            try testing.expectError(error.Locked, files.moveChild(desk.browser, site, &.{"e"}, &.{}, "g", null));
            try testing.expectError(error.Locked, files.moveChild(desk.browser, site, &.{"b"}, &.{ "e", "in" }, "c", null));
            files.letGo(stream.open);
            try files.moveChild(desk.browser, site, &.{"b"}, &.{ "e", "in" }, "c", null);
            try desk.expect(&.{ "e", "in", "c" }, "one");
            try files.removeChild(desk.browser, site, &.{}, "e", true, null);
            try files.removeChild(desk.browser, site, &.{}, "f", true, null);
            try testing.expectEqual(0, try desk.usage());
        }
    }.steps);
}

test "a handle has its file alone, writes into it at once, and a File of before has changed" {
    try bothWays(struct {
        fn steps(desk: *Desk) !void {
            const files = &desk.files;
            try testing.expectError(error.NotFound, files.openHandle(desk.browser, site, &.{"a"}, null));
            try desk.write(&.{"a"}, "old text");
            const before = try files.stateOf(desk.browser, site, &.{"a"});
            const stream = try files.openStream(desk.browser, site, &.{"a"}, false, null);
            try testing.expectError(error.Locked, files.openHandle(desk.browser, site, &.{"a"}, null));
            files.letGo(stream.open);
            const handle = try files.openHandle(desk.browser, site, &.{"a"}, null);
            try testing.expectEqual(8, handle.size);
            try testing.expectError(error.Locked, files.openHandle(desk.browser, site, &.{"a"}, null));
            try testing.expectError(error.Locked, files.openStream(desk.browser, site, &.{"a"}, false, null));
            try testing.expectError(error.Locked, files.removeChild(desk.browser, site, &.{}, "a", false, null));
            try desk.expect(&.{"a"}, "old text");
            const usage = try desk.usage();
            try files.write(handle.open, 4, "TEXT and more");
            try testing.expectEqual(17, try files.sizeOfHandle(handle.open));
            try testing.expectEqual(usage + 9, try desk.usage());
            var buffer: [32]u8 = undefined;
            try testing.expectEqualStrings("TEXT", buffer[0..try files.readHandle(handle.open, 4, buffer[0..4])]);
            try testing.expectError(error.Changed, files.read(desk.browser, site, &.{"a"}, before.content, before.change, 0, &buffer));
            // It is the file's as it is written.
            const now = try files.stateOf(desk.browser, site, &.{"a"});
            try testing.expectEqual(17, now.size);
            try testing.expectEqualStrings("old TEXT and more", buffer[0..try files.read(desk.browser, site, &.{"a"}, now.content, now.change, 0, &buffer)]);
            try files.resize(handle.open, 3);
            try files.flushHandle(handle.open);
            files.letGo(handle.open);
            if (desk.profile != null) desk.sequence.barrier();
            try testing.expectError(error.NotFound, files.write(handle.open, 0, "late"));
            const after = try files.stateOf(desk.browser, site, &.{"a"});
            try testing.expectEqual(3, after.size);
            try testing.expectEqual(usage - 5, try desk.usage());
            // A file that was never written, and one that is cleared away under its handle.
            try desk.make(&.{}, "b", .file);
            const other_handle = try files.openHandle(desk.browser, site, &.{"b"}, null);
            try files.write(other_handle.open, 0, "x");
            files.clear(desk.browser, site);
            if (desk.profile != null) desk.sequence.barrier();
            try testing.expectError(error.NotFound, files.write(other_handle.open, 0, "x"));
            files.letGo(other_handle.open);
            if (desk.profile != null) desk.sequence.barrier();
            try testing.expectEqual(0, try desk.usage());
            try desk.expectNames(&.{}, &.{});
        }
    }.steps);
}

test "the contents of a process have one bound in memory, and what is refused takes nothing of it" {
    var bound: storage.files.store.Bound = .{ .limit = 3 * 64 << 10 };
    {
        var desks: [2]Desk = undefined;
        for (&desks) |*desk| try desk.start(false);
        defer for (&desks) |*desk| desk.end();
        for (&desks) |*desk| desk.files.bound = &bound;
        try testing.expectEqual(bound.limit, desks[0].files.quotaOf(site));
        const text: [100_000]u8 = @splat('x');
        try desks[0].write(&.{"a"}, &text);
        try testing.expectError(error.QuotaExceeded, desks[1].write(&.{"a"}, &text));
        try testing.expectEqual(2 * 64 << 10, bound.used.load(.monotonic));
        try desks[1].write(&.{"b"}, "one block");
        // A hole takes none.
        const stream = try desks[1].files.openStream(desks[1].browser, site, &.{"b"}, false, null);
        try desks[1].files.resize(stream.open, 190_000);
        desks[1].files.letGo(stream.open);
        try desks[0].files.removeChild(desks[0].browser, site, &.{}, "a", false, null);
    }
    try testing.expectEqual(0, bound.used.load(.monotonic));
}

test "the next Browser on a profile has its files, and nothing of the streams that were never closed" {
    var desk: Desk = undefined;
    try desk.start(true);
    defer desk.end();
    try desk.make(&.{}, "b", .directory);
    try desk.write(&.{ "b", "a" }, "text");
    try desk.make(&.{}, "empty", .file);
    const usage = try desk.usage();
    // As of a Browser that was ended by force: a content that no row names.
    const lost = try std.fs.path.join(testing.allocator, &.{ desk.profile.?, "files", "4711" });
    defer testing.allocator.free(lost);
    try platform.writeFilePrivate(.from(lost), .from("lost"));
    try testing.expectEqual(2, try desk.contentsOnDisk());
    try desk.again();
    try testing.expectEqual(1, try desk.contentsOnDisk());
    try desk.expect(&.{ "b", "a" }, "text");
    try desk.expect(&.{"empty"}, "");
    try testing.expectEqual(usage, try desk.usage());
    // A Browser that ends in the middle of a handle's work: what was written is there, and its size is right.
    const handle = try desk.files.openHandle(desk.browser, site, &.{ "b", "a" }, null);
    try desk.files.write(handle.open, 4, " of a handle");
    try desk.again();
    const state = try desk.files.stateOf(desk.browser, site, &.{ "b", "a" });
    try testing.expectEqual(16, state.size);
    try testing.expectEqual(usage + 12, try desk.usage());
    try desk.expect(&.{ "b", "a" }, "text of a handle");
    try desk.write(&.{ "b", "a" }, "text");
    // Its numbers are new ones.
    try desk.write(&.{"c"}, "more");
    try desk.expect(&.{ "b", "a" }, "text");
    try testing.expectEqual(2, try desk.contentsOnDisk());
}
