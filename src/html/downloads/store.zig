//! Whether the downloads of a browser context are saved, and where: the "download
//! behavior" of HTML "handle as a download" steps 2 to 4. A client says it for a context
//! (CDP Browser.setDownloadBehavior, which Playwright and Puppeteer send); where none does
//! the browser's own folder has them, if it has one (`Own`: the MCP server's, or the host's
//! `--download-path`); and with neither nothing is saved, which is step 5.2's "the download
//! is canceled by the user agent". (Chrome 160 saves such a download in ~/Downloads:
//! docs/deviations.md; GitHub #707.)
//!
//! The context's: its Profile's where its Browsers share one. Asked and set on any thread.

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const Str = platform.Str;

const log = std.log.scoped(.downloads);

pub const Store = struct {
    // hasdecl: runtime.BrowserScope.ownedByProfile reads it.
    pub const scope_owner = .profile;

    allocator: Allocator,
    lock: std.Io.Mutex = .init,
    /// What a client has said last.
    asked: ?Asked = null,
    own: ?Own = null,
    /// Whose `own` is, which goes with it; null for the host's.
    own_by: ?Client = null,
    /// The folder of `own`, once it has been needed. OWNED.
    own_folder: ?[]u8 = null,
    /// What is saved in it, and what is on its way there.
    files: u32 = 0,
    bytes: u64 = 0,

    pub const Behavior = enum { deny, allow, allow_and_name };
    const Asked = struct {
        behavior: Behavior,
        /// OWNED.
        folder: []u8,
        by: Client,
    };
    /// Who says it: the id of a client's session.
    pub const Client = [32]u8;

    /// The browser's own folder, for what its pages save unasked: a page can start
    /// downloads without end, so a context has no more than this.
    pub const Own = struct {
        /// Null: a new one in the temporary directory, this user's alone. BORROWED.
        folder: ?[]const u8 = null,
        max_files: u32 = 100,
        max_bytes: u64 = 1 << 30,
    };

    /// Where a download goes.
    pub const Place = struct {
        /// OWNED by the one who asked.
        folder: []u8,
        named: enum {
            /// By its id, whatever its name is.
            id,
            /// By its name, in place of what has it.
            name,
            /// By its name, or the next that is free.
            free_name,
        },
        /// The browser's own folder: what is written is counted (`grow`, `giveBack`).
        own: bool = false,
    };

    pub fn init(allocator: Allocator) Store {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Store) void {
        if (self.asked) |asked| self.allocator.free(asked.folder);
        if (self.own) |own| if (own.folder) |folder| self.allocator.free(folder);
        if (self.own_folder) |folder| self.allocator.free(folder);
    }

    /// What `by` says from now on, of downloads that have not begun; `behavior` null:
    /// nothing any more. `folder` is where the two that save do.
    pub fn ask(self: *Store, behavior: ?Behavior, folder: []const u8, by: Client) Allocator.Error!void {
        const asked: ?Asked = if (behavior) |one| .{ .behavior = one, .folder = try absolute(self.allocator, folder), .by = by } else null;
        self.acquire();
        defer self.release();
        if (self.asked) |old| self.allocator.free(old.folder);
        self.asked = asked;
    }

    /// The browser's own folder, from the host as it makes a Browser of the context (`by`
    /// null), or from a client that saves what the pages of the context download. The first
    /// counts.
    pub fn setOwn(self: *Store, own: Own, by: ?Client) Allocator.Error!void {
        self.acquire();
        defer self.release();
        if (self.own != null) return;
        var kept = own;
        if (own.folder) |folder| kept.folder = try absolute(self.allocator, folder);
        self.own = kept;
        self.own_by = by;
    }

    /// `folder` as the path of a file in it begins, for whoever hears of the file: a relative
    /// one is relative to this process's directory, as Chrome's to its own. OWNED.
    fn absolute(allocator: Allocator, folder: []const u8) Allocator.Error![]u8 {
        if (folder.len == 0 or std.fs.path.isAbsolute(folder)) return allocator.dupe(u8, folder);
        const here = platform.realPath(allocator, Str.from(".")) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else allocator.dupe(u8, folder);
        defer allocator.free(here);
        return std.fs.path.resolve(allocator, &.{ here, folder });
    }

    /// `by` has gone: what it said is said no more, unless another has said something since,
    /// and nothing more goes into the folder that it gave.
    pub fn forget(self: *Store, by: Client) void {
        self.acquire();
        defer self.release();
        if (self.asked) |asked| if (std.mem.eql(u8, &asked.by, &by)) {
            self.allocator.free(asked.folder);
            self.asked = null;
        };
        if (self.own_by) |owner| if (std.mem.eql(u8, &owner, &by)) {
            const own = self.own.?;
            self.own = null;
            self.own_by = null;
            // One in the temporary directory is the next client's too, with what it has.
            const folder = own.folder orelse return;
            self.allocator.free(folder);
            if (self.own_folder) |made| self.allocator.free(made);
            self.own_folder = null;
            self.files = 0;
            self.bytes = 0;
        };
    }

    /// Where a download that begins now is saved, in a folder that is there; `error.TooMany`
    /// when the browser's own folder has as many as it may have, and null when it is
    /// not saved. One in the browser's own folder counts from now on.
    pub fn place(self: *Store, allocator: Allocator) (platform.Error || error{TooMany})!?Place {
        self.acquire();
        defer self.release();
        if (self.asked) |asked| {
            if (asked.behavior == .deny) return null;
            try platform.makeDirectoryPath(Str.from(asked.folder));
            return .{ .folder = try allocator.dupe(u8, asked.folder), .named = if (asked.behavior == .allow) .name else .id };
        }
        const own = self.own orelse return null;
        if (self.files >= own.max_files) self.recount();
        if (self.files >= own.max_files) return error.TooMany;
        const folder = try allocator.dupe(u8, try self.ownFolder(own));
        self.files += 1;
        return .{ .folder = folder, .named = .free_name, .own = true };
    }

    /// The browser's own folder, made when it is first needed, and again where it has been
    /// taken away.
    fn ownFolder(self: *Store, own: Own) platform.Error![]const u8 {
        if (own.folder) |given| {
            try platform.makeDirectoryPath(Str.from(given));
            if (self.own_folder == null) self.own_folder = try self.allocator.dupe(u8, given);
            return self.own_folder.?;
        }
        if (self.own_folder) |folder| {
            platform.makePrivateDirectory(Str.from(folder)) catch |err| if (err != error.AlreadyExists) return err;
            return folder;
        }
        const parent = try platform.tempDirectory(self.allocator);
        defer self.allocator.free(parent);
        var nonce: [16]u8 = undefined;
        platform.fillRandom(&nonce);
        const folder = try std.fmt.allocPrint(self.allocator, "{s}{c}crane-downloads-{x}", .{ parent, std.fs.path.sep, &nonce });
        errdefer self.allocator.free(folder);
        // A new one: whoever else writes in the temporary directory has put nothing there.
        try platform.makePrivateDirectory(Str.from(folder));
        self.own_folder = folder;
        return folder;
    }

    /// The browser's own folder is full by what was counted: what has been taken out of it
    /// since makes room.
    fn recount(self: *Store) void {
        const folder = self.own_folder orelse return;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var files: u32 = 0;
        var bytes: u64 = 0;
        const entries: []const platform.DirEntry = platform.listDirectory(arena, Str.from(folder)) catch |err| if (err == error.NotFound) &.{} else return;
        for (entries) |entry| {
            const path = std.fs.path.join(arena, &.{ folder, entry.name.slice() }) catch return;
            const info = platform.fileInfo(Str.from(path)) catch continue;
            files +|= 1;
            bytes +|= info.size;
        }
        // The folder may have been given with files in it, which are none of these.
        self.files = @min(self.files, files);
        self.bytes = @min(self.bytes, bytes);
    }

    /// Whether the browser's own folder may have `count` bytes more, which are counted then.
    pub fn grow(self: *Store, count: u64) bool {
        self.acquire();
        defer self.release();
        if (self.own) |own| {
            if (count > own.max_bytes -| self.bytes) self.recount();
            if (count > own.max_bytes -| self.bytes) return false;
        }
        self.bytes += count;
        return true;
    }

    /// A download of the browser's own folder has been canceled, with `count` bytes written.
    pub fn giveBack(self: *Store, count: u64) void {
        self.acquire();
        defer self.release();
        // The folder may be another's by now.
        self.files -|= 1;
        self.bytes -|= count;
    }

    fn acquire(self: *Store) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    fn release(self: *Store) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }
};
