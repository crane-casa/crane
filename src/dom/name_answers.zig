//! Where an object with named properties found the names script asked it for (lane bind621, GitHub #621).
//!
//! `form.elements.email`, `list.children.header`, `cells.total`: a page asks such an object for a few names, over and over, and
//! what it holds changes seldom. So the answer is kept, and it is kept with the NAME: a text a call was given stays in the
//! adapter's table until the next collection (dom.CallText), and has room for the place the name was found at and for the
//! number of the object that found it. An object that may answer otherwise from now on takes another number, and with that every
//! answer it gave is gone: nothing is looked for, written or freed. A kept answer is found by one compare.
//!
//! A number is one of the agent's stamps, which are given once each (agent_hosts.stampsOf), so no other object and no later one
//! at the same address ever has it. A realm with no agent keeps nothing.
//!
//! A long list asked for name after name - every field of a form - would be walked once for each. It has a table of its names'
//! numbers instead (dom.attribute_values), made when it has been walked `few` times in one state.
//!
//! The browsers keep the names with the collection: Blink and WebKit make two tables of all of them at the first named read after
//! a change (HTMLCollection::UpdateIdNameCache with NamedItemCache; HTMLCollection.cpp, CollectionNamedElementCache), keyed by
//! the address of an interned string, which a String of V8 has not got here; Gecko compares atoms along the list at every read
//! (nsContentList::NamedItem). Most lists a page asks for a name are short and asked for one or two, and pay for no table here.
const std = @import("std");
const CallText = @import("call_text.zig").CallText;
const ValueId = @import("attribute_values.zig").ValueId;

/// A place in an object's list, or one of the two below.
pub const Place = u32;
/// Nothing in the list has the name.
pub const nobody: Place = std.math.maxInt(Place);
/// More than one has it, where that is another answer than the first of them (HTMLFormControlsCollection's RadioNodeList).
pub const several: Place = nobody - 1;

/// A list no longer than this is walked for every name it is asked for: about 15 instructions an element, where a table takes
/// an allocation and 60 a name.
pub const short_list = 16;
/// How many names a longer one is walked for before it makes its table.
pub const few = 4;

pub const NameAnswers = struct {
    /// The object's number while its answers stand; `none` when it has given none since.
    stamp: u64 = none,
    /// The names of a long list by their numbers.
    table: ?*Table = null,
    /// How many names were looked for in this state, counted to `few`.
    walks: u8 = 0,

    /// No text has it: a text's first is 0.
    pub const none: u64 = std.math.maxInt(u64);

    /// A value's number is a place in a table, given out one after another: one multiplication spreads it, where a general hash of
    /// four bytes takes twenty instructions of the fifty a look-up is.
    const NumberContext = struct {
        pub fn hash(_: NumberContext, value: ValueId) u64 {
            return @as(u64, @backingInt(value)) *% 0x9E3779B97F4A7C15;
        }
        pub fn eql(_: NumberContext, a: ValueId, b: ValueId) bool {
            return a == b;
        }
    };

    pub const Table = struct {
        /// The number the object had when the table was made: it is the list's for as long as the object keeps it.
        stamp: u64 = none,
        places: std.HashMapUnmanaged(ValueId, Place, NumberContext, std.hash_map.default_max_load_percentage) = .empty,

        /// `value` names the element at `place`: the first of them counts, or, when `unique` says so, that there are several.
        pub fn add(self: *Table, allocator: std.mem.Allocator, value: ValueId, place: Place, unique: bool) error{OutOfMemory}!void {
            if (value == .empty) return;
            const found = try self.places.getOrPut(allocator, value);
            if (!found.found_existing) {
                found.value_ptr.* = place;
            } else if (unique and found.value_ptr.* != place) {
                found.value_ptr.* = several;
            }
        }
    };

    pub fn deinit(self: *NameAnswers, allocator: std.mem.Allocator) void {
        if (self.table) |table| {
            table.places.deinit(allocator);
            allocator.destroy(table);
        }
        self.* = .{};
    }

    /// Whether `placeOf` is where the object finds `name` now.
    pub inline fn has(self: *const NameAnswers, name: *const CallText) bool {
        return name.found_stamp == self.stamp;
    }

    /// Where the object found `name`, which `has` says it did.
    pub inline fn placeOf(name: *const CallText) Place {
        return @truncate(name.found.place);
    }

    /// What was answered may be wrong from here on.
    pub inline fn end(self: *NameAnswers) void {
        self.stamp = none;
    }

    /// `name` was found at `place`.
    pub fn keep(self: *NameAnswers, stamps: ?*u64, name: *CallText, place: Place) void {
        self.begin(stamps);
        if (self.stamp == none) return;
        name.found_stamp = self.stamp;
        name.found = .{ .place = place };
    }

    /// The object has a number, the next of its agent's `stamps`.
    pub fn begin(self: *NameAnswers, stamps: ?*u64) void {
        if (self.stamp != none) return;
        const last = stamps orelse return;
        last.* += 1;
        self.stamp = last.*;
        self.walks = 0;
    }

    /// The table of the object's names in this state, when it was made; else null, and `wanted` says whether this look is the
    /// one that makes it (`newTable`).
    pub fn tableNow(self: *NameAnswers, length: usize, wanted: *bool) ?*Table {
        wanted.* = false;
        if (length <= short_list or self.stamp == none) return null;
        if (self.table) |table| if (table.stamp == self.stamp) return table;
        self.walks +|= 1;
        wanted.* = self.walks > few;
        return null;
    }

    /// An empty table for this state, in the memory of the last one. The caller adds every name and then `stand`s it.
    pub fn newTable(self: *NameAnswers, allocator: std.mem.Allocator) error{OutOfMemory}!*Table {
        const table = self.table orelse made: {
            const made = try allocator.create(Table);
            made.* = .{};
            self.table = made;
            break :made made;
        };
        table.stamp = none;
        table.places.clearRetainingCapacity();
        return table;
    }
};

test "an answer stands for the object's number alone, and a text knows one object's at a time" {
    const testing = std.testing;
    var stamps: u64 = 0;
    const Kept = CallText.Kept(32);
    var email: Kept = .of("email");
    var phone: Kept = .of("phone");
    var first: NameAnswers = .{};
    var second: NameAnswers = .{};
    // Before anything was asked: a text's number is no object's.
    try testing.expect(!first.has(&email.text));

    first.keep(&stamps, &email.text, 3);
    try testing.expect(first.has(&email.text));
    try testing.expectEqual(@as(Place, 3), NameAnswers.placeOf(&email.text));
    try testing.expect(!first.has(&phone.text) and !second.has(&email.text));
    first.keep(&stamps, &phone.text, nobody);
    try testing.expect(first.has(&email.text) and first.has(&phone.text));

    // With no agent nothing is kept.
    var alone: NameAnswers = .{};
    alone.keep(null, &phone.text, 7);
    try testing.expect(!alone.has(&phone.text) and first.has(&phone.text));

    // Another object asked for the same text takes its place.
    second.keep(&stamps, &email.text, 1);
    try testing.expect(second.has(&email.text) and !first.has(&email.text) and first.has(&phone.text));

    // The object changed: all of its answers are gone, and none comes back when it answers again.
    first.end();
    try testing.expect(!first.has(&phone.text));
    first.keep(&stamps, &email.text, 0);
    try testing.expect(first.has(&email.text) and !first.has(&phone.text) and !second.has(&email.text));
}

test "a long list has its table after a few names, for one state" {
    const testing = std.testing;
    var stamps: u64 = 0;
    var answers: NameAnswers = .{};
    defer answers.deinit(testing.allocator);
    var wanted = false;
    answers.begin(&stamps);
    for (0..2 * few) |_| try testing.expect(answers.tableNow(short_list, &wanted) == null and !wanted);
    for (0..few) |_| try testing.expect(answers.tableNow(short_list + 1, &wanted) == null and !wanted);
    try testing.expect(answers.tableNow(short_list + 1, &wanted) == null and wanted);

    const table = try answers.newTable(testing.allocator);
    const a: ValueId = @fromBackingInt(1);
    const b: ValueId = @fromBackingInt(2);
    try table.add(testing.allocator, a, 0, true);
    try table.add(testing.allocator, a, 0, true);
    try table.add(testing.allocator, b, 1, true);
    try table.add(testing.allocator, b, 2, true);
    try table.add(testing.allocator, .empty, 3, true);
    table.stamp = answers.stamp;
    try testing.expectEqual(table, answers.tableNow(short_list + 1, &wanted).?);
    // One element with a name twice, its id and its name, is one.
    try testing.expectEqual(@as(?Place, 0), table.places.get(a));
    try testing.expectEqual(@as(?Place, several), table.places.get(b));
    try testing.expectEqual(2, table.places.count());

    answers.end();
    answers.begin(&stamps);
    try testing.expect(answers.tableNow(short_list + 1, &wanted) == null and !wanted);
}
