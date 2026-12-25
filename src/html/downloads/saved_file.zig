//! The file that a response is saved in (HTML "handle as a download" step 5.1), a piece at
//! a time as its body comes: `report.pdf.crdownload` until all of it is there, as Chrome
//! has it, `report.pdf` from then on, and nothing when it does not come.
//!
//! Whoever made the page chose the name (file_name.zig), and others may write in the
//! folder. So the file is a new one, no link in the folder is followed (platform.
//! createFile, renameFile), and nothing that is there is written to or deleted, but for the
//! file whose name this one takes where a client says so.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const platform = @import("platform");
const Str = platform.Str;

pub const SavedFile = struct {
    allocator: Allocator,
    /// OWNED, both.
    folder: []const u8,
    name: []const u8,
    taken: Taken,
    /// The file's path while it is written; null once it has its name or is gone. OWNED.
    partial: ?[]const u8,
    file: ?platform.FileWriter,

    /// What becomes of a file that has the name when this one is whole.
    pub const Taken = enum {
        /// This one is there in its place, as with Chrome's Browser.setDownloadBehavior.
        replaced,
        /// It stays, and this one has the next name that is free: `report (1).pdf`.
        kept,
    };

    pub const Options = struct { taken: Taken = .replaced, readers: platform.FileReaders = .others };

    /// How many names are tried until one is free.
    const most_names = 10_000;
    const partial_extension = ".crdownload";

    /// A new, empty file in `folder`, which is there.
    pub fn open(allocator: Allocator, folder: []const u8, name: []const u8, options: Options) platform.Error!SavedFile {
        const own_folder = try allocator.dupe(u8, folder);
        errdefer allocator.free(own_folder);
        const own_name = try allocator.dupe(u8, name);
        errdefer allocator.free(own_name);
        const partial_name = try std.mem.concat(allocator, u8, &.{ name, partial_extension });
        defer allocator.free(partial_name);
        var number: u32 = 0;
        while (true) : (number += 1) {
            const path = try pathOf(allocator, folder, partial_name, number);
            errdefer allocator.free(path);
            const file = platform.createFile(Str.from(path), options.readers) catch |err| {
                // Another download of that name is on its way.
                if (err != error.AlreadyExists or number == most_names) return err;
                allocator.free(path);
                continue;
            };
            return .{ .allocator = allocator, .folder = own_folder, .name = own_name, .taken = options.taken, .partial = path, .file = file };
        }
    }

    /// Nothing is left of a file that has not its name yet.
    pub fn deinit(self: *SavedFile) void {
        self.discard();
        self.allocator.free(self.folder);
        self.allocator.free(self.name);
        self.* = undefined;
    }

    pub fn append(self: *SavedFile, bytes: []const u8) platform.Error!void {
        return platform.appendToFile(self.file orelse return error.Io, platform.Bytes.from(bytes));
    }

    /// All of it is there: the file has its name. Its path, OWNED by the caller (the
    /// allocator that opened it). On an error nothing is left of it.
    pub fn finish(self: *SavedFile) platform.Error![]u8 {
        errdefer self.discard();
        const file = self.file orelse return error.Io;
        self.file = null;
        // What was written may not all be there until now (a full disk, a network's).
        try platform.closeFile(file);
        const partial = self.partial.?;
        var number: u32 = 0;
        while (true) : (number += 1) {
            const path = try pathOf(self.allocator, self.folder, self.name, number);
            errdefer self.allocator.free(path);
            platform.renameFile(Str.from(partial), Str.from(path), if (self.taken == .kept) .keep else .replace) catch |err| {
                if (err != error.AlreadyExists or self.taken != .kept or number == most_names) return err;
                self.allocator.free(path);
                continue;
            };
            self.allocator.free(partial);
            self.partial = null;
            return path;
        }
    }

    /// Nothing is left of it.
    fn discard(self: *SavedFile) void {
        if (self.file) |file| platform.closeFile(file) catch {};
        self.file = null;
        const partial = self.partial orelse return;
        platform.deleteFile(Str.from(partial)) catch {};
        self.allocator.free(partial);
        self.partial = null;
    }

    /// `name` in `folder`, with ` (number)` before its extension but for 0. OWNED.
    fn pathOf(allocator: Allocator, folder: []const u8, name: []const u8, number: u32) Allocator.Error![]u8 {
        if (number == 0) return std.fs.path.join(allocator, &.{ folder, name });
        var buffer: [16]u8 = undefined;
        const mark = std.fmt.bufPrint(&buffer, " ({d})", .{number}) catch |err| invariant.unexpected(err, @src());
        const at = extensionAt(name);
        const numbered = try std.mem.concat(allocator, u8, &.{ name[0..at], mark, name[at..] });
        defer allocator.free(numbered);
        return std.fs.path.join(allocator, &.{ folder, numbered });
    }

    /// Where the extension of `name` begins, with that of an archive's `.tar` before it;
    /// its end for a name with none.
    fn extensionAt(name: []const u8) usize {
        const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name.len;
        if (dot == 0) return name.len;
        return if (std.ascii.endsWithIgnoreCase(name[0..dot], ".tar")) dot - ".tar".len else dot;
    }
};
