//! The strings a page passes to DOM members, and the ones it is given back, kept for the next call (lane bind621,
//! GitHub #621).
//!
//! `el.getAttribute('data-id')` in a loop passes the same String each time and is often answered with the same text. Each
//! call read the argument's characters out of V8's heap - a representation test, a flattening view, a copy, an ASCII
//! test, 300-350 instructions - and made a new String for its result, 245 and a string for the collector. The browsers
//! keep both: Blink hands a string to script once, as an external String over the StringImpl, and finds it again by the
//! StringImpl's address, and an argument that is such a String is its StringImpl (platform/bindings/string_resource.h,
//! StringCache::SetReturnValueFromString; to_blink_string.cc). Gecko keeps the last external string per zone and reads a
//! short argument into a stack buffer (dom/bindings/FakeString.h); WebKit's strings are JavaScript's own.
//!
//! Crane's strings are UTF-8 with no shared header, so an external String has nothing to be over, and its lifetime
//! would tie a V8 finalizer to every DOM string. Two small tables of short strings do instead, one each way, each its
//! agent's, made when the agent first passes or is given a short string:
//!
//! - `Arguments`: the address of a String argument, and its text, with what members found out of the text (dom.CallText).
//!   While no collection has begun, an address names one String and a String's text never changes. So the table is emptied at the START of every collection, a young one's
//!   too - v8_wrapper.cpp noteCollectionBegins, the collector's own prologue - before anything can move or be freed and
//!   long before script runs again. Nothing here is a handle and nothing is kept alive. A hit copies the text to the
//!   caller's buffer: no caller holds this table's bytes.
//! - `Results`: a text, and the String made for it. Found by the TEXT, never an address, so whatever becomes of the DOM
//!   string it was made from, an equal text is the same String - which script cannot tell from a new one, Strings having
//!   no identity. It holds `entry_count` short Strings alive, no more, until its agent's end or memory pressure.
//!
//! Direct-mapped: a new String takes its slot. `longest` covers names, ids, tokens and enumeration values, not text.
//!
//! A selector is longer: `.card:not(.done) > .title, [role="heading"]`. So a direct member's longer String, up to
//! `longest_long` bytes, has its text in a table of its own, `LongTexts`, which an agent makes at the first such text (lane
//! sel667 round 6, GitHub #689): `list.matches(selector)` read and hashed the text again for every element, 580 of the 1,900
//! instructions of a call. The String is found where a short one's is, by the same address in the same slot, so the
//! collector empties one table; the slot says where the text is, there or in the other.
//!
//! A String no slot has is read where V8 keeps it when it is flat and ASCII, as names, ids and most selectors are
//! (v8_layout_reads.zig `oneByteArgument`; lane sel667 round 7, GitHub #595, #668): about 40 instructions, where the C++
//! API's read - a flattening view, a copy, an ASCII test - took 490-520.
//!
//! In a build with Debug modules each answer is compared with what the C++ API reads or made.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const CallText = @import("dom").CallText;

const FunctionCallbackInfo = ffi.FunctionCallbackInfo;
const Isolate = ffi.Isolate;

pub const entry_count = 256;
/// The longest text kept, in bytes.
pub const longest = 32;

/// The longest text a direct member's String is kept with, in bytes, and how many longer than `longest` are kept.
pub const longest_long = 256;
pub const long_count = 32;

/// A slot's index.
const Index = u8;

comptime {
    if (entry_count != std.math.maxInt(Index) + 1 or @typeInfo(@FieldType(ffi.ArgumentKeys, "keys")).array.len != entry_count) @compileError("the tables have one slot per Index");
}

/// An agent's two tables: about 30 KB, and `entry_count` Strings; 9 KB more once it passed a long text.
pub const StringCaches = struct {
    arguments: Arguments = .{},
    results: Results,

    fn create(isolate: *Isolate, allocator: std.mem.Allocator) ?*StringCaches {
        const caches = allocator.create(StringCaches) catch return null;
        const kept = ffi.v8_ResultStrings_New() orelse {
            allocator.destroy(caches);
            return null;
        };
        caches.* = .{ .results = .{ .strings = kept } };
        if (ffi.v8_Isolate_SetArgumentKeys(isolate, &caches.arguments.keys)) return caches;
        ffi.v8_ResultStrings_Delete(kept);
        allocator.destroy(caches);
        return null;
    }

    /// The agent's end, or its storage's: on the isolate's thread, before it is disposed.
    pub fn destroy(self: *StringCaches, isolate: *Isolate, allocator: std.mem.Allocator) void {
        _ = ffi.v8_Isolate_SetArgumentKeys(isolate, null);
        ffi.v8_ResultStrings_Delete(self.results.strings);
        if (self.arguments.long) |long| allocator.destroy(long);
        allocator.destroy(self);
    }

    /// Memory pressure: let go of the Strings.
    pub fn forgetResults(self: *StringCaches) void {
        ffi.v8_ResultStrings_Clear(self.results.strings);
        self.results.lengths = @splat(0);
        self.results.seen = @splat(0);
    }
};

/// The isolate's caches, or null when it has none yet.
inline fn existing(isolate: *Isolate) ?*StringCaches {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    return storage.strings;
}

/// The isolate's caches, made on first use. Null when out of memory, and for an isolate that is no agent's: the snapshot
/// generator's keeps no handle a snapshot would have to carry.
noinline fn make(isolate: *Isolate) ?*StringCaches {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    if (storage.agent_record == null) return null;
    storage.strings = StringCaches.create(isolate, storage.allocator);
    return storage.strings;
}

// ============================================================================
// Arguments
// ============================================================================

pub const Arguments = struct {
    /// What the collector's prologue empties.
    keys: ffi.ArgumentKeys = .{},
    /// Where the text of each slot's String is, once it has one: `short`'s place of the slot, or a place of `long`'s.
    texts: [entry_count]*CallText = undefined,
    short: [entry_count]ShortText = undefined,
    /// The texts longer than `longest`: none before the first.
    long: ?*LongTexts = null,

    const ShortText = CallText.Kept(longest);

    /// A String's slot: its address without the bits every address shares.
    inline fn slotOf(key: u32) Index {
        return @truncate((key >> 2) ^ (key >> 10));
    }

    /// Keep the text of the String argument `index` is now: `text`'s first `length` bytes.
    fn keep(self: *Arguments, info: *const FunctionCallbackInfo, index: c_int, text: *const [longest]u8, length: usize) ?*CallText {
        // Read again: reading a concatenation flattens it, which allocates, and a collection moves the String. The
        // frame's slot is what the collector updates.
        const key: u32 = @truncate(layout.heapObjectArgument(info, index) orelse return null);
        const slot = slotOf(key);
        const kept = &self.short[slot];
        kept.room = text.*;
        kept.text = .{ .len = @intCast(length) };
        return self.name(slot, key, &kept.text);
    }

    /// `text` is the String `key`'s from here on, in its slot.
    inline fn name(self: *Arguments, slot: Index, key: u32, text: *CallText) *CallText {
        self.texts[slot] = text;
        self.keys.keys[slot] = key;
        self.keys.used = 1;
        return text;
    }

    /// The text of the String argument `index` is, the heap object `object`, which its `slot` does not have: read where V8
    /// keeps it and written where it is kept, with nothing between that could collect. Null, and nothing kept, for one that
    /// is not flat, is longer than `longest` or is not ASCII: `readText`'s.
    ///
    /// Out of line: a page that builds its strings pays for the call, one that has them does not.
    noinline fn newText(self: *Arguments, info: *const FunctionCallbackInfo, index: c_int, object: usize, slot: Index) ?*CallText {
        if (!layout.isFlatOneByte(object)) return null;
        const length = layout.flatLength(object);
        if (length > longest) return null;
        self.keys.keys[slot] = 0;
        const kept = &self.short[slot];
        const case = copyAscii(&kept.room, layout.flatCharacters(object)[0..length]);
        if (case == .unknown) return null;
        kept.text = .{ .len = @intCast(length), .case = case };
        const text = self.name(slot, @truncate(object), &kept.text);
        if (comptime layout.compared) compareArgument(info, index, text.bytes());
        return text;
    }
};

/// Texts of `longest` + 1 to `longest_long` bytes, the oldest replaced first: a page's loops ask a few selectors in
/// turn, and two of them never fight for one place while others stand unused.
const LongTexts = struct {
    texts: [long_count]CallText.Kept(longest_long) = undefined,
    /// The slot each text was named in last, null before the first: what `leave` asks.
    slots: [long_count]?Index = @splat(null),
    /// The place the next one takes.
    next: u8 = 0,

    /// The text in `place` is written over from here on: the String it is of, if its slot still says so, has it no more.
    /// A slot that names another text since, or whose String a collection moved, says so already.
    fn leave(self: *LongTexts, arguments: *Arguments, place: u8) void {
        const slot = self.slots[place] orelse return;
        if (arguments.texts[slot] == &self.texts[place].text) arguments.keys.keys[slot] = 0;
    }
};

/// Argument `index` of the call into `read` and `buffer`, as v8_FunctionCallbackInfo_ReadArgument reads it.
pub inline fn readArgument(info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8) void {
    comptime std.debug.assert(@import("conversions.zig").argument_buffer_len >= longest);
    invariant.assert(buffer.len >= longest, @src());
    const isolate = layout.isolateOf(info);
    if (layout.heapObjectArgument(info, index)) |object| {
        if (existing(isolate)) |caches| {
            const arguments = &caches.arguments;
            const key: u32 = @truncate(object);
            const slot = Arguments.slotOf(key);
            if (arguments.keys.keys[slot] == key) {
                const text = arguments.texts[slot];
                const length = text.len;
                if (length > longest) return readLongArgument(isolate, info, index, read, buffer, text);
                buffer[0..longest].* = @as(*const Arguments.ShortText, @fieldParentPtr("text", text)).room;
                read.* = .{ .kind = .string, .length = length, .number = 0, .boolean = length != 0, .fits = true, .instance = null };
                if (comptime layout.compared) compareArgument(info, index, buffer[0..length]);
                protocol_agents.countReadPath(isolate, "argument_string_hits");
                return;
            }
        }
    }
    readAndKeep(isolate, info, index, read, buffer);
}

/// `readArgument` of a String a direct member passed on, or was passed before: from the table when the buffer has room
/// for it.
noinline fn readLongArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8, text: *const CallText) void {
    const bytes = text.bytes();
    if (bytes.len <= buffer.len) {
        @memcpy(buffer[0..bytes.len], bytes);
        read.* = .{ .kind = .string, .length = @intCast(bytes.len), .number = 0, .boolean = true, .fits = true, .instance = null };
        if (comptime layout.compared) compareArgument(info, index, bytes);
        protocol_agents.countReadPath(isolate, "argument_string_hits");
        return;
    }
    protocol_agents.countReadPath(isolate, "argument_api_reads");
    FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, read, buffer.ptr, @intCast(buffer.len));
}

noinline fn readAndKeep(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8) void {
    if (!readInPlace(info, index, read, buffer)) {
        protocol_agents.countReadPath(isolate, "argument_api_reads");
        FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, read, buffer.ptr, @intCast(buffer.len));
    }
    if (read.kind != .string or !read.fits or read.length > longest) return;
    const caches = existing(isolate) orelse make(isolate) orelse return;
    _ = caches.arguments.keep(info, index, buffer[0..longest], @intCast(read.length));
}

/// `v8_FunctionCallbackInfo_ReadArgument` of a flat String of ASCII that the buffer has room for: copied from where V8 keeps
/// it, with no call. False for every other value, and `read` is not written.
inline fn readInPlace(info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8) bool {
    const characters = layout.oneByteArgument(info, index) orelse return false;
    if (characters.len > buffer.len or copyAscii(buffer.ptr, characters) == .unknown) return false;
    read.* = .{ .kind = .string, .length = @intCast(characters.len), .number = 0, .boolean = characters.len != 0, .fits = true, .instance = null };
    if (comptime layout.compared) compareArgument(info, index, buffer[0..characters.len]);
    return true;
}

/// Copy `from`, Latin-1, to `to`, and say what it is: ASCII, and so its own UTF-8, with an upper-case letter or with none; or
/// `.unknown`, not ASCII, and then the copy is not text and the caller's buffer is to be written again.
///
/// Names and ids are 4 to 32 characters: a pair of loads from the two ends, which overlap, has no loop and no tail. The
/// bytes behind the last one are never touched: in V8's heap they are the next object's.
inline fn copyAscii(noalias to: [*]u8, noalias from: []const u8) CallText.Case {
    const length = from.len;
    const source = from.ptr;
    if (length >= 16) {
        const Block = @Vector(16, u8);
        var seen: Block = @splat(0);
        var upper: Block = @splat(0);
        const last = length - 16;
        var at: usize = 0;
        while (true) : (at += 16) {
            const start = @min(at, last);
            const block: Block = source[start..][0..16].*;
            to[start..][0..16].* = block;
            seen |= block;
            upper |= @select(u8, block -% @as(Block, @splat('A')) < @as(Block, @splat(26)), @as(Block, @splat(1)), @as(Block, @splat(0)));
            if (at >= last) break;
        }
        return caseOf(@reduce(.Or, seen) >= 0x80, @reduce(.Or, upper) != 0);
    }
    if (length >= 8) return copyPair(u64, to, source, length);
    if (length >= 4) return copyPair(u32, to, source, length);
    if (length >= 2) return copyPair(u16, to, source, length);
    if (length == 0) return .no_upper;
    to[0] = source[0];
    return caseOf(source[0] >= 0x80, std.ascii.isUpper(source[0]));
}

/// `copyAscii` of the size of one to two `Word`s.
inline fn copyPair(comptime Word: type, noalias to: [*]u8, noalias source: [*]const u8, length: usize) CallText.Case {
    const size = @sizeOf(Word);
    const each = std.math.maxInt(Word) / 0xff;
    const first: Word = @bitCast(source[0..size].*);
    const last: Word = @bitCast(source[length - size ..][0..size].*);
    to[0..size].* = @bitCast(first);
    to[length - size ..][0..size].* = @bitCast(last);
    // An ASCII character's byte plus 0x3f has its top bit from 'A' on, plus 0x25 from '[' on, and carries into no other.
    const upper = ((first +% each * 0x3f) & ~(first +% each * 0x25)) | ((last +% each * 0x3f) & ~(last +% each * 0x25));
    return caseOf((first | last) & each * 0x80 != 0, upper & each * 0x80 != 0);
}

inline fn caseOf(not_ascii: bool, upper: bool) CallText.Case {
    if (not_ascii) return .unknown;
    return if (upper) .has_upper else .no_upper;
}

/// Argument `index` as a direct member takes it (direct_members.zig): its text in the table, read into it first when it
/// is not there. BORROWED for the call. Null for an argument that is no String of at most `longest_long` bytes: the
/// generic callback's. One word, so that the member has it in a register (dom.CallText).
pub inline fn textArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) ?*CallText {
    const object = layout.heapObjectArgument(info, index) orelse return null;
    if (existing(isolate)) |caches| {
        const arguments = &caches.arguments;
        const key: u32 = @truncate(object);
        const slot = Arguments.slotOf(key);
        if (arguments.keys.keys[slot] == key) {
            const text = arguments.texts[slot];
            if (comptime layout.compared) compareArgument(info, index, text.bytes());
            protocol_agents.countReadPath(isolate, "argument_string_hits");
            return text;
        }
        if (arguments.newText(info, index, object, slot)) |text| return text;
    }
    return readText(isolate, info, index);
}

/// `textArgument` of a String the table has not and `Arguments.newText` cannot read, and of an agent's first.
noinline fn readText(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) ?*CallText {
    const flat = layout.oneByteArgument(info, index);
    // Its length first: a long text is read once, by the generic callback.
    const units: c_int = if (flat) |characters| @intCast(@min(characters.len, longest_long + 1)) else FunctionCallbackInfo.v8_FunctionCallbackInfo_ArgumentStringLength(info, index);
    if (units < 0) return null;
    if (units > longest) return readLongText(isolate, info, index, units);
    const caches = existing(isolate) orelse {
        _ = make(isolate) orelse return null;
        return textArgument(isolate, info, index);
    };
    protocol_agents.countReadPath(isolate, "argument_api_reads");
    var read: ffi.ArgumentRead = undefined;
    var buffer: [longest]u8 = undefined;
    FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &buffer, buffer.len);
    if (read.kind != .string) return null;
    // Few enough characters, but not bytes.
    if (!read.fits) return readLongText(isolate, info, index, units);
    return caches.arguments.keep(info, index, &buffer, @intCast(read.length));
}

/// `readText` of a String of `units` characters that are more than `longest` bytes, into the table of the long ones.
noinline fn readLongText(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, units: c_int) ?*CallText {
    // A character is a byte or more.
    if (units > longest_long) return null;
    const arguments = &(existing(isolate) orelse make(isolate) orelse return null).arguments;
    const long = arguments.long orelse makeLong(isolate, arguments) orelse return null;
    const place = long.next;
    // No String's while it is written: the read may flatten the String, and so collect.
    long.leave(arguments, place);
    const kept = &long.texts[place];
    var read: ffi.ArgumentRead = undefined;
    if (!readInPlace(info, index, &read, &kept.room)) {
        protocol_agents.countReadPath(isolate, "argument_api_reads");
        FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &kept.room, longest_long);
    }
    if (read.kind != .string or !read.fits) return null;
    invariant.assert(read.length > longest, @src());
    // Its address now, as `Arguments.keep` reads it.
    const key: u32 = @truncate(layout.heapObjectArgument(info, index) orelse return null);
    kept.text = .{ .len = @intCast(read.length) };
    const slot = Arguments.slotOf(key);
    long.slots[place] = slot;
    long.next = (place + 1) % long_count;
    return arguments.name(slot, key, &kept.text);
}

noinline fn makeLong(isolate: *Isolate, arguments: *Arguments) ?*LongTexts {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const long = storage.allocator.create(LongTexts) catch return null;
    long.* = .{};
    arguments.long = long;
    return long;
}

fn compareArgument(info: *const FunctionCallbackInfo, index: c_int, text: []const u8) void {
    var read: ffi.ArgumentRead = undefined;
    var buffer: [longest_long]u8 = undefined;
    FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &buffer, buffer.len);
    invariant.assert(read.kind == .string and read.fits and std.mem.eql(u8, buffer[0..@intCast(read.length)], text), @src());
}

// ============================================================================
// Results
// ============================================================================

pub const Results = struct {
    /// The Strings, the slot's or empty (v8_wrapper.cpp CraneResultStrings).
    strings: *ffi.ResultStrings,
    /// The text of a slot's String: its length, 0 for an empty slot, and its bytes (`Text`).
    lengths: [entry_count]u8 = @splat(0),
    texts: [entry_count]Text = undefined,
    /// The hash of the last text a slot was asked for and did not have. A String is kept the second time its text is
    /// asked for: one that never comes again - a generated id, a count - costs its slot's owner nothing.
    seen: [entry_count]u32 = @splat(0),
};

/// A text of 1 to `longest` bytes as four words that, with its length, are equal for equal texts alone: the bytes at its
/// start and the bytes at its end, which overlap when it is shorter than both. The most common texts - a tag name, an id, a
/// class - are eight bytes or fewer and have one word that is not 0 (`Words.used`).
const Text = [4]u64;

/// A text's words, how many of them its length uses, and their hash.
const Words = struct {
    text: Text,
    hash: u32,

    inline fn of(bytes: []const u8) Words {
        const n = bytes.len;
        if (n <= 8) return made(.{ short(bytes), 0, 0, 0 }, n, 1);
        if (n <= 16) return made(.{ word(u64, bytes, 0), word(u64, bytes, n - 8), 0, 0 }, n, 2);
        return made(.{ word(u64, bytes, 0), word(u64, bytes, 8), word(u64, bytes, n - 16), word(u64, bytes, n - 8) }, n, 4);
    }

    inline fn short(bytes: []const u8) u64 {
        const n = bytes.len;
        if (n >= 4) return word(u32, bytes, 0) | @as(u64, word(u32, bytes, n - 4)) << 32;
        return bytes[0] | @as(u64, bytes[n / 2]) << 8 | @as(u64, bytes[n - 1]) << 16;
    }

    /// A multiplication a word: the product's high half has every bit of the word in it, and the slot is its top byte.
    inline fn made(text: Text, length: usize, comptime used: usize) Words {
        var mixed: u64 = length;
        inline for (0..used) |i| {
            mixed = (mixed ^ text[i]) *% 0x9E37_79B9_7F4A_7C15;
            if (comptime i + 1 < used) mixed ^= mixed >> 32;
        }
        return .{ .text = text, .hash = @truncate(mixed >> 32) };
    }

    inline fn slot(self: Words) Index {
        return @truncate(self.hash >> 24);
    }

    /// The words a text of `length` bytes uses are `other`'s.
    inline fn same(self: *const Words, other: *const Text, length: usize) bool {
        if (self.text[0] != other[0]) return false;
        if (length <= 8) return true;
        if (self.text[1] != other[1]) return false;
        return length <= 16 or (self.text[2] == other[2] and self.text[3] == other[3]);
    }
};

inline fn word(comptime T: type, bytes: []const u8, at: usize) T {
    return @bitCast(bytes[at..][0..@sizeOf(T)].*);
}

/// `bytes`, WTF-8, as the call's result, when the agent has a String for it. False, and nothing set, when it has none:
/// the caller makes one (`keepResult`).
pub inline fn returnKept(isolate: *Isolate, info: *const FunctionCallbackInfo, bytes: []const u8) bool {
    if (bytes.len -% 1 >= longest) return false;
    const results = &(existing(isolate) orelse return false).results;
    const words = Words.of(bytes);
    const slot = words.slot();
    if (results.lengths[slot] != bytes.len or !words.same(&results.texts[slot], bytes.len)) return false;
    layout.returnKeptString(info, results.strings, slot);
    if (comptime layout.compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugReturnIsText(info, bytes.ptr, @intCast(bytes.len)), @src());
    protocol_agents.countReadPath(isolate, "result_string_hits");
    return true;
}

/// The call's result was just made from `bytes`: keep it, if `bytes` was asked for before.
pub fn keepResult(info: *const FunctionCallbackInfo, bytes: []const u8) void {
    if (bytes.len == 0 or bytes.len > longest) return;
    const isolate = layout.isolateOf(info);
    const results = &(existing(isolate) orelse make(isolate) orelse return).results;
    const words = Words.of(bytes);
    const slot = words.slot();
    if (results.seen[slot] != words.hash or words.hash == 0) {
        results.seen[slot] = words.hash;
        return;
    }
    // Emptied first: a slot that says it has a text has that text's String.
    results.lengths[slot] = 0;
    if (!ffi.v8_ResultStrings_Keep(results.strings, slot, info)) return;
    results.texts[slot] = words.text;
    results.lengths[slot] = @intCast(bytes.len);
}

// ============================================================================
// Tests (the tables with an engine: tests/v8/bind621_string_caches_test.zig)
// ============================================================================

const testing = std.testing;

test "a text is copied whole and nothing past it, and a character past ASCII or an upper-case letter is seen wherever it is" {
    var from: [100]u8 = undefined;
    // Every ASCII character but the upper-case letters, the ones beside them among them.
    var next: u8 = 0;
    for (&from) |*byte| {
        while (std.ascii.isUpper(next)) next += 1;
        byte.* = next;
        next = (next + 1) % 0x80;
    }
    for (0..from.len) |length| {
        var to: [101]u8 = @splat(0xaa);
        try testing.expectEqual(.no_upper, copyAscii(&to, from[0..length]));
        try testing.expectEqualSlices(u8, from[0..length], to[0..length]);
        for (to[length..]) |byte| try testing.expectEqual(@as(u8, 0xaa), byte);
        for (0..length) |at| {
            const kept = from[at];
            defer from[at] = kept;
            for ([_]u8{ 'A', 'M', 'Z' }) |letter| {
                from[at] = letter;
                try testing.expectEqual(.has_upper, copyAscii(&to, from[0..length]));
                try testing.expectEqualSlices(u8, from[0..length], to[0..length]);
            }
            for ([_]u8{ 0x80, 0xc1, 0xff }) |byte| {
                from[at] = byte;
                try testing.expectEqual(.unknown, copyAscii(&to, from[0..length]));
            }
        }
        // One just behind the text is not the text's.
        if (length > 0) try testing.expectEqual(.no_upper, copyAscii(&to, from[0 .. length - 1]));
    }
}

test "two texts have equal words and lengths only when they are equal" {
    // Every text over a two-letter alphabet up to nine bytes, and longer ones that differ in one byte at each place.
    var made: std.AutoHashMapUnmanaged(struct { Text, usize }, void) = .empty;
    defer made.deinit(testing.allocator);
    var count: usize = 0;
    var buffer: [longest]u8 = undefined;
    for (1..10) |length| {
        for (0..@as(usize, 1) << @intCast(length)) |bits| {
            for (buffer[0..length], 0..) |*byte, i| byte.* = if (bits >> @intCast(i) & 1 != 0) 'a' else 'b';
            try made.put(testing.allocator, .{ Words.of(buffer[0..length]).text, length }, {});
            count += 1;
        }
    }
    for (10..longest + 1) |length| {
        @memset(buffer[0..length], 'a');
        try made.put(testing.allocator, .{ Words.of(buffer[0..length]).text, length }, {});
        count += 1;
        for (0..length) |at| {
            buffer[at] = 'z';
            try made.put(testing.allocator, .{ Words.of(buffer[0..length]).text, length }, {});
            buffer[at] = 'a';
            count += 1;
        }
    }
    try testing.expectEqual(count, made.count());
}

test "a text's words are compared as far as its length uses them" {
    // One changed byte at every place of every length: never the same.
    var buffer: [longest]u8 = undefined;
    for (1..longest + 1) |length| {
        @memset(buffer[0..length], 'a');
        const kept = Words.of(buffer[0..length]).text;
        try testing.expect(Words.of(buffer[0..length]).same(&kept, length));
        for (0..length) |at| {
            buffer[at] = 'z';
            try testing.expect(!Words.of(buffer[0..length]).same(&kept, length));
            buffer[at] = 'a';
        }
    }
}

test "the names of a page's attributes spread over the slots" {
    var used: [entry_count]bool = @splat(false);
    var buffer: [longest]u8 = undefined;
    var slots: usize = 0;
    for (0..entry_count) |i| {
        const name = try std.fmt.bufPrint(&buffer, "data-item-{d}", .{i});
        const slot = Words.of(name).slot();
        if (!used[slot]) slots += 1;
        used[slot] = true;
    }
    // 256 names at random take about 162 of 256 slots (1 - 1/e).
    try testing.expect(slots > 140);

    // Short texts, whose one word differs in a byte or two: ids as pages count them, and tag names.
    used = @splat(false);
    slots = 0;
    for (0..entry_count) |i| {
        const name = try std.fmt.bufPrint(&buffer, "x{d}", .{i});
        const slot = Words.of(name).slot();
        if (!used[slot]) slots += 1;
        used[slot] = true;
    }
    try testing.expect(slots > 140);
}
