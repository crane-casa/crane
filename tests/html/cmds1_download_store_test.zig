//! Where a download is written, and whether it is (html.downloads.SavedFile and Store;
//! GitHub #707). The name comes from a page, others may write in the folder, and a page can
//! start downloads without end.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const downloads = @import("html").downloads;
const SavedFile = downloads.SavedFile;
const Store = downloads.Store;
const Str = platform.Str;

const Folder = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    path: []const u8 = "",

    fn make(self: *Folder) !void {
        const arena = self.arena.allocator();
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        const path = try std.fmt.allocPrint(arena, "tmp/cmds1-store-{x}", .{&nonce});
        try platform.makeDirectoryPath(Str.from(path));
        self.path = try platform.realPath(arena, Str.from(path));
    }

    fn remove(self: *Folder) void {
        platform.deleteTree(Str.from(self.path)) catch {};
        self.arena.deinit();
    }

    fn expect(self: *Folder, text: []const u8, name: []const u8) !void {
        const arena = self.arena.allocator();
        errdefer std.debug.print("in {s}\n", .{name});
        const path = Str.from(try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.path, name }));
        try testing.expectEqualStrings(text, try platform.readFile(arena, path, 1000));
    }

    fn count(self: *Folder) !usize {
        return (try platform.listDirectory(self.arena.allocator(), Str.from(self.path))).len;
    }

    /// `text` saved under `name`: the path that it has then.
    fn save(self: *Folder, name: []const u8, text: []const u8, options: SavedFile.Options) ![]const u8 {
        var file = try SavedFile.open(testing.allocator, self.path, name, options);
        defer file.deinit();
        try file.append(text);
        const path = try file.finish();
        defer testing.allocator.free(path);
        return self.arena.allocator().dupe(u8, path);
    }
};

test "a file has its name once it is whole, and nothing is left of one that never is" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    var one = try SavedFile.open(testing.allocator, folder.path, "report.pdf", .{});
    try one.append("on");
    // Another of that name, meanwhile.
    var two = try SavedFile.open(testing.allocator, folder.path, "report.pdf", .{});
    try two.append("two");
    try one.append("e");
    try folder.expect("one", "report.pdf.crdownload");
    try folder.expect("two", "report.pdf (1).crdownload");
    const path = try one.finish();
    defer testing.allocator.free(path);
    one.deinit();
    try folder.expect("one", "report.pdf");
    two.deinit();
    try testing.expectEqual(1, try folder.count());
    // Its folder goes before it is whole.
    var last = try SavedFile.open(testing.allocator, folder.path, "last", .{});
    defer last.deinit();
    try platform.deleteTree(Str.from(folder.path));
    try testing.expectError(error.NotFound, last.finish());
    try testing.expectError(error.NotFound, SavedFile.open(testing.allocator, folder.path, "none", .{}));
}

test "a file takes the place of the one that has its name, or the next name that is free" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    _ = try folder.save("a.pdf", "old", .{});
    _ = try folder.save("a.pdf", "new", .{});
    try folder.expect("new", "a.pdf");
    for ([_][2][]const u8{ .{ "a.pdf", "a (1).pdf" }, .{ "a.pdf", "a (2).pdf" }, .{ "code.tar.gz", "code.tar.gz" }, .{ "code.tar.gz", "code (1).tar.gz" }, .{ "plain", "plain" }, .{ "plain", "plain (1)" } }) |case| {
        const path = try folder.save(case[0], case[1], .{ .taken = .kept });
        try testing.expectEqualStrings(case[1], path[folder.path.len + 1 ..]);
        try folder.expect(case[1], case[1]);
    }
    try folder.expect("new", "a.pdf");
    try testing.expectEqual(7, try folder.count());
    // A folder that has the name is no file to replace.
    try platform.makeDirectoryPath(Str.from(try std.fmt.allocPrint(folder.arena.allocator(), "{s}/dir", .{folder.path})));
    try testing.expectError(error.Io, folder.save("dir", "x", .{}));
    try testing.expectEqual(8, try folder.count());
}

const first: Store.Client = @splat('1');
const second: Store.Client = @splat('2');

fn expectPlace(store: *Store, folder: []const u8, named: @FieldType(Store.Place, "named")) !void {
    const place = (try store.place(testing.allocator)).?;
    defer testing.allocator.free(place.folder);
    try testing.expectEqualStrings(folder, place.folder);
    try testing.expectEqual(named, place.named);
}

test "a client says where downloads go, and the last that did is heard until it has gone" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const arena = folder.arena.allocator();
    const a = try std.fmt.allocPrint(arena, "{s}/a", .{folder.path});
    const b = try std.fmt.allocPrint(arena, "{s}/b/c", .{folder.path});
    var store: Store = .init(testing.allocator);
    defer store.deinit();
    try testing.expectEqual(null, try store.place(testing.allocator));
    try store.ask(.allow, a, first);
    try expectPlace(&store, a, .name);
    try store.ask(.allow_and_name, b, second);
    try expectPlace(&store, b, .id);
    store.forget(first);
    try expectPlace(&store, b, .id);
    store.forget(second);
    try testing.expectEqual(null, try store.place(testing.allocator));
    // Its no stands over the folder that the browser has.
    try store.setOwn(.{ .folder = a }, null);
    try store.setOwn(.{ .folder = b }, second);
    try store.ask(.deny, "", first);
    try testing.expectEqual(null, try store.place(testing.allocator));
    try store.ask(null, "", first);
    try expectPlace(&store, a, .free_name);
    store.forget(second);
    try expectPlace(&store, a, .free_name);
}

test "the first client who is there says which folder the browser has, and the next when it has gone" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const arena = folder.arena.allocator();
    const a = try std.fmt.allocPrint(arena, "{s}/a", .{folder.path});
    const b = try std.fmt.allocPrint(arena, "{s}/b", .{folder.path});
    const third: Store.Client = @splat('3');
    var store: Store = .init(testing.allocator);
    defer store.deinit();
    for ([_]Store.Client{ first, second, first, third }, [_][]const u8{ a, a, b, b }) |client, path| try store.setOwn(.{ .folder = path, .max_files = 1 }, client);
    try expectPlace(&store, a, .free_name);
    try std.testing.expect(store.grow(3));
    _ = try folder.save("a/1", "123", .{});
    try testing.expectError(error.TooMany, store.place(testing.allocator));
    // One folder, with what is in it.
    store.forget(first);
    try testing.expectError(error.TooMany, store.place(testing.allocator));
    store.forget(second);
    try expectPlace(&store, b, .free_name);
    store.forget(third);
    try testing.expectEqual(null, try store.place(testing.allocator));
}

test "the browser's own folder has room for so many files and bytes, and what is canceled gives its room back" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    var store: Store = .init(testing.allocator);
    defer store.deinit();
    try store.setOwn(.{ .folder = folder.path, .max_files = 2, .max_bytes = 10 }, first);
    try expectPlace(&store, folder.path, .free_name);
    try testing.expect(store.grow(6));
    _ = try folder.save("a", "123456", .{});
    try expectPlace(&store, folder.path, .free_name);
    try testing.expect(!store.grow(5));
    try testing.expect(store.grow(4));
    const b = try folder.save("b", "1234", .{});
    try testing.expect(!store.grow(1));
    try testing.expectError(error.TooMany, store.place(testing.allocator));
    try platform.deleteFile(Str.from(b));
    store.giveBack(4);
    try expectPlace(&store, folder.path, .free_name);
    try testing.expect(store.grow(4));
    // Nothing goes there once who gave it has gone; another's begins empty.
    store.forget(first);
    try testing.expectEqual(null, try store.place(testing.allocator));
    try store.setOwn(.{ .folder = folder.path, .max_files = 1, .max_bytes = 10 }, second);
    try expectPlace(&store, folder.path, .free_name);
    try testing.expect(store.grow(10));
}

test "what is taken out of the browser's own folder makes room, and the folder is made again" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    // It has a file of its user's already, and is given as its user says it.
    _ = try folder.save("mine", "mine", .{});
    var store: Store = .init(testing.allocator);
    defer store.deinit();
    try store.setOwn(.{ .folder = folder.path[std.mem.lastIndexOf(u8, folder.path, "/tmp/cmds1-store-").? + 1 ..], .max_files = 2, .max_bytes = 6 }, null);
    for ([_][]const u8{ "a", "b" }) |name| {
        try expectPlace(&store, folder.path, .free_name);
        try testing.expect(store.grow(3));
        _ = try folder.save(name, "123", .{});
    }
    try testing.expectError(error.TooMany, store.place(testing.allocator));
    try testing.expect(!store.grow(1));
    for ([_][]const u8{ "mine", "a" }) |name| try platform.deleteFile(Str.from(try std.fmt.allocPrint(folder.arena.allocator(), "{s}/{s}", .{ folder.path, name })));
    try expectPlace(&store, folder.path, .free_name);
    try testing.expect(store.grow(3));
    _ = try folder.save("c", "123", .{});
    try testing.expect(!store.grow(1));
    // All of it.
    try platform.deleteTree(Str.from(folder.path));
    try expectPlace(&store, folder.path, .free_name);
    try testing.expectEqual(0, try folder.count());
    try testing.expect(store.grow(6));
}

test "a folder in the temporary directory is this user's alone, and one context's" {
    var stores: [2]Store = @splat(.init(testing.allocator));
    var folders: [2][]u8 = undefined;
    const parent = try platform.tempDirectory(testing.allocator);
    defer testing.allocator.free(parent);
    for (&stores, &folders) |*store, *folder| {
        try store.setOwn(.{}, first);
        const place = (try store.place(testing.allocator)).?;
        folder.* = place.folder;
        try testing.expect(place.own);
        try testing.expect(std.mem.startsWith(u8, place.folder, parent));
        const stat = try std.Io.Dir.cwd().statFile(testing.io, place.folder, .{});
        try testing.expectEqual(0o700, @as(u32, @intCast(stat.permissions.toMode() & 0o777)));
        // The next client's too, with what it has, and no less its own when it is made again.
        store.forget(first);
        try store.setOwn(.{}, second);
        try platform.deleteTree(Str.from(place.folder));
        try expectPlace(store, place.folder, .free_name);
        const again = try std.Io.Dir.cwd().statFile(testing.io, place.folder, .{});
        try testing.expectEqual(0o700, @as(u32, @intCast(again.permissions.toMode() & 0o777)));
    }
    try testing.expect(!std.mem.eql(u8, folders[0], folders[1]));
    for (&stores, folders) |*store, folder| {
        try platform.deleteTree(Str.from(folder));
        testing.allocator.free(folder);
        store.deinit();
    }
}
