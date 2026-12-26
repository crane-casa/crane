//! What the pages of one MCP client download (GitHub #707). A page may download at any
//! moment, on a click that a tool made or by its own script, and the files go into a folder
//! of the browser's (domains/downloads.zig, Browser._craneSaveDownloads): a tool's answer
//! says once that one began and once that it is there, and list_downloads
//! (tools/downloads.zig) has them all.

const std = @import("std");
const Allocator = std.mem.Allocator;
const str = @import("session.zig").str;

/// Where they are saved and how much of them, a browser context each (`--download-path`,
/// `--max-downloads`, `--max-download-bytes`).
pub const Options = struct {
    /// Null: a new folder in the temporary directory. Borrowed for the server's life.
    path: ?[]const u8 = null,
    max_files: u32 = 100,
    max_bytes: u64 = 1 << 30,
};

pub const Download = struct {
    guid: [36]u8,
    /// OWNED, all of them.
    name: []u8,
    url: []u8,
    /// The frame that it began in.
    frame_id: []u8,
    path: ?[]u8 = null,
    state: State = .in_progress,
    received: u64 = 0,
    total: u64 = 0,
    /// Which limit it was canceled for.
    limit: ?Limit = null,
    /// What a tool's answer has said of it already.
    told: ?State = null,

    pub const State = enum { in_progress, completed, canceled };
    pub const Limit = enum { files, bytes };

    fn deinit(self: *Download, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.url);
        allocator.free(self.frame_id);
        if (self.path) |path| allocator.free(path);
    }
};

pub const Downloads = struct {
    options: Options = .{},
    /// The oldest first.
    list: std.ArrayList(Download) = .empty,

    /// How many are remembered: a page can begin more without end.
    const most = 1000;
    /// How many one answer tells of.
    const most_told = 5;

    pub fn deinit(self: *Downloads, allocator: Allocator) void {
        for (self.list.items) |*one| one.deinit(allocator);
        self.list.deinit(allocator);
    }

    /// Browser.downloadWillBegin.
    pub fn began(self: *Downloads, allocator: Allocator, params: std.json.ObjectMap) !void {
        const guid = str(params.get("guid"));
        if (guid.len != 36) return;
        if (self.list.items.len == most) {
            var oldest = self.list.orderedRemove(0);
            oldest.deinit(allocator);
        }
        try self.list.ensureUnusedCapacity(allocator, 1);
        const name = try allocator.dupe(u8, str(params.get("suggestedFilename")));
        errdefer allocator.free(name);
        const url = try allocator.dupe(u8, str(params.get("url")));
        errdefer allocator.free(url);
        const frame_id = try allocator.dupe(u8, str(params.get("frameId")));
        self.list.appendAssumeCapacity(.{ .guid = guid[0..36].*, .name = name, .url = url, .frame_id = frame_id });
    }

    /// Browser.downloadProgress: the download that has ended with it, there or not.
    pub fn progress(self: *Downloads, allocator: Allocator, params: std.json.ObjectMap) !?*const Download {
        const guid = str(params.get("guid"));
        const one = for (self.list.items) |*one| {
            if (std.mem.eql(u8, &one.guid, guid)) break one;
        } else return null;
        const before = one.state;
        const said = str(params.get("state"));
        one.received = whole(params.get("receivedBytes"));
        one.total = whole(params.get("totalBytes"));
        if (std.mem.eql(u8, said, "completed")) {
            if (one.path == null) one.path = try allocator.dupe(u8, str(params.get("filePath")));
            one.state = .completed;
        } else if (std.mem.eql(u8, said, "canceled")) {
            one.state = .canceled;
            one.limit = std.meta.stringToEnum(Download.Limit, str(params.get("_craneLimit")));
        }
        return if (before == .in_progress and one.state != .in_progress) one else null;
    }

    fn whole(value: ?std.json.Value) u64 {
        return switch (value orelse return 0) {
            .integer => |number| @intCast(@max(number, 0)),
            .float => |number| @intFromFloat(@max(number, 0)),
            else => 0,
        };
    }

    /// What a tool's answer says: which downloads began since the last answer and which
    /// ended, a line each. `listed`: the client has list_downloads.
    pub fn news(self: *Downloads, arena: Allocator, listed: bool) ![]const []const u8 {
        var lines: std.ArrayList([]const u8) = .empty;
        var more: usize = 0;
        for (self.list.items) |*one| {
            if (one.told == one.state) continue;
            one.told = one.state;
            if (lines.items.len == most_told) more += 1 else try lines.append(arena, try self.line(arena, one, listed));
        }
        if (more != 0) try lines.append(arena, try std.fmt.allocPrint(arena, "And {d} more downloads{s}.", .{ more, if (listed) ": call list_downloads for all of them" else "" }));
        return lines.items;
    }

    /// What there is to say of `one`, in `arena`.
    pub fn line(self: *const Downloads, arena: Allocator, one: *const Download, listed: bool) ![]const u8 {
        return switch (one.state) {
            .in_progress => std.fmt.allocPrint(arena, "Downloading {s}{s}.", .{ one.name, if (listed) ": call list_downloads for the file" else "" }),
            .completed => std.fmt.allocPrint(arena, "Downloaded {s} to {s} ({d} bytes).", .{ one.name, one.path.?, one.received }),
            .canceled => std.fmt.allocPrint(arena, "The download of {s} was {s}.", .{ one.name, try self.reason(arena, one) }),
        };
    }

    /// Why a canceled one is not there.
    pub fn reason(self: *const Downloads, arena: Allocator, one: *const Download) ![]const u8 {
        return switch (one.limit orelse return "canceled") {
            .files => std.fmt.allocPrint(arena, "not saved: the folder has {d} downloads, as many as it may have (--max-downloads)", .{self.options.max_files}),
            .bytes => std.fmt.allocPrint(arena, "not saved: the folder may have {d} bytes, and has no room for it (--max-download-bytes)", .{self.options.max_bytes}),
        };
    }
};
