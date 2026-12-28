//! Blob URLs of pages in processes of their own (GitHub #691,
//! docs/research/a-process-for-each-page.md). The blob URL store is the user agent's (File API
//! 8.1), and a page's process has the part of it that its own environments made
//! (file.BlobURLStore): their data stays there. The browser's process knows whose each URL is
//! (`Index`), and gets its data for a page of another process that asks for it.
//!
//! - A URL that is made costs one message, and so does one that goes.
//! - A URL that a process does not know is asked for, and the thread waits: the entry is
//!   captured as the URL is parsed, and is its URL's from then on, revoked or not (URL 4.1). Its
//!   data comes in pieces of `piece`, through the browser's process, and is a copy.
//! - `revokeObjectURL` in another process of the same partition removes the entry where it is.
//! - A process that ends takes its URLs with it, as the end of their environments does.
//!
//! Chrome keeps the data of every Blob in the browser process, made there as script makes it
//! (storage/browser/blob/blob_registry_impl.cc), and its URLs (blob_url_registry.cc). Firefox:
//! BlobURLProtocolHandler's table in the parent process, told to each content process
//! (dom/file/uri/BlobURLProtocolHandler.cpp, BroadcastBlobURLRegistration). WebKit:
//! BlobRegistryImpl in the networking process. The data stays with its page here, for most of
//! it never leaves: a picture that a page made, a worker's script.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const file = @import("file");
const BlobURLStore = file.BlobURLStore;
const Others = file.OtherBlobURLs;

/// How much of a blob one message has at most.
const piece: usize = 4 << 20;
/// No blob URL that was made is longer: an origin and a UUID. What script calls one may be.
const longest_url: usize = 64 << 10;

const Key = struct { storage_key: []const u8, origin_nonce: ?u128 };

const FromPage = union(enum) {
    made: struct { uuid: []const u8, key: Key },
    /// It was revoked, or its environment ended.
    gone: []const u8,
    /// Another process's, by its URL.
    revoke: struct { url: []const u8, storage_key: []const u8 },
    /// A call, for a URL of another process: a bool.
    has: []const u8,
    /// A call: `?Piece`, from `offset` on.
    find: struct { url: []const u8, offset: u64 },
    /// The answer to `FromBrowser.want`. Null: there is no such URL any more, or it cannot be
    /// read.
    piece: struct { ticket: u64, its: ?Piece },
};

const FromBrowser = union(enum) {
    /// Another process's page asks for a URL of this one.
    want: struct { ticket: u64, uuid: []const u8, offset: u64 },
    revoke: struct { url: []const u8, storage_key: []const u8 },
};

const Piece = struct {
    key: Key,
    mime_type: []const u8,
    /// Of the whole blob.
    size: u64,
    bytes: []const u8,
};

/// The page's end: the other processes' part of its `BlobURLStore` (`BlobURLStore.others`).
pub const BlobURLChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    others: Others,
    /// Whose URLs these are, once a Browser has them (`serve`). BORROWED: it is there as long
    /// as the channel runs.
    store: std.atomic.Value(?*BlobURLStore) = .init(null),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*BlobURLChannel {
        const self = try allocator.create(BlobURLChannel);
        self.* = .{ .allocator = allocator, .channel = channel, .others = .{ .context = self, .made = made, .gone = gone, .revoke = revoke, .has = has, .find = find } };
        channel.listen(.blob_urls, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the store.
    pub fn destroy(self: *BlobURLChannel) void {
        self.allocator.destroy(self);
    }

    /// `store` is one of several from now on. Before there is a URL in it.
    pub fn serve(self: *BlobURLChannel, store: *BlobURLStore) void {
        store.others = &self.others;
        self.store.store(store, .release);
    }

    fn tell(context: *anyopaque, said: FromPage) void {
        const self: *BlobURLChannel = @ptrCast(@alignCast(context));
        _ = self.channel.tell(.blob_urls, FromPage, said);
    }

    fn made(context: *anyopaque, uuid: []const u8, storage_key: []const u8, origin_nonce: ?u128) void {
        tell(context, .{ .made = .{ .uuid = uuid, .key = .{ .storage_key = storage_key, .origin_nonce = origin_nonce } } });
    }

    fn gone(context: *anyopaque, uuid: []const u8) void {
        tell(context, .{ .gone = uuid });
    }

    fn revoke(context: *anyopaque, url: []const u8, storage_key: []const u8) void {
        if (url.len > longest_url) return;
        tell(context, .{ .revoke = .{ .url = url, .storage_key = storage_key } });
    }

    fn has(context: *anyopaque, url: []const u8) bool {
        const self: *BlobURLChannel = @ptrCast(@alignCast(context));
        if (url.len > longest_url) return false;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        return self.channel.ask(.blob_urls, FromPage, .{ .has = url }, bool, arena.allocator()) catch false;
    }

    fn find(context: *anyopaque, url: []const u8, allocator: Allocator) Allocator.Error!?Others.Found {
        const self: *BlobURLChannel = @ptrCast(@alignCast(context));
        if (url.len > longest_url) return null;
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        while (true) {
            var arena: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena.deinit();
            const its = (self.channel.ask(.blob_urls, FromPage, .{ .find = .{ .url = url, .offset = bytes.items.len } }, ?Piece, arena.allocator()) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Its process has gone, or this one's browser: there is no such URL.
                error.Gone, error.Refused => return null,
            }) orelse return null;
            try bytes.appendSlice(allocator, its.bytes);
            if (bytes.items.len < its.size) {
                if (its.bytes.len == 0) return null;
                continue;
            }
            const storage_key = try allocator.dupe(u8, its.key.storage_key);
            errdefer allocator.free(storage_key);
            const whole = try bytes.toOwnedSlice(allocator);
            errdefer allocator.free(whole);
            return .{ .blob = try .initTakingWithType(allocator, whole, its.mime_type), .storage_key = storage_key, .origin_nonce = its.key.origin_nonce };
        }
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *BlobURLChannel = @ptrCast(@alignCast(context));
        const store = self.store.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        switch (try ipc.wire.decode(message.bytes, arena.allocator(), FromBrowser)) {
            .want => |asked| tell(self, .{ .piece = .{ .ticket = asked.ticket, .its = pieceOf(store, arena.allocator(), asked.uuid, asked.offset) } }),
            .revoke => |its| store.revokeObjectURL(its.url, its.storage_key),
        }
    }

    fn pieceOf(store: *BlobURLStore, arena: Allocator, uuid: []const u8, offset: u64) ?Piece {
        const entry = store.entryOf(uuid) orelse return null;
        defer entry.release();
        const blob: *const file.BlobData = @ptrCast(@alignCast(entry.payload));
        return .{
            .key = .{ .storage_key = arena.dupe(u8, entry.storage_key) catch return null, .origin_nonce = entry.origin_nonce },
            .mime_type = arena.dupe(u8, blob.getType()) catch return null,
            .size = blob.size(),
            .bytes = blob.readRange(arena, offset, piece) catch return null,
        };
    }
};

/// The browser's: whose process each blob URL of a browser context is, and who waits for one.
pub const Index = struct {
    /// Each entry leaves with its process.
    pub const scope_owner = .profile;

    /// Thread-safe.
    allocator: Allocator,
    /// Protects all that follows, and is held as what it says is said: a relay is not let go
    /// meanwhile.
    mutex: std.Io.Mutex = .init,
    /// By the UUID, whose copy is OWNED, as the storage key is.
    entries: std.StringArrayHashMapUnmanaged(Entry) = .empty,
    waiting: std.AutoArrayHashMapUnmanaged(u64, Waiting) = .empty,
    last_ticket: u64 = 0,

    const Entry = struct { owner: *BlobURLRelay, storage_key: []u8 };
    const Waiting = struct { asks: *BlobURLRelay, call: ipc.CallId, owner: *BlobURLRelay };

    pub fn init(allocator: Allocator) Index {
        return .{ .allocator = allocator };
    }

    /// Every relay has gone.
    pub fn deinit(self: *Index) void {
        self.entries.deinit(self.allocator);
        self.waiting.deinit(self.allocator);
    }

    fn lock(self: *Index) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Index) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    fn removeAt(self: *Index, at: usize) void {
        const uuid = self.entries.keys()[at];
        const entry = self.entries.values()[at];
        self.entries.swapRemoveAt(at);
        self.allocator.free(uuid);
        self.allocator.free(entry.storage_key);
    }

    /// The entry of `url` (File API "resolve a blob URL": its fragment is none of it).
    fn placeOf(self: *const Index, url: []const u8) ?usize {
        const uuid = BlobURLStore.uuidOf(url) orelse return null;
        const at = self.entries.getIndex(uuid) orelse return null;
        return if (BlobURLStore.isURLOf(url, uuid, self.entries.values()[at].storage_key)) at else null;
    }
};

/// The browser's end, for one page's process: `index` is that of the page's browser context.
///
/// Whether the page may speak for the storage keys that it names, and is one that may have a
/// URL's data (the same partition, or a top-level navigation), is its record's to say once
/// there is one (fetch/network/relay.zig).
pub const BlobURLRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    index: *Index,
    channel: *ipc.Channel,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, index: *Index, channel: *ipc.Channel) Allocator.Error!*BlobURLRelay {
        const self = try allocator.create(BlobURLRelay);
        self.* = .{ .allocator = allocator, .index = index, .channel = channel.retain() };
        channel.listen(.blob_urls, .{ .context = self, .heard = heard });
        return self;
    }

    /// The page's process has gone: its URLs are none any more, and whoever waits for one hears
    /// that.
    pub fn destroy(self: *BlobURLRelay) void {
        {
            const index = self.index;
            index.lock();
            defer index.unlock();
            var i: usize = 0;
            while (i < index.entries.count()) {
                if (index.entries.values()[i].owner == self) index.removeAt(i) else i += 1;
            }
            i = 0;
            while (i < index.waiting.count()) {
                const one = index.waiting.values()[i];
                if (one.owner == self and one.asks != self) one.asks.channel.refuse(.blob_urls, one.call);
                if (one.owner == self or one.asks == self) index.waiting.swapRemoveAt(i) else i += 1;
            }
        }
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *BlobURLRelay = @ptrCast(@alignCast(context));
        const index = self.index;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = try ipc.wire.decode(message.bytes, arena.allocator(), FromPage);
        if ((said == .find or said == .has) != (message.call != null)) return error.Malformed;
        index.lock();
        defer index.unlock();
        switch (said) {
            .made => |its| {
                const uuid = try index.allocator.dupe(u8, its.uuid);
                errdefer index.allocator.free(uuid);
                const storage_key = try index.allocator.dupe(u8, its.key.storage_key);
                errdefer index.allocator.free(storage_key);
                const place = try index.entries.getOrPut(index.allocator, uuid);
                // A UUID of 122 random bits is nobody else's.
                if (place.found_existing) return error.Malformed;
                place.value_ptr.* = .{ .owner = self, .storage_key = storage_key };
            },
            .gone => |uuid| {
                const at = index.entries.getIndex(uuid) orelse return;
                if (index.entries.values()[at].owner == self) index.removeAt(at);
            },
            .revoke => |its| {
                // (File API 8.4: one of another partition is left alone. A URL with a fragment
                // is none that was made.)
                if (std.mem.indexOfScalar(u8, its.url, '#') != null) return;
                const at = index.placeOf(its.url) orelse return;
                const entry = index.entries.values()[at];
                if (!std.mem.eql(u8, entry.storage_key, its.storage_key)) return;
                entry.owner.tell(.{ .revoke = .{ .url = its.url, .storage_key = its.storage_key } });
                index.removeAt(at);
            },
            .has => |url| self.channel.answerWith(.blob_urls, message.call.?, bool, index.placeOf(url) != null),
            .find => |its| {
                const at = index.placeOf(its.url) orelse return self.channel.answerWith(.blob_urls, message.call.?, ?Piece, null);
                const owner = index.entries.values()[at].owner;
                index.last_ticket += 1;
                const ticket = index.last_ticket;
                index.waiting.put(index.allocator, ticket, .{ .asks = self, .call = message.call.?, .owner = owner }) catch return self.channel.refuse(.blob_urls, message.call.?);
                owner.tell(.{ .want = .{ .ticket = ticket, .uuid = index.entries.keys()[at], .offset = its.offset } });
            },
            .piece => |its| {
                const one = index.waiting.get(its.ticket) orelse return;
                if (one.owner != self) return error.Malformed;
                _ = index.waiting.swapRemove(its.ticket);
                one.asks.channel.answerWith(.blob_urls, one.call, ?Piece, its.its);
            },
        }
    }

    fn tell(self: *BlobURLRelay, said: FromBrowser) void {
        _ = self.channel.tell(.blob_urls, FromBrowser, said);
    }
};
