//! The downloads of a page's process (GitHub #691, docs/research/a-process-for-each-page.md):
//! it has no folder and writes no file. The bytes come to it, as every response's do, for what
//! they are of is the page's to say - a request of its own, a blob: URL, a data: URL - and go on
//! to the browser's process, which has the folder, the file's name in it and what may be saved
//! there. (Firefox has the same way: a content process's ExternalHelperAppChild says to
//! its parent each piece that comes, uriloader/exthandler/ExternalHelperAppParent.cpp. In
//! Chrome and in Safari the network's process hands the response to the browser's, and a
//! blob is the browser's to read.)
//!
//! Each step is a call: the page waits until its bytes are written, as it does where it
//! writes them itself, so no more of a file is on its way than one piece.
//!
//! What still arrives over the network is the browser's to take by itself from then on
//! (`File.carry`, carried.zig): the page writes what it has of it and lets go, and the download
//! goes on whatever becomes of its process (GitHub #2560). A body that is the page's own, or that
//! comes from its service worker or from a client, stays the page's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const ipc = @import("ipc");
const file_name = @import("file_name.zig");
const keeper = @import("keeper.zig");
const Store = @import("store.zig").Store;
const Carried = @import("carried.zig").Carried;
const NetworkRelay = @import("fetch").network.NetworkRelay;

const log = std.log.scoped(.downloads);

/// How long a piece is at the most: a message is no longer than ipc.max_frame.
const most_at_once = 1 << 20;

const FromPage = union(enum) {
    open: struct {
        number: u64,
        guid: [36]u8,
        suggested: []const u8,

        /// Both may be a file's name.
        pub fn wireCheck(self: *const @This()) bool {
            for (self.guid, 0..) |c, i| if (if (i == 8 or i == 13 or i == 18 or i == 23) c != '-' else !std.ascii.isHex(c)) return false;
            return file_name.isSuitable(self.suggested);
        }
    },
    append: struct { number: u64, bytes: []const u8 },
    finish: u64,
    /// The rest of its body, which says that it has `total` bytes in all, comes by `transfer` and is the browser's to take from there.
    /// The answer is how much of the body the page has, or is being sent: that is the page's to write. Null: all of it is.
    carry: struct { number: u64, transfer: u64, total: u64 },
    // (Nobody waits for the two that follow.)
    /// So much is in the file, and the rest is the browser's.
    carried: u64,
    discard: u64,
};

const Answer = enum(u8) { done, not_kept, too_many, too_much, failed };

/// The page's end: Store.away. Any thread that may wait.
pub const DownloadChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    channel: *ipc.Channel,
    last: std.atomic.Value(u64) = .init(0),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*DownloadChannel {
        const self = try allocator.create(DownloadChannel);
        self.* = .{ .allocator = allocator, .channel = channel.retain() };
        return self;
    }

    pub fn destroy(self: *DownloadChannel) void {
        self.channel.release();
        self.allocator.destroy(self);
    }

    /// One file that the browser's process writes (Keeper).
    pub const File = struct {
        from: *DownloadChannel,
        number: u64,

        pub fn append(self: File, bytes: []const u8) keeper.Error!void {
            var rest = bytes;
            while (rest.len != 0) {
                const piece = rest[0..@min(rest.len, most_at_once)];
                try self.from.ask(.{ .append = .{ .number = self.number, .bytes = piece } });
                rest = rest[piece.len..];
            }
        }

        pub fn finish(self: File) keeper.Error!void {
            return self.from.ask(.{ .finish = self.number });
        }

        /// The browser's process takes the rest from the network, which comes by `transfer`, and the page writes what comes before it:
        /// so many bytes in all, and then says `carried`. Null: there is no such rest, and the page writes what comes as before.
        pub fn carry(self: File, transfer: u64, total: u64) ?u64 {
            var arena: std.heap.ArenaAllocator = .init(self.from.allocator);
            defer arena.deinit();
            return self.from.channel.ask(.downloads, FromPage, .{ .carry = .{ .number = self.number, .transfer = transfer, .total = total } }, ?u64, arena.allocator()) catch null;
        }

        /// It is the browser's from here on.
        pub fn carried(self: File) void {
            _ = self.from.channel.tell(.downloads, FromPage, .{ .carried = self.number });
        }

        pub fn discard(self: File) void {
            _ = self.from.channel.tell(.downloads, FromPage, .{ .discard = self.number });
        }
    };

    pub fn open(self: *DownloadChannel, guid: *const [36]u8, suggested: []const u8) keeper.Error!File {
        const number = self.last.fetchAdd(1, .monotonic) + 1;
        try self.ask(.{ .open = .{ .number = number, .guid = guid.*, .suggested = suggested } });
        return .{ .from = self, .number = number };
    }

    fn ask(self: *DownloadChannel, question: FromPage) keeper.Error!void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const answer = self.channel.ask(.downloads, FromPage, question, Answer, arena.allocator()) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Gone, error.Refused => error.Io,
        };
        return switch (answer) {
            .done => {},
            .not_kept => error.NotKept,
            .too_many => error.TooMany,
            .too_much => error.TooMuch,
            .failed => error.Io,
        };
    }
};

/// The browser's end, on the thread that reads the channel of a page's process: the files that
/// its pages save, in `store`'s folder.
pub const DownloadRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    store: *Store,
    /// The same process's. BORROWED: it is let go after this one (browser/shared_state.zig).
    network: *NetworkRelay,
    channel: *ipc.Channel,
    /// By the page's numbers. The reading thread's.
    files: std.AutoArrayHashMapUnmanaged(u64, One) = .empty,

    /// How many a page's process may have on their way at once: each is an open file of the
    /// browser's.
    const most_files = 256;

    const One = struct {
        guid: [36]u8,
        kept: keeper.Kept,
        /// Its path, once all of it is there (`pathOf`). OWNED.
        path: ?[]u8 = null,
        /// Who takes the rest of it from the network, a reference, once it has the `until` bytes that are the page's.
        rest: ?*Carried = null,
        until: u64 = 0,

        fn letGo(self: *One, allocator: Allocator) void {
            if (self.rest) |rest| rest.giveUp();
            if (self.path) |path| allocator.free(path) else self.kept.discard();
        }
    };

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, store: *Store, network: *NetworkRelay, channel: *ipc.Channel) Allocator.Error!*DownloadRelay {
        const self = try allocator.create(DownloadRelay);
        self.* = .{ .allocator = allocator, .store = store, .network = network, .channel = channel.retain() };
        channel.listen(.downloads, .{ .context = self, .heard = heard });
        return self;
    }

    /// The page's process has gone, and nothing is left of what it had not finished.
    pub fn destroy(self: *DownloadRelay) void {
        for (self.files.values()) |*one| one.letGo(self.allocator);
        self.files.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    /// The path of `guid`, which the page has said is completed: once, OWNED by the caller
    /// (`allocator`). The reading thread.
    pub fn takePath(self: *DownloadRelay, guid: *const [36]u8) ?[]u8 {
        for (self.files.values(), 0..) |*one, i| if (one.path != null and std.mem.eql(u8, &one.guid, guid)) {
            const path = one.path;
            self.files.swapRemoveAt(i);
            return path;
        };
        return null;
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *DownloadRelay = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = try ipc.wire.decode(message.bytes, arena.allocator(), FromPage);
        const call = message.call orelse return switch (said) {
            .discard => |number| self.drop(number),
            .carried => |number| self.goOn(number),
            else => error.Malformed,
        };
        if (said == .carry) return self.channel.answerWith(.downloads, call, ?u64, try self.carry(said.carry.number, said.carry.transfer, said.carry.total));
        self.done(said) catch |err| {
            const why: Answer = switch (err) {
                error.Malformed => |malformed| return malformed,
                error.NotKept => .not_kept,
                error.TooMany => .too_many,
                error.TooMuch => .too_much,
                else => .failed,
            };
            log.debug("a page's download is not saved: {t}", .{err});
            return self.channel.answerWith(.downloads, call, Answer, why);
        };
        self.channel.answerWith(.downloads, call, Answer, .done);
    }

    /// `error.Malformed`: what no page's process has a reason to say.
    fn done(self: *DownloadRelay, said: FromPage) (keeper.Error || error{Malformed})!void {
        switch (said) {
            .open => |its| {
                if (self.files.contains(its.number)) return error.Malformed;
                if (self.files.count() >= most_files) return error.Io;
                try self.files.ensureUnusedCapacity(self.allocator, 1);
                self.files.putAssumeCapacityNoClobber(its.number, .{ .guid = its.guid, .kept = try .open(self.allocator, self.store, &its.guid, its.suggested) });
            },
            .append => |its| try (try self.onItsWay(its.number)).kept.append(its.bytes),
            .finish => |number| {
                const one = try self.onItsWay(number);
                if (one.rest != null) return error.Malformed;
                one.path = one.kept.finish() catch |err| {
                    // Nothing is left of it, and the keeper is let go.
                    _ = self.files.swapRemove(number);
                    return err;
                };
            },
            .carry, .carried, .discard => return error.Malformed,
        }
    }

    fn carry(self: *DownloadRelay, number: u64, transfer: u64, total: u64) error{Malformed}!?u64 {
        const one = try self.onItsWay(number);
        if (one.rest != null) return error.Malformed;
        const rest = (self.store.carrier.add(&one.guid, total) catch null) orelse return null;
        one.until = rest.takeOver(self.network, transfer) orelse {
            rest.giveUp();
            return null;
        };
        one.rest = rest;
        return one.until;
    }

    fn goOn(self: *DownloadRelay, number: u64) error{Malformed}!void {
        const one = try self.onItsWay(number);
        const rest = one.rest orelse return error.Malformed;
        // (Its file would have a hole.)
        if (one.kept.received != one.until) return error.Malformed;
        const kept = one.kept;
        _ = self.files.swapRemove(number);
        rest.goOn(kept);
    }

    fn drop(self: *DownloadRelay, number: u64) error{Malformed}!void {
        (try self.onItsWay(number)).letGo(self.allocator);
        _ = self.files.swapRemove(number);
    }

    fn onItsWay(self: *DownloadRelay, number: u64) error{Malformed}!*One {
        const one = self.files.getPtr(number) orelse return error.Malformed;
        return if (one.path == null) one else error.Malformed;
    }
};
