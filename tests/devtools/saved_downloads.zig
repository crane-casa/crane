//! What a client hears of a page's downloads, one after another, and the folder that they go to: for the tests of them (cmds1_download_test.zig,
//! procs691_downloads_test.zig).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Str = platform.Str;

/// A folder for a test's downloads, absolute as a client gives it.
pub const Folder = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    path: []const u8 = "",

    pub fn make(self: *Folder) !void {
        const arena = self.arena.allocator();
        try platform.makeDirectoryPath(Str.from("tmp"));
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        self.path = try std.fmt.allocPrint(arena, "{s}/cmds1-downloads-{x}", .{ try platform.realPath(arena, Str.from("tmp")), &nonce });
    }

    pub fn remove(self: *Folder) void {
        platform.deleteTree(Str.from(self.path)) catch {};
        self.arena.deinit();
    }

    /// The names of what is in it, in order, each after a space.
    pub fn list(self: *Folder) ![]const u8 {
        const arena = self.arena.allocator();
        const entries = platform.listDirectory(arena, Str.from(self.path)) catch |err| return if (err == error.NotFound) "" else err;
        const names = try arena.alloc([]const u8, entries.len);
        for (entries, names) |entry, *name| name.* = entry.name.slice();
        std.mem.sort([]const u8, names, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        return std.mem.join(arena, " ", names);
    }

    pub fn expect(self: *Folder, names: []const u8) !void {
        try testing.expectEqualStrings(names, try self.list());
    }

    pub fn read(self: *Folder, name: []const u8) ![]const u8 {
        return self.readUpTo(name, 1 << 20);
    }

    pub fn readUpTo(self: *Folder, name: []const u8, most: usize) ![]const u8 {
        const arena = self.arena.allocator();
        return platform.readFile(arena, Str.from(try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.path, name })), most);
    }
};

/// What a client hears of one download after another, on its own session.
pub const Heard = struct {
    fx: *events.Fixture,
    at: usize,

    pub fn from(fx: *events.Fixture) Heard {
        return .{ .fx = fx, .at = fx.rec.log.items.len };
    }

    /// The next `Browser.downloadWillBegin`.
    pub fn begins(self: *Heard) !Download {
        const index = try Tab.browser(self.fx).hears("Browser.downloadWillBegin", self.at, &.{});
        self.at = index + 1;
        const told = self.fx.rec.at(index);
        return .{ .fx = self.fx, .at = self.at, .guid = cdp.stringAt(told, "params.guid").?, .name = cdp.stringAt(told, "params.suggestedFilename").?, .url = cdp.stringAt(told, "params.url").?, .frame = cdp.stringAt(told, "params.frameId").? };
    }
};

pub const Download = struct {
    fx: *events.Fixture,
    at: usize,
    guid: []const u8,
    name: []const u8,
    url: []const u8,
    frame: []const u8,

    /// The first `Browser.downloadProgress` of it that says `state`.
    pub fn hears(self: Download, state: []const u8) !std.json.Value {
        errdefer {
            std.debug.print("the download {s} ({s}, {s}) was never {s}; what was told of downloads:\n", .{ self.name, self.guid, self.url, state });
            for (self.fx.rec.log.items) |message| if (std.mem.startsWith(u8, cdp.stringAt(message.value, "method") orelse "", "Browser.download")) std.debug.print("  {f}\n", .{std.json.fmt(message.value, .{})});
        }
        const index = try Tab.browser(self.fx).hears("Browser.downloadProgress", self.at, &.{ .{ .path = "params.guid", .equals = self.guid }, .{ .path = "params.state", .equals = state } });
        return cdp.at(self.fx.rec.at(index), "params").?;
    }

    /// It is whole, with `size` bytes: where the file is.
    pub fn completes(self: Download, size: i64) ![]const u8 {
        const told = try self.hears("completed");
        errdefer std.debug.print("{f}\n", .{std.json.fmt(told, .{})});
        try testing.expectEqual(size, number(told, "receivedBytes"));
        try testing.expectEqual(size, number(told, "totalBytes"));
        return cdp.stringAt(told, "filePath").?;
    }
};

pub fn number(value: std.json.Value, name: []const u8) i64 {
    return switch (cdp.at(value, name).?) {
        .integer => |one| one,
        .float => |one| @intFromFloat(one),
        else => -1,
    };
}

/// The user clicks a hyperlink of the page's with these attributes.
pub fn click(tab: Tab, attributes: []const u8) !void {
    try tab.run(try tab.format("(() => {{ const a = document.createElement('a'); Object.assign(a, {s}); document.body.append(a); a.click(); a.remove() }})()", .{attributes}));
}
