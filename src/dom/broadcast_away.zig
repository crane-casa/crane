//! BroadcastChannels of pages in different processes (GitHub #691,
//! docs/research/a-process-for-each-page.md): a message goes from the page's process to the
//! browser's, and from there to each other one that has a channel of that name and storage key.
//!
//! A page's process says which names it has a channel for, and hears messages for no others:
//! they are another site's. All of a process's messages, and all else that it says and hears,
//! go one behind the other on one stream. So a page that writes to localStorage and then says
//! so in a message is heard by another one in that order, and a page that has heard of
//! another's new channel, by whatever way, reaches it with its next message.
//!
//! What a message may have beside its text (`WireMessage`):
//! - shared memory is of one agent cluster, so of one process: its hearers elsewhere have a
//!   `messageerror`, as HTML 2.7.6 (StructuredDeserialize, a SharedArrayBuffer) says;
//! - the data of a Blob that is a file of the disk is read as the message is posted, for the
//!   other process has no way to that file. One process reads it where its Blob is read.
//!   A file that cannot be read, and a message longer than `longest`, is a `messageerror`.
//!
//! Chrome's renderers say it to the browser process too, whose BroadcastChannelProvider sends
//! it to each connection of that name but its own (content/browser/broadcast_channel/
//! broadcast_channel_service.cc); a Blob is there as a handle to the browser process's
//! storage. Firefox: BroadcastChannelParent and BroadcastChannelService in the parent process
//! (dom/broadcastchannel/), a Blob as an IPCBlob. WebKit:
//! NetworkBroadcastChannelRegistry in the networking process, which refuses a message with a
//! Blob that it cannot take (Source/WebKit/NetworkProcess/).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const file = @import("file");
const runtime = @import("runtime");
const broadcast_channels = @import("broadcast_channels.zig");
const blob_bytes = @import("blob_bytes.zig");
const Registry = broadcast_channels.Registry;
const Hearer = broadcast_channels.Hearer;
const Message = broadcast_channels.Message;

const log = std.log.scoped(.broadcast_channel);

/// How long a message may be, all of it, to go to another process: a quarter of what may wait
/// for a page's process that does not read (`ipc.Channel`), so that one message cuts none off.
pub const longest: usize = 128 << 20;
/// And a channel's name: one longer than that is its process's own.
const longest_name: usize = 16 << 20;

const Named = struct { name: []const u8, storage_key: []const u8 };

const FromPage = union(enum) {
    /// The process has a channel of this name now.
    open: Named,
    /// It has none any more.
    closed: Named,
    said: Said,
};

/// What is said to channels of a name: both ways.
const Said = struct { to: Named, message: WireMessage };

const WireMessage = struct {
    serialized: []const u8,
    origin: []const u8,
    blobs: []const WireBlob,
    is_unreadable: bool,

    /// `message` as another process has it. The arena's.
    fn of(arena: Allocator, message: *const Message) Allocator.Error!WireMessage {
        const unreadable: WireMessage = .{ .serialized = "", .origin = message.origin, .blobs = &.{}, .is_unreadable = true };
        if (message.is_unreadable or message.shared_memory != null) return unreadable;
        var length: u64 = message.serialized.len;
        const attached: []const runtime.SerializedAttachments.Entry = if (message.attachments) |its| its.items.items else &.{};
        // Asked before a byte is read.
        for (attached) |entry| {
            if (entry.tag != runtime.SerializedAttachments.blob_tag) return unreadable;
            length +|= dataOf(entry).size();
        }
        if (length > longest) return unreadable;
        const blobs = try arena.alloc(WireBlob, attached.len);
        for (blobs, attached) |*blob, entry| {
            const data = dataOf(entry);
            const bytes = data.materialize(arena) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NotFoundError, error.NotReadableError => return unreadable,
            };
            blob.* = .{ .bytes = bytes, .mime_type = data.mime_type };
        }
        return .{ .serialized = message.serialized, .origin = message.origin, .blobs = blobs, .is_unreadable = false };
    }

    fn dataOf(entry: runtime.SerializedAttachments.Entry) *const file.BlobData {
        return @ptrCast(@alignCast(entry.ptr));
    }

    /// Say it to the channels of `to` in `registry`, for `source`.
    fn post(self: *const WireMessage, registry: *Registry, source: *const Hearer, to: Named) Allocator.Error!void {
        const attachments: ?*runtime.SerializedAttachments = if (self.blobs.len == 0) null else try .create(registry.allocator);
        defer if (attachments) |its| its.release();
        for (self.blobs) |blob| try blob_bytes.attach(attachments.?, blob.bytes, blob.mime_type);
        registry.post(.{ .hearer = source }, to.name, to.storage_key, &.{ .serialized = self.serialized, .origin = self.origin, .attachments = attachments, .is_unreadable = self.is_unreadable });
    }
};

const WireBlob = struct { bytes: []const u8, mime_type: []const u8 };

/// The page's end: what hears its process's `Registry`, and says to it what was posted in
/// another.
pub const BroadcastLink = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    hearer: Hearer,
    /// Whose channels these are, once a Browser has them (`serve`). BORROWED: it is there as
    /// long as the channel runs.
    registry: std.atomic.Value(?*Registry) = .init(null),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*BroadcastLink {
        const self = try allocator.create(BroadcastLink);
        self.* = .{ .allocator = allocator, .channel = channel, .hearer = .{ .context = self, .said = said, .noted = noted } };
        channel.listen(.broadcast_channel, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the registry.
    pub fn destroy(self: *BroadcastLink) void {
        self.allocator.destroy(self);
    }

    /// `registry` is one of several from now on. Before there is a channel in it.
    pub fn serve(self: *BroadcastLink, registry: *Registry) Allocator.Error!void {
        try registry.hear(&self.hearer);
        self.registry.store(registry, .release);
    }

    fn noted(context: *anyopaque, name: []const u8, storage_key: []const u8, is_open: bool) void {
        const self: *BroadcastLink = @ptrCast(@alignCast(context));
        if (name.len > longest_name) return;
        const named: Named = .{ .name = name, .storage_key = storage_key };
        _ = self.channel.tell(.broadcast_channel, FromPage, if (is_open) .{ .open = named } else .{ .closed = named });
    }

    fn said(context: *anyopaque, name: []const u8, storage_key: []const u8, message: *const Message) void {
        const self: *BroadcastLink = @ptrCast(@alignCast(context));
        if (name.len > longest_name) return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const wired = WireMessage.of(arena.allocator(), message) catch return log.warn("no memory for a message to other pages' processes", .{});
        _ = self.channel.tell(.broadcast_channel, FromPage, .{ .said = .{ .to = .{ .name = name, .storage_key = storage_key }, .message = wired } });
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *BroadcastLink = @ptrCast(@alignCast(context));
        const registry = self.registry.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const its = try ipc.wire.decode(message.bytes, arena.allocator(), Said);
        try its.message.post(registry, &self.hearer, its.to);
    }
};

/// The browser's end, for one page's process: `registry` is that of the page's browser context.
///
/// Whether the page may speak for the storage keys and the origin that it names is its record's
/// to say once there is one (fetch/network/relay.zig).
pub const BroadcastRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    registry: *Registry,
    channel: *ipc.Channel,
    hearer: Hearer,
    /// Under the registry's lock: what the process has a channel for, by `keyOf`. OWNED keys.
    names: std.StringArrayHashMapUnmanaged(void) = .empty,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, registry: *Registry, channel: *ipc.Channel) Allocator.Error!*BroadcastRelay {
        const self = try allocator.create(BroadcastRelay);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .registry = registry, .channel = channel.retain(), .hearer = .{ .context = self, .said = said } };
        errdefer channel.release();
        try registry.hear(&self.hearer);
        channel.listen(.broadcast_channel, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *BroadcastRelay) void {
        self.registry.stopHearing(&self.hearer);
        for (self.names.keys()) |name| self.allocator.free(name);
        self.names.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *BroadcastRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        switch (try ipc.wire.decode(message.bytes, arena, FromPage)) {
            .open => |named| {
                const key = try keyOf(arena, named.name, named.storage_key);
                self.registry.lock();
                defer self.registry.unlock();
                const place = try self.names.getOrPut(self.allocator, key);
                if (!place.found_existing) place.key_ptr.* = self.allocator.dupe(u8, key) catch |err| {
                    self.names.swapRemoveAt(place.index);
                    return err;
                };
            },
            .closed => |named| {
                const key = try keyOf(arena, named.name, named.storage_key);
                self.registry.lock();
                defer self.registry.unlock();
                if (self.names.fetchSwapRemove(key)) |kept| self.allocator.free(kept.key);
            },
            .said => |its| try its.message.post(self.registry, &self.hearer, its.to),
        }
    }

    /// (`Hearer.said`: under the registry's lock.)
    fn said(context: *anyopaque, name: []const u8, storage_key: []const u8, message: *const Message) void {
        const self: *BroadcastRelay = @ptrCast(@alignCast(context));
        if (self.names.count() == 0) return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const key = keyOf(arena.allocator(), name, storage_key) catch return;
        if (!self.names.contains(key)) return;
        const wired = WireMessage.of(arena.allocator(), message) catch return log.warn("no memory for a message to a page's process", .{});
        _ = self.channel.tell(.broadcast_channel, Said, .{ .to = .{ .name = name, .storage_key = storage_key }, .message = wired });
    }
};

/// (A serialized storage key has no zero byte in it.)
fn keyOf(allocator: Allocator, name: []const u8, storage_key: []const u8) Allocator.Error![]u8 {
    return std.mem.concat(allocator, u8, &.{ storage_key, "\x00", name });
}
