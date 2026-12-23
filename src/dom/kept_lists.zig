//! The live lists that a document remembers by what they were asked for: getElementsByTagName(), -TagNameNS() and -ClassName() of a node
//! and getElementsByName() of the document. The same call answers with the same object while it lives (DOM 4.2.6: "the same
//! HTMLCollection object may be returned as returned by an earlier call"; HTML 3.1.3 says it of getElementsByName()).
//!
//! A page asks for them in one of two ways: for some few of them again and again, `document.getElementsByClassName('row')` in a loop, and
//! then the look-up is the call; or for one of each element that it makes or comes to, as jQuery's `$(row).find('.cell')`, and then most
//! of what it asks for is not there, and is dropped before anybody asks for it again.
//!
//! So an entry is the list and a hash of what it is a list of, no more. The list itself says what it is a list of (`Asked`), and has to
//! have it anyway. It is remembered WEAKLY: its wrapper owns it, and one that ends tells nobody here. An entry whose list ended is no
//! list's from the pause of the collection that took the wrapper (live_collections.Link), and its place is free again when the table is
//! full: a full table is made anew with the lists that stand, as large as they need. So a call costs the same after a million lists as
//! after a thousand, and a list's end costs nothing here (GitHub #953: the table before this one was swept, and its places were never
//! free again).
//!
//! Blink and WebKit keep the lists with their node (core/dom/node_lists_node_data.h; dom/NodeRareData.h, NodeListsNodeData): a map in the
//! rare data of each node that was asked. Theirs is strong in Blink, where the collector frees a list and its node as one, and weak in
//! WebKit, whose list takes itself out as it ends. Gecko has one table of the process, keyed as this one is, and a list takes itself out
//! (dom/base/nsContentList.cpp, RemoveFromFuncStringHashtable). A strong one would keep a node that was taken out of the page, and its
//! tree, for as long as the document lives: the list holds its node by a count, and no count sees the ring.
const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const Allocator = std.mem.Allocator;
const attribute_values = @import("attribute_values.zig");
const call_text = @import("call_text.zig");
const CallText = call_text.CallText;
const Words = call_text.Words;
const NodeBase = @import("node_base.zig").NodeBase;
const PlaceTable = @import("place_table.zig").PlaceTable;

/// Which of DOM's and HTML's lists by argument one is: Blink's CollectionType and NodeListType in NodeListsNodeData's key.
pub const Kind = enum(u8) {
    /// getElementsByClassName().
    class_names,
    /// getElementsByTagName().
    qualified_name,
    /// getElementsByTagNameNS().
    namespace_local_name,
    /// getElementsByName(): a NodeList; the others are HTMLCollections.
    elements_by_name,
};

/// A name in a call: its bytes, and its words when they say all of it (`Words.most`).
pub const Name = struct {
    bytes: []const u8,
    words: Words,

    pub inline fn of(bytes: []const u8) Name {
        return .{ .bytes = bytes, .words = if (bytes.len <= Words.most) .of(bytes.ptr, bytes.len) else .{} };
    }

    pub inline fn ofText(text: *const CallText) Name {
        return .{ .bytes = text.bytes(), .words = text.words };
    }

    inline fn hash(self: Name) u64 {
        return if (self.bytes.len <= Words.most) self.words.hash(self.bytes.len) else attribute_values.hashOf(self.bytes);
    }
};

/// A name that a list keeps: in itself when it is short, as nearly every tag name and class is, and else in a block of its own.
pub const KeptName = struct {
    kept: union { words: Words, block: [*]const u8 } = .{ .words = .{} },
    len: usize = 0,

    /// Room for the bytes of a short one.
    pub const Room = [Words.most]u8;

    pub fn init(allocator: Allocator, name: Name) error{OutOfMemory}!KeptName {
        const len = name.bytes.len;
        if (len <= Words.most) return .{ .kept = .{ .words = name.words }, .len = len };
        return .{ .kept = .{ .block = (try allocator.dupe(u8, name.bytes)).ptr }, .len = len };
    }

    pub fn deinit(self: *KeptName, allocator: Allocator) void {
        if (self.outside()) |block| allocator.free(block);
        self.* = .{};
    }

    /// The block of a long one, which the list owns.
    pub inline fn outside(self: *const KeptName) ?[]const u8 {
        return if (self.len > Words.most) self.kept.block[0..self.len] else null;
    }

    pub inline fn outsideBytes(self: *const KeptName) usize {
        return if (self.len > Words.most) self.len else 0;
    }

    pub inline fn is(self: *const KeptName, name: Name) bool {
        if (self.len != name.bytes.len) return false;
        return if (self.outside()) |block| std.mem.eql(u8, block, name.bytes) else self.kept.words.same(name.words);
    }

    /// Its bytes, written into `room` when it is short.
    pub fn bytes(self: *const KeptName, room: *Room) []const u8 {
        if (self.outside()) |block| return block;
        self.kept.words.write(room, self.len);
        return room[0..self.len];
    }
};

/// What a call asks for a list by.
pub const Asked = struct {
    kind: Kind,
    /// The node whose list it is, the document's own for getElementsByName(); and its Instance, which the table and the list know it by.
    root: *const NodeBase,
    instance: *runtime.Instance,
    /// The class names, the qualified name, the local name or the name, as it was given.
    name: Name,
    /// getElementsByTagNameNS()'s, after its step 1: none is null, and so is the empty string.
    namespace: ?[]const u8 = null,

    /// The node counts by its slot, which another has after it, and the generation with that: a table grows and is made anew by what it
    /// has, and never asks a list.
    inline fn hash(self: *const Asked) u32 {
        const root = self.instance;
        const fixed = @intFromPtr(root) ^ (runtime.SlabAllocator.generationOf(root) *% 0x9E3779B97F4A7C15) ^ (@as(u64, @backingInt(self.kind)) << 56);
        const of_name = fold(fixed, self.name.hash());
        const whole = if (self.namespace) |namespace| fold(of_name ^ 1, attribute_values.hashOf(namespace)) else of_name;
        return @truncate(whole);
    }

    /// `a` and `b` in one word, every bit of both in its low half.
    inline fn fold(a: u64, b: u64) u64 {
        const mixed = (a ^ std.math.rotl(u64, b, 32)) *% 0x9E3779B97F4A7C15;
        return mixed ^ (mixed >> 32);
    }
};

/// Whether `list`, which stands, is one of what was asked: its impl's to say.
pub const IsOf = *const fn (list: *const runtime.Instance, asked: *const Asked) bool;

const Place = extern struct {
    list: ?*runtime.Instance,
    hash: u32,
    /// The low half of its slot's generation: enough for a look at the slot, since what it finds there is asked what it is a list of.
    generation: u32,

    pub const free: Place = .{ .list = null, .hash = 0, .generation = 0 };

    pub inline fn isFree(self: Place) bool {
        return self.list == null;
    }

    pub inline fn home(self: Place) u32 {
        return self.hash;
    }

    /// The list, while script could be handed it.
    inline fn standing(self: Place) ?*runtime.Instance {
        const list = self.list orelse return null;
        const generation = runtime.SlabAllocator.generationOf(list);
        return if (@as(u32, @truncate(generation)) == self.generation and runtime.instance_lifecycle.isStillOffered(list, generation)) list else null;
    }
};

pub const Table = struct {
    places: PlaceTable(Place) = .{},

    pub fn deinit(self: *Table, allocator: Allocator) void {
        self.places.deinit(allocator);
    }

    const Wanted = struct {
        asked: *const Asked,
        hash: u32,
        isOf: IsOf,

        pub inline fn is(self: Wanted, place: *const Place) bool {
            if (place.hash != self.hash) return false;
            return self.isOf(place.standing() orelse return false, self.asked);
        }
    };

    /// The list of what is asked, while it stands. `isOf` is its interface's.
    pub inline fn find(self: *const Table, asked: *const Asked, isOf: IsOf) ?*runtime.Instance {
        const hash = asked.hash();
        return (self.places.find(hash, Wanted{ .asked = asked, .hash = hash, .isOf = isOf }) orelse return null).list;
    }

    const Nobody = struct {
        pub inline fn is(_: Nobody, _: *const Place) bool {
            return false;
        }
    };

    /// Remember `list`, just made, as the one of what was asked, which `find` had none of. With no memory it is not remembered: the next
    /// call makes another.
    pub fn put(self: *Table, allocator: Allocator, asked: *const Asked, list: *runtime.Instance) void {
        if (@as(u64, self.places.count + 1) * 4 > @as(u64, self.places.len) * 3) self.makeRoom(allocator);
        const hash = asked.hash();
        const place = self.places.findOrFree(allocator, hash, Nobody{}) catch return;
        place.* = .{ .list = list, .hash = hash, .generation = @truncate(runtime.SlabAllocator.generationOf(list)) };
        self.places.took(place);
    }

    /// A table of no more places is put in order where it is, and one of these few, which are half a kilobyte, gets no smaller.
    const small = 256;
    const few = 32;

    /// The table is full: it goes on with the lists that stand, and with three times their number of places or more. It is never less than
    /// half of what it was, since a page that asks for a list of each row of a long table does so again.
    noinline fn makeRoom(self: *Table, allocator: Allocator) void {
        if (self.places.len != 0 and self.places.len <= small and self.orderHere()) {
            // Far more places than lists that stand: half of them go back. With no memory for that they stay.
            if (self.places.len > few and self.places.count * 8 < self.places.len) self.places.resize(allocator, self.places.len / 2) catch {};
            return;
        }
        var stand: u32 = 0;
        for (self.places.items()) |*place| {
            if (place.isFree()) continue;
            // (What this leaves is no table until it is made anew: a place that is free now may be in the way of a list's look-up.)
            if (place.standing() == null) place.* = Place.free else stand += 1;
        }
        self.places.count = stand;
        const wanted = std.math.ceilPowerOfTwoAssert(u32, 3 * (stand + 1));
        self.places.resize(allocator, @max(PlaceTable(Place).least, self.places.len / 2, wanted)) catch {
            // Every list in it can be made again.
            @memset(self.places.items(), Place.free);
            self.places.count = 0;
        };
    }

    /// Give the places of the lists that ended back, with no memory asked for. False: more than half of the places are lists' that stand.
    fn orderHere(self: *Table) bool {
        var stand: [small]Place = undefined;
        var count: u32 = 0;
        for (self.places.items()) |*place| {
            if (place.isFree() or place.standing() == null) continue;
            stand[count] = place.*;
            count += 1;
        }
        if (count * 2 > self.places.len) return false;
        self.places.refill(stand[0..count]);
        return true;
    }

    /// How many lists it has that stand (tests).
    pub fn standing(self: *const Table) usize {
        var count: usize = 0;
        for (self.places.items()) |place| count += @intFromBool(place.standing() != null);
        return count;
    }
};

const testing = std.testing;

test "a kept name is the one it was made of and no other, whatever its length" {
    const text = "a-name-that-is-longer-than-two-words";
    var room: KeptName.Room = undefined;
    for (0..text.len + 1) |len| {
        const name: Name = .of(text[0..len]);
        var kept: KeptName = try .init(testing.allocator, name);
        defer kept.deinit(testing.allocator);
        try testing.expectEqual(len > Words.most, kept.outside() != null);
        try testing.expectEqualStrings(name.bytes, kept.bytes(&room));
        for (0..text.len + 1) |other| try testing.expectEqual(len == other, kept.is(.of(text[0..other])));
        for (0..len) |at| {
            var changed: [text.len]u8 = text.*;
            changed[at] ^= 1;
            try testing.expect(!kept.is(.of(changed[0..len])));
        }
    }
}
