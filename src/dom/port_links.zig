//! Message ports whose two ends are in two processes (GitHub #691,
//! docs/research/a-process-for-each-page.md): between a page's process and the browser's, one
//! `PortLink` at either end.
//!
//! A pair of ports is a channel of its process (port_channels.zig). Where one of the two goes to
//! another process, a channel is made there too, and each of the two has a STAND-IN in the place
//! of the end that is elsewhere: what is posted to the stand-in is said to the other process,
//! under the name that the two processes have for the pair, and posted there to the port that it was
//! for. Neither port knows of it.
//!
//! One of the two processes is always the browser's. Two pages' processes that have one end each
//! speak through it: the channel there has two stand-ins, one for each page's process, and nobody
//! else in it. So a message goes two steps at most, however often its port was sent on:
//! - a port that a page's process made and sends goes under a new name (`WirePort.goes`);
//! - one that it had from the browser's process, and sends on, goes back under its name
//!   (`WirePort.returns`), and the browser's process gives it to whom it is sent to. What its page
//!   had been told and had not taken yet comes back behind it, one after the other, and with it
//!   what was on its way there; until the last of them is back nothing goes to the port's new
//!   place, so that they are heard in the order in which they were posted.
//!
//! An end that goes for good (`closed`) is told of once by each side: behind the last message
//! posted to it, as in one process. A page's process that ends lets all of its ports go.
//!
//! What a message has beside its text goes with it: the contents of its ArrayBuffers, its ports
//! and streams (which are ports), bitmaps, its Blobs (wire_blobs.zig). Shared memory and a compiled
//! WebAssembly module are one agent cluster's, so one process's: their hearer elsewhere has a
//! `messageerror`, as HTML 2.7.6 (StructuredDeserialize) says, and so has the hearer of a message
//! longer than `longest`.
//!
//! Firefox: each port has a name of its own for each time that it was sent, and the parent
//! process keeps what waits for the next one (dom/messagechannel/MessagePortService.cpp). WebKit
//! has the pairs' queues in the networking process, and a page's process takes from there
//! (WebCore/dom/messageports/MessagePortChannelRegistry.cpp). Chrome's are Mojo's pipes: the two processes speak without the browser's (mojo/core/ports/node.cc, whose proxies tell the
//! others when they can be left out). The browser's process between them costs one step more, and
//! it is what notices that a page's process went, and has the port's place meanwhile.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const ipc = @import("ipc");
const runtime = @import("runtime");
const image_bitmaps = @import("image_bitmaps.zig");
const port_channels = @import("port_channels.zig");
const wire_blobs = @import("wire_blobs.zig");
const Channel = port_channels.Channel;
const End = port_channels.End;
const PortMessage = port_channels.PortMessage;
const TransferDataHolder = port_channels.TransferDataHolder;

const log = std.log.scoped(.port_links);

/// How long a message may be, all of it, to go to another process.
pub const longest = wire_blobs.longest;

/// What either process says of the names that the two have. (Public, as `WireHolder` is, for the
/// tests that say what no page's process does.)
pub const Words = union(enum) {
    /// For the port that the hearer has under `name`.
    message: struct { name: u64, message: WireMessage },
    /// The sayer's end of the pair is gone, or was told that it is alone: nothing comes any more,
    /// and nothing is heard. The hearer says `forgotten`, unless it has said this too.
    closed: u64,
    /// The hearer may forget the name as well: nobody says anything of it any more.
    forgotten: u64,
    /// (From a page's process.) A message for a port that has gone back.
    returned: struct { name: u64, message: WireMessage },
};

/// A port that goes to the other process, in something that is said there.
pub const WirePort = union(enum) {
    /// The sayer has the other end of the pair, and this name for the one that goes.
    goes: u64,
    /// (From a page's process.) It came from the hearer, under this name, and its page took the
    /// first `taken` of the messages that it was told.
    returns: struct { name: u64, taken: u64 },
};

/// A message as another process has it. `PortLink.unpack`.
pub const WireMessage = struct {
    serialized: []const u8,
    primitive: ?PortMessage.Primitive,
    array_buffers: []const []const u8,
    holders: []const WireHolder,
    blobs: []const wire_blobs.WireBlob,
};

pub const WireHolder = union(enum) {
    message_port: WirePort,
    readable_stream: WirePort,
    writable_stream: WirePort,
    transform_stream: struct { readable: WirePort, writable: WirePort },
    image_bitmap: WireBitmap,
    offscreen_canvas: WireCanvas,
};

const WireBitmap = struct {
    width: u32,
    height: u32,
    alpha: @FieldType(image_bitmaps.Bitmap, "alpha"),
    origin_clean: bool,
    pixels: []const u8,

    pub fn wireCheck(self: *const WireBitmap) bool {
        return self.pixels.len == @as(u128, self.width) * self.height * 4;
    }
};

const WireCanvas = struct {
    width: u64,
    height: u64,
    language: ?[]const u8,
    direction: image_bitmaps.CanvasHolder.Direction,
};

/// One process's end of what it has with the other: any thread.
pub const PortLink = struct {
    /// Thread-safe, and that of the channels that are made here.
    allocator: Allocator,
    /// A reference: what is posted once it is over goes nowhere.
    channel: *ipc.Channel,
    /// One for whoever made it, and one for each end that its name stands for.
    refs: std.atomic.Value(u32) = .init(1),
    /// Protects what follows, and with it the order of what is said: a name's messages, its end,
    /// and what a port goes with. Taken before a channel's own lock. Nothing is freed under it that
    /// may have an end in it.
    mutex: std.Io.Mutex = .init,
    places: std.AutoArrayHashMapUnmanaged(u64, Place) = .empty,
    last_name: u64 = 0,
    is_over: bool = false,

    const Place = struct {
        state: State = .stands_in,
        /// Of `stands_in` and `coming_back`.
        end: ?*End = null,
        /// (The browser's.) How many messages were said under this name; those that are missing,
        /// once it is `coming_back`.
        said: u64 = 0,
        /// (A page's.) How many were heard.
        heard: u64 = 0,

        const State = enum {
            /// `end` stands for the port that the other process has.
            stands_in,
            /// `closed` was said, and its answer has not come.
            closed,
            /// (A page's.) The port went back, and its last word has not come.
            went_back,
            /// (The browser's.) The port is back, in `end` (a reference to its channel): what it
            /// had not taken is on its way.
            coming_back,
        };
    };

    const far_steps: port_channels.Far.Steps = .{ .retain = retainFar, .release = releaseFar, .attend = attend };

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*PortLink {
        const self = try allocator.create(PortLink);
        self.* = .{ .allocator = allocator, .channel = channel.retain() };
        channel.listen(.ports, .{ .context = self, .heard = heard, .over = over });
        return self;
    }

    /// Its maker's reference. Once the channel runs no more, or before it ever has.
    pub fn release(self: *PortLink) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        invariant.assert(self.places.count() == 0 or self.is_over, @src());
        self.places.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    /// The other process has gone, and its channel runs no more. A port whose other end was
    /// there has the link until it goes too.
    pub const destroy = release;

    fn retainFar(link: *anyopaque) void {
        const self: *PortLink = @ptrCast(@alignCast(link));
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    fn releaseFar(link: *anyopaque) void {
        const self: *PortLink = @ptrCast(@alignCast(link));
        self.release();
    }

    fn lock(self: *PortLink) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *PortLink) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// A name of this side's half: the other one never gives the same.
    fn newName(self: *PortLink) u64 {
        self.last_name += 2;
        return self.last_name + @intFromBool(self.channel.side == .browser);
    }

    fn isTheirs(self: *const PortLink, name: u64) bool {
        return name % 2 == @intFromBool(self.channel.side == .page) and name != 0;
    }

    // ------------------------------------------------------------------
    // Saying
    // ------------------------------------------------------------------

    /// To say something that has ports or messages in it, to any service of the other process:
    /// between this and `Parcel.close` nobody else says anything of the ports. What is packed is
    /// said once, in between, and what the ports wait for goes behind it.
    pub fn parcel(self: *PortLink) Parcel {
        self.lock();
        return .{ .link = self, .arena_state = .init(self.allocator) };
    }

    /// (`Far.Steps`.) Something waits at the end named `name`, or it is alone.
    fn attend(link: *anyopaque, name: u64) void {
        const self: *PortLink = @ptrCast(@alignCast(link));
        var its = self.parcel();
        defer its.close();
        its.attend(name) catch its.giveUp();
    }

    /// No memory for what has to be said: the two ends would go on with two pictures.
    fn noMemory(self: *PortLink) void {
        log.err("no memory for what a port says to the other process", .{});
        self.channel.close();
    }

    // ------------------------------------------------------------------
    // Hearing: the channel's thread
    // ------------------------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, said: ipc.Message) ipc.wire.Error!void {
        const self: *PortLink = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        switch (try ipc.wire.decode(said.bytes, arena.allocator(), Words)) {
            .message => |its| try self.hearMessage(its.name, &its.message),
            .returned => |its| try self.hearReturned(its.name, &its.message),
            .closed => |name| try self.hearClosed(name),
            .forgotten => |name| try self.hearForgotten(name),
        }
    }

    /// The other process says what no such process says; a page's process hears the browser's in any
    /// case.
    fn strange(self: *const PortLink) ipc.wire.Error!void {
        if (self.channel.side == .browser) return error.Malformed;
    }

    fn hearMessage(self: *PortLink, name: u64, wired: *const WireMessage) ipc.wire.Error!void {
        const message = try self.unpack(wired);
        self.lock();
        const place = self.places.getPtr(name) orelse {
            self.unlock();
            message.destroy();
            return self.strange();
        };
        switch (place.state) {
            .stands_in => {
                const end = place.end.?;
                if (self.channel.side == .page) {
                    // Counted with its port's queue: the port may be on its way out
                    // (`Parcel.port`).
                    place.heard += 1;
                    const kept = end.offer(message);
                    self.unlock();
                    if (!kept) message.destroy();
                } else {
                    // Its port may be another link's, which this one's lock is not held for.
                    end.channel.retain();
                    self.unlock();
                    end.post(message);
                    end.channel.release();
                }
            },
            .closed => {
                self.unlock();
                message.destroy();
            },
            .went_back => {
                self.unlock();
                var its = self.parcel();
                defer its.close();
                its.sayReturned(name, message) catch its.giveUp();
            },
            .coming_back => {
                self.unlock();
                message.destroy();
                return error.Malformed;
            },
        }
    }

    fn hearReturned(self: *PortLink, name: u64, wired: *const WireMessage) ipc.wire.Error!void {
        if (self.channel.side == .page) return;
        const message = try self.unpack(wired);
        self.lock();
        const place = self.places.getPtr(name) orelse {
            self.unlock();
            message.destroy();
            return error.Malformed;
        };
        if (place.state != .coming_back) {
            self.unlock();
            message.destroy();
            return error.Malformed;
        }
        const end = place.end.?;
        place.said -= 1;
        const was_last = place.said == 0;
        if (was_last) _ = self.places.swapRemove(name);
        self.unlock();
        if (!end.putBack(message)) message.destroy();
        if (was_last) end.channel.release();
    }

    fn hearClosed(self: *PortLink, name: u64) ipc.wire.Error!void {
        self.lock();
        const place = self.places.getPtr(name) orelse {
            self.unlock();
            return self.strange();
        };
        const end = place.end;
        switch (place.state) {
            .stands_in => {
                _ = self.places.swapRemove(name);
                self.say(.{ .forgotten = name }) catch self.noMemory();
                self.unlock();
                end.?.discard();
            },
            .closed => {
                _ = self.places.swapRemove(name);
                self.unlock();
            },
            // The answer to what this process said of it comes.
            .went_back => self.unlock(),
            .coming_back => {
                self.unlock();
                return error.Malformed;
            },
        }
    }

    fn hearForgotten(self: *PortLink, name: u64) ipc.wire.Error!void {
        self.lock();
        defer self.unlock();
        const place = self.places.getPtr(name) orelse return self.strange();
        switch (place.state) {
            .closed, .went_back => _ = self.places.swapRemove(name),
            .stands_in, .coming_back => return self.strange(),
        }
    }

    /// The other process has gone.
    fn over(context: *anyopaque, _: *ipc.Channel) void {
        const self: *PortLink = @ptrCast(@alignCast(context));
        self.lock();
        self.is_over = true;
        var places = self.places;
        self.places = .empty;
        self.unlock();
        defer places.deinit(self.allocator);
        for (places.values()) |place| {
            const end = place.end orelse continue;
            if (place.state == .stands_in) {
                end.discard();
                continue;
            }
            const channel = end.channel;
            end.putNoneBack();
            channel.release();
        }
    }

    // ------------------------------------------------------------------
    // Unpacking: the channel's thread, for any service of it
    // ------------------------------------------------------------------

    /// The port that something said has: OWNED by the caller, whose it is to give to a realm, to
    /// send on, or to discard.
    pub fn unpackPort(self: *PortLink, wired: WirePort) ipc.wire.Error!*End {
        return switch (wired) {
            .goes => |name| self.come(name),
            .returns => |its| self.comeBack(its.name, its.taken),
        };
    }

    fn come(self: *PortLink, name: u64) ipc.wire.Error!*End {
        if (!self.isTheirs(name)) return error.Malformed;
        const made = try Channel.create(self.allocator);
        const its = made.end(0);
        const stand_in = made.end(1);
        const kept = kept: {
            self.lock();
            defer self.unlock();
            const slot = self.places.getOrPut(self.allocator, name) catch break :kept error.OutOfMemory;
            if (slot.found_existing) break :kept error.Malformed;
            slot.value_ptr.* = .{ .end = stand_in };
            stand_in.giveToFar(.{ .link = self, .name = name, .steps = &far_steps });
            stand_in.enableFar();
            break :kept {};
        };
        kept catch |err| {
            its.discard();
            stand_in.discard();
            return err;
        };
        return its;
    }

    fn comeBack(self: *PortLink, name: u64, taken: u64) ipc.wire.Error!*End {
        if (self.channel.side == .page) return error.Malformed;
        // For a pair that has ended here meanwhile: its port still has what it was told.
        const alone = try Channel.create(self.allocator);
        self.lock();
        const place = self.places.getPtr(name);
        const missing: ?u32 = if (place) |its| switch (its.state) {
            .stands_in, .closed => if (std.math.sub(u64, its.said, taken)) |left| std.math.cast(u32, left) else |_| null,
            .went_back, .coming_back => null,
        } else null;
        if (missing == null) {
            self.unlock();
            alone.end(0).discard();
            alone.end(1).discard();
            return error.Malformed;
        }
        const its = place.?;
        const was_closed = its.state == .closed;
        const end = if (was_closed) alone.end(0) else its.end.?;
        end.takeFromFar(missing.?);
        if (missing.? == 0) {
            _ = self.places.swapRemove(name);
        } else {
            its.* = .{ .state = .coming_back, .end = end, .said = missing.? };
            end.channel.retain();
        }
        self.say(.{ .forgotten = name }) catch self.noMemory();
        self.unlock();
        alone.end(1).discard();
        if (!was_closed) alone.end(0).discard();
        return end;
    }

    /// The message that something said has: OWNED by the caller.
    pub fn unpack(self: *PortLink, wired: *const WireMessage) ipc.wire.Error!*PortMessage {
        const allocator = self.allocator;
        const holders = try allocator.alloc(TransferDataHolder, wired.holders.len);
        var made: usize = 0;
        errdefer {
            for (holders[0..made]) |holder| holder.discard();
            allocator.free(holders);
        }
        for (holders, wired.holders) |*holder, *its| {
            holder.* = try self.unpackHolder(its);
            made += 1;
        }
        const serialized = try allocator.dupe(u8, wired.serialized);
        errdefer allocator.free(serialized);
        const buffers = try allocator.alloc([]u8, wired.array_buffers.len);
        var copied: usize = 0;
        errdefer {
            for (buffers[0..copied]) |contents| allocator.free(contents);
            allocator.free(buffers);
        }
        for (buffers, wired.array_buffers) |*contents, its| {
            contents.* = try allocator.dupe(u8, its);
            copied += 1;
        }
        const attachments = try wire_blobs.WireBlob.attach(wired.blobs, allocator);
        errdefer if (attachments) |its| its.release();
        const message = try allocator.create(PortMessage);
        message.* = .{ .allocator = allocator, .serialized = serialized, .primitive = wired.primitive, .array_buffers = buffers, .attachments = attachments, .holders = holders };
        return message;
    }

    fn unpackHolder(self: *PortLink, wired: *const WireHolder) ipc.wire.Error!TransferDataHolder {
        switch (wired.*) {
            .message_port => |port| return .{ .message_port = try self.unpackPort(port) },
            .readable_stream => |port| return .{ .readable_stream = try self.unpackPort(port) },
            .writable_stream => |port| return .{ .writable_stream = try self.unpackPort(port) },
            .transform_stream => |sides| {
                const readable = try self.unpackPort(sides.readable);
                errdefer readable.discard();
                return .{ .transform_stream = .{ .readable = readable, .writable = try self.unpackPort(sides.writable) } };
            },
            .image_bitmap => |its| {
                const bitmap = try image_bitmaps.Bitmap.create(self.allocator, its.width, its.height);
                @memcpy(bitmap.pixels, its.pixels);
                bitmap.alpha = its.alpha;
                bitmap.origin_clean = its.origin_clean;
                return .{ .image_bitmap = bitmap };
            },
            .offscreen_canvas => |its| {
                // (`clone` copies the language.)
                const said: image_bitmaps.CanvasHolder = .{ .allocator = self.allocator, .width = its.width, .height = its.height, .language = if (its.language) |language| @constCast(language) else null, .direction = its.direction };
                return .{ .offscreen_canvas = try said.clone(self.allocator) };
            },
        }
    }

    /// The lock held. False from the channel - it is over - is no news: `over` comes, or has.
    fn say(self: *PortLink, words: Words) Allocator.Error!void {
        var writer: ipc.wire.Writer = .init(self.allocator);
        defer writer.deinit();
        try writer.put(Words, words);
        _ = self.channel.send(.ports, writer.bytes.items);
    }
};

/// What is packed for the other process, under the link's lock (`PortLink.parcel`).
pub const Parcel = struct {
    link: *PortLink,
    /// The wire forms' that were made here: valid until the next one is said, or `close`.
    arena_state: std.heap.ArenaAllocator,
    /// The names of ports that were packed: what waits for them follows.
    gone: std.ArrayListUnmanaged(u64) = .empty,
    /// What ports had not taken that went back.
    waiting: std.ArrayListUnmanaged(struct { name: u64, allocator: Allocator, messages: std.ArrayListUnmanaged(*PortMessage) }) = .empty,
    /// What was packed, until it was said: the wire forms borrow of it. No end is in these.
    messages: std.ArrayListUnmanaged(*PortMessage) = .empty,
    bitmaps: std.ArrayListUnmanaged(TransferDataHolder) = .empty,
    /// Let go once the lock is: the ends of pairs that were given back, and what could not be packed.
    ends: std.ArrayListUnmanaged(*End) = .empty,
    unpacked: std.ArrayListUnmanaged(*PortMessage) = .empty,

    /// For the wire form of what is said around a message.
    pub fn arena(self: *Parcel) Allocator {
        return self.arena_state.allocator();
    }

    /// `end`, which no port has: taken, whatever happens. OutOfMemory: `giveUp`.
    pub fn port(self: *Parcel, end: *End) Allocator.Error!WirePort {
        self.room(1) catch |err| {
            // Nothing was said of it: it goes as the rest does. (There is no list for it.)
            self.link.unlock();
            end.discard();
            self.link.lock();
            return err;
        };
        return self.portInRoom(end);
    }

    /// Room for `ports` more of them: nothing fails then between two that go together.
    fn room(self: *Parcel, ports: usize) Allocator.Error!void {
        const allocator = self.link.allocator;
        try self.link.places.ensureUnusedCapacity(allocator, ports);
        try self.gone.ensureUnusedCapacity(allocator, ports);
        try self.waiting.ensureUnusedCapacity(allocator, ports);
        try self.ends.ensureUnusedCapacity(allocator, 2 * ports);
    }

    fn portInRoom(self: *Parcel, end: *End) WirePort {
        const link = self.link;
        if (link.is_over) {
            // Nobody hears of it, and nobody would let it go.
            self.ends.appendAssumeCapacity(end);
            return .{ .goes = 0 };
        }
        // (Its name may be forgotten: its other end closed, and the thread that heard so is about to let go of the
        // stand-in. It goes as one of this process does, and hears then that it is alone.)
        if (link.channel.side == .page) if (end.peerNameOf(link)) |name| if (link.places.getPtr(name)) |place| {
            const messages = end.takeWaiting();
            self.waiting.appendAssumeCapacity(.{ .name = name, .allocator = end.channel.allocator, .messages = messages });
            self.ends.appendAssumeCapacity(place.end.?);
            self.ends.appendAssumeCapacity(end);
            const taken = place.heard - messages.items.len;
            place.* = .{ .state = .went_back };
            return .{ .returns = .{ .name = name, .taken = taken } };
        };
        const name = link.newName();
        end.giveToFar(.{ .link = link, .name = name, .steps = &PortLink.far_steps });
        link.places.putAssumeCapacityNoClobber(name, .{ .end = end });
        self.gone.appendAssumeCapacity(name);
        return .{ .goes = name };
    }

    /// `its` (taken, whatever happens) as the other process has it. OutOfMemory: `giveUp`.
    pub fn message(self: *Parcel, its: *PortMessage) Allocator.Error!WireMessage {
        return self.packed_(its) catch |err| {
            self.letGo(its);
            return err;
        };
    }

    fn packed_(self: *Parcel, its: *PortMessage) Allocator.Error!WireMessage {
        const allocator = self.link.allocator;
        const holders = try self.arena().alloc(WireHolder, its.holders.len);
        try self.messages.ensureUnusedCapacity(allocator, 1);
        try self.bitmaps.ensureUnusedCapacity(allocator, its.holders.len);
        try self.room(2 * its.holders.len);
        const wired = try contentsOf(self.arena(), its);

        // From here on nothing fails: its ends go.
        const held = its.takeHolders();
        defer its.allocator.free(held);
        for (holders, held) |*out, holder| out.* = switch (holder) {
            .message_port => |end| .{ .message_port = self.portInRoom(end) },
            .readable_stream => |end| .{ .readable_stream = self.portInRoom(end) },
            .writable_stream => |end| .{ .writable_stream = self.portInRoom(end) },
            .transform_stream => |sides| .{ .transform_stream = .{ .readable = self.portInRoom(sides.readable), .writable = self.portInRoom(sides.writable) } },
            .image_bitmap => |bitmap| bitmap: {
                self.bitmaps.appendAssumeCapacity(holder);
                break :bitmap .{ .image_bitmap = .{ .width = bitmap.width, .height = bitmap.height, .alpha = bitmap.alpha, .origin_clean = bitmap.origin_clean, .pixels = bitmap.pixels } };
            },
            .offscreen_canvas => |canvas| canvas: {
                self.bitmaps.appendAssumeCapacity(holder);
                break :canvas .{ .offscreen_canvas = .{ .width = canvas.width, .height = canvas.height, .language = canvas.language, .direction = canvas.direction } };
            },
        };
        self.messages.appendAssumeCapacity(its);
        return .{ .serialized = wired.serialized, .primitive = wired.primitive, .array_buffers = wired.array_buffers, .holders = holders, .blobs = wired.blobs };
    }

    /// The rest of a message. One that no other process can read has no text, and no realm reads
    /// that: a `messageerror`.
    fn contentsOf(wire_arena: Allocator, its: *const PortMessage) Allocator.Error!WireMessage {
        const unreadable: WireMessage = .{ .serialized = "", .primitive = null, .array_buffers = &.{}, .holders = &.{}, .blobs = &.{} };
        if (its.shared_memory != null) return unreadable;
        var length = its.byteSize();
        for (its.holders) |holder| if (holder == .image_bitmap) {
            length +|= holder.image_bitmap.pixels.len;
        };
        if (length > longest) return unreadable;
        const blobs = try wire_blobs.WireBlob.allOf(wire_arena, its.attachments, longest - length) orelse return unreadable;
        return .{ .serialized = its.serialized, .primitive = its.primitive, .array_buffers = its.array_buffers, .holders = &.{}, .blobs = blobs };
    }

    /// It was not packed, and may have ends in it.
    fn letGo(self: *Parcel, its: *PortMessage) void {
        self.unpacked.append(self.link.allocator, its) catch {
            self.link.unlock();
            its.destroy();
            self.link.lock();
        };
    }

    /// The memory for something was not there: the channel ends with it.
    pub fn giveUp(self: *Parcel) void {
        self.link.noMemory();
    }

    /// All that waits at the end named `name` goes, and that it is alone, if it is.
    fn attend(self: *Parcel, name: u64) Allocator.Error!void {
        const link = self.link;
        while (true) {
            const place = link.places.getPtr(name) orelse return;
            if (place.state != .stands_in) return;
            switch (place.end.?.takeFar()) {
                .nothing => return,
                .message => |its| {
                    place.said += 1;
                    const wired = try self.message(its);
                    try link.say(.{ .message = .{ .name = name, .message = wired } });
                    self.wasSaid();
                },
                .alone => {
                    try self.ends.ensureUnusedCapacity(link.allocator, 1);
                    self.ends.appendAssumeCapacity(place.end.?);
                    place.* = .{ .state = .closed, .said = place.said };
                    return link.say(.{ .closed = name });
                },
            }
        }
    }

    fn sayReturned(self: *Parcel, name: u64, its: *PortMessage) Allocator.Error!void {
        const wired = try self.message(its);
        try self.link.say(.{ .returned = .{ .name = name, .message = wired } });
        self.wasSaid();
    }

    /// What was packed has been said: nothing borrows of it any more.
    fn wasSaid(self: *Parcel) void {
        for (self.messages.items) |its| its.destroy();
        self.messages.clearRetainingCapacity();
        for (self.bitmaps.items) |its| its.discard();
        self.bitmaps.clearRetainingCapacity();
        _ = self.arena_state.reset(.{ .retain_with_limit = 64 * 1024 });
    }

    /// What was packed has been said, if it was to be: what waits for its ports follows, and the
    /// lock is let go.
    pub fn close(self: *Parcel) void {
        const link = self.link;
        const allocator = link.allocator;
        self.wasSaid();
        while (true) {
            if (self.waiting.pop()) |its| {
                var messages = its.messages;
                defer messages.deinit(its.allocator);
                for (messages.items) |one| self.sayReturned(its.name, one) catch self.giveUp();
            } else if (self.gone.pop()) |name| {
                const place = link.places.getPtr(name) orelse continue;
                if (place.state != .stands_in) continue;
                place.end.?.enableFar();
                self.attend(name) catch self.giveUp();
            } else break;
        }
        link.unlock();
        for (self.unpacked.items) |its| its.destroy();
        for (self.ends.items) |end| end.discard();
        self.unpacked.deinit(allocator);
        self.ends.deinit(allocator);
        self.gone.deinit(allocator);
        self.waiting.deinit(allocator);
        self.messages.deinit(allocator);
        self.bitmaps.deinit(allocator);
        self.arena_state.deinit();
    }
};
