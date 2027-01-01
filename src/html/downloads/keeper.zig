//! Where the bytes of one download go: a file in the folder that the context's store names
//! (store.zig), and what it takes up there. In a page's process (GitHub #691) the browser's has
//! both, and is asked (away.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const Store = @import("store.zig").Store;
const SavedFile = @import("saved_file.zig").SavedFile;
const DownloadChannel = @import("away.zig").DownloadChannel;

pub const Error = platform.Error || error{
    /// The browser's own folder has as many files as it may have (Store.Own).
    TooMany,
    /// Or as many bytes.
    TooMuch,
    /// Nobody has a folder for it.
    NotKept,
};

pub const Keeper = union(enum) {
    here: Kept,
    away: @import("ipc").Only(DownloadChannel.File),

    /// A new, empty file for the download `guid`, which has the name `suggested` where the
    /// folder's files go by names.
    pub fn open(allocator: Allocator, store: *Store, guid: *const [36]u8, suggested: []const u8) Error!Keeper {
        if (store.away) |channel| return .{ .away = try channel.open(guid, suggested) };
        return .{ .here = try .open(allocator, store, guid, suggested) };
    }

    pub fn append(self: *Keeper, bytes: []const u8) Error!void {
        return switch (self.*) {
            .here => |*kept| kept.append(bytes),
            .away => |file| file.append(bytes),
        };
    }

    /// Another process that has the file takes the rest of what goes into it from the network, which comes by `transfer` and has
    /// `total` bytes in all (0: it does not say). How many bytes of it are to be appended here, and then it is `carried`. Null: all of them.
    pub fn carry(self: *Keeper, transfer: u64, total: u64) ?u64 {
        return switch (self.*) {
            .here => null,
            .away => |file| file.carry(transfer, total),
        };
    }

    /// They are. The keeper is let go.
    pub fn carried(self: *Keeper) void {
        switch (self.*) {
            .here => {},
            .away => |file| file.carried(),
        }
    }

    /// All of it is there, and the file has its name: its path, OWNED by the caller (the
    /// allocator that opened it), or null where another process has the file, which tells its path
    /// itself. The keeper is let go; on an error nothing is left of the file.
    pub fn finish(self: *Keeper) Error!?[]u8 {
        switch (self.*) {
            .here => |*kept| return try kept.finish(),
            .away => |file| try file.finish(),
        }
        return null;
    }

    /// Nothing is left of the file, and the keeper is let go.
    pub fn discard(self: *Keeper) void {
        switch (self.*) {
            .here => |*kept| kept.discard(),
            .away => |file| file.discard(),
        }
    }
};

/// A file here.
pub const Kept = struct {
    /// BORROWED.
    store: *Store,
    file: SavedFile,
    /// It is in the browser's own folder, and counts there.
    own: bool,
    received: u64 = 0,

    pub fn open(allocator: Allocator, store: *Store, guid: *const [36]u8, suggested: []const u8) Error!Kept {
        const place = try store.place(allocator) orelse return error.NotKept;
        defer allocator.free(place.folder);
        errdefer if (place.own) store.giveBack(0);
        return .{ .store = store, .own = place.own, .file = try SavedFile.open(allocator, place.folder, if (place.named == .id) guid else suggested, .{
            .taken = if (place.named == .free_name) .kept else .replaced,
            .readers = if (place.own) .owner else .others,
        }) };
    }

    pub fn append(self: *Kept, bytes: []const u8) Error!void {
        if (self.own and !self.store.grow(bytes.len)) return error.TooMuch;
        // Counted with the file, whether all of them are written or not.
        self.received += bytes.len;
        try self.file.append(bytes);
    }

    pub fn finish(self: *Kept) Error![]u8 {
        const path = self.file.finish() catch |err| {
            self.discard();
            return err;
        };
        self.file.deinit();
        return path;
    }

    pub fn discard(self: *Kept) void {
        self.file.deinit();
        if (self.own) self.store.giveBack(self.received);
    }
};
