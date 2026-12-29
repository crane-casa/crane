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
//! `Results` is direct-mapped: a new String takes its slot. An argument's String has two that it may be in (`Arguments.slotFor`), and takes one -
//! for a direct member, the second time it is passed (`Arguments.asked`, `Arguments.once`). The one that is asked for often gets the first of its
//! two (`Arguments.foundBeside`). `longest` covers names, ids, tokens and enumeration values, not text.
//!
//! What a page reads again and again is longer too: its own address, a base URL, a list of utility classes. A result of up to
//! `longest_long` bytes that was asked for twice has its String in a table of its own, `LongResults`, which an agent makes at the
//! first such text (GitHub #621): `document.URL` made a String of its 60 to 100 characters at every read, 380 of the 580
//! instructions of a call.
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
const hot = invariant.hot;
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const value_operations = @import("value_operations.zig");
const dom = @import("dom");
const runtime = @import("runtime");
const CallText = dom.CallText;
const Short = CallText.Short;

const FunctionCallbackInfo = ffi.FunctionCallbackInfo;
const PropertyCallbackInfo = ffi.PropertyCallbackInfo;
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

/// An agent's two tables: about 34 KB, and `entry_count` Strings; 9 KB more once it passed a long text.
pub const StringCaches = struct {
    arguments: Arguments = .{},
    results: Results,
    /// What the texts of `arguments` hold their blocks by (dom.CallText `block`): the agent's heap and its Browser's figure.
    keeper: CallText.Keeper,

    /// `memory`: the figure of the agent's Browser; null for an agent that has none, whose texts hold nothing.
    fn create(isolate: *Isolate, allocator: std.mem.Allocator, memory: ?*runtime.gc.ExternalMemory) ?*StringCaches {
        const caches = allocator.create(StringCaches) catch return null;
        const kept = ffi.v8_ResultStrings_New() orelse {
            allocator.destroy(caches);
            return null;
        };
        caches.* = .{ .results = .{ .strings = kept }, .keeper = .{ .allocator = allocator, .memory = memory orelse undefined } };
        for (&caches.arguments.short) |*one| one.text.block = null;
        if (memory != null) caches.arguments.keeper = &caches.keeper;
        if (ffi.v8_Isolate_SetArgumentKeys(isolate, &caches.arguments.keys)) return caches;
        ffi.v8_ResultStrings_Delete(kept);
        allocator.destroy(caches);
        return null;
    }

    /// The agent's end, or its storage's: on the isolate's thread, before it is disposed.
    pub fn destroy(self: *StringCaches, isolate: *Isolate, allocator: std.mem.Allocator) void {
        _ = ffi.v8_Isolate_SetArgumentKeys(isolate, null);
        ffi.v8_ResultStrings_Delete(self.results.strings);
        if (self.results.long) |long| {
            ffi.v8_ResultStrings_Delete(long.strings);
            allocator.destroy(long);
        }
        for (&self.arguments.short) |*one| dom.character_data.letGoOfBlock(&one.text);
        if (self.arguments.long) |long| {
            for (&long.texts) |*one| dom.character_data.letGoOfBlock(&one.text);
            allocator.destroy(long);
        }
        allocator.destroy(self);
    }

    /// A collection is over, at a safe point after it (external_memory.zig `collectionOver`): no String finds the texts it emptied the
    /// table of any more, and none holds the bytes of a page's nodes from here on.
    pub fn letGoOfForgotten(self: *StringCaches) void {
        if (self.keeper.held == 0) return;
        const arguments = &self.arguments;
        for (&arguments.short, 0..) |*one, place| if (!arguments.names(arguments.placeOf(@intCast(place)), &one.text)) dom.character_data.letGoOfBlock(&one.text);
        if (arguments.long) |long| for (&long.texts, long.slots) |*one, slot| {
            if (slot == null or !arguments.names(slot.?, &one.text)) dom.character_data.letGoOfBlock(&one.text);
        };
    }

    /// Memory pressure: let go of the Strings.
    pub fn forgetResults(self: *StringCaches) void {
        ffi.v8_ResultStrings_Clear(self.results.strings);
        self.results.lengths = @splat(0);
        self.results.seen = @splat(0);
        self.results.seen_long = @splat(0);
        if (self.results.long) |long| {
            ffi.v8_ResultStrings_Clear(long.strings);
            long.lengths = @splat(0);
        }
    }
};

/// The isolate's caches, or null when it has none yet.
fn existing(isolate: *Isolate) callconv(hot) ?*StringCaches {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    return storage.strings;
}

/// The isolate's caches, made on first use. Null when out of memory, and for an isolate that is no agent's: the snapshot
/// generator's keeps no handle a snapshot would have to carry.
noinline fn make(isolate: *Isolate) ?*StringCaches {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    if (storage.agent_record == null) return null;
    storage.strings = StringCaches.create(isolate, storage.allocator, storage.external_memory);
    return storage.strings;
}

// ============================================================================
// Arguments
// ============================================================================

pub const Arguments = struct {
    /// What the collector's prologue empties.
    keys: ffi.ArgumentKeys = .{},
    /// Where the text of each slot's String is, once it has one: `short`'s place of the slot (`placeOf`), or a place of `long`'s.
    texts: [entry_count]*CallText = undefined,
    short: [entry_count]ShortText = undefined,
    /// The texts longer than `longest`: none before the first.
    long: ?*LongTexts = null,
    /// A text with a place of its own holds the block of the nodes made of it by this; null where none does. The block goes when the
    /// place is written over, or once a collection has emptied it (`letGoOfForgotten`).
    keeper: ?*CallText.Keeper = null,
    /// Where a short String's text is read the first time it is asked for, for each of a call's first two arguments. It gets a
    /// place of its own the second time: a String made for one call - `getElementById('row-' + i)` - then takes no other's
    /// place, and its text is written where the last one's was, in memory the processor has at hand, where the table's
    /// 23 KB, a new place each time, pushed out what the call was to read. `Results.seen` is the same rule for a String made.
    once: [2]ShortText = undefined,
    /// The Strings that were asked for once, by their addresses: for each pair of slots the last two that would have one there, the later in the
    /// low half (`askedBefore`). They have no slot, so that a page which makes a String for each call reads and writes one word for it, and takes
    /// nothing from the Strings that it has: `getElementById('row-' + i)` took 63 instructions more while each was given one of its two slots
    /// (GitHub #1166). No collection empties these: where a String's address was another's before, it has a slot the first time.
    asked: [entry_count / 2]u64 = @splat(0),
    /// Of each pair of slots, which one's text was written last, the even one or the odd: the next one takes the other's place.
    last: [entry_count / 2]u1 = @splat(0),
    /// Of each pair, how often a text was found in the second of its String's two slots since the two texts changed places last (`foundBeside`).
    beside_hits: [entry_count / 2]u8 = @splat(0),
    /// Of each pair, whether each of the two slots has the other's place of `short` (`placeOf`).
    changed: [entry_count / 2]u1 = @splat(0),

    const ShortText = CallText.Kept(longest);

    /// A String's first slot: its address without the bits every address shares. Its text is there or in the one beside it.
    ///
    /// It had this one alone, and two selectors that a page passes in turn, whose Strings the heap had put where they shared it, were read, hashed
    /// and looked for among the parsed ones at every call: 508 instructions a call for 366, in a page as in the next build of the same page, or not
    /// (GitHub #1166; lane sel667 found it by a row of the suite).
    pub fn slotOf(key: u32) callconv(hot) Index {
        return @truncate((key >> 2) ^ (key >> 10));
    }

    /// Which place of `short` is this slot's, and which slot's this place is.
    fn placeOf(self: *const Arguments, slot: Index) callconv(hot) Index {
        return slot ^ self.changed[slot >> 1];
    }

    /// The other slot that the text of a String of this first slot may be in: asked where the first has another's, out of line.
    pub inline fn beside(slot: Index) Index {
        return slot ^ 1;
    }

    /// The text of the String at `key`, when `first`, its first slot, has not got it and the other has.
    inline fn textBeside(self: *Arguments, key: u32, first: Index) ?*CallText {
        return if (self.keys.keys[beside(first)] == key) self.foundBeside(first) else null;
    }

    /// How often a text is found in the second slot until it gets the first.
    const often = 32;

    /// The text in the second slot of a String whose first one is `first`: found there `often` times, it changes places with the first one's.
    ///
    /// Which String has the first of the two is where the heap has put them, and who came first. A String that a page passed at its start had it for
    /// good, and one that the page passes in every loop was asked for out of line: 33 instructions more of 424 for a `getAttribute`, in one build of
    /// Crane and not in the next, whose heap had one name more (GitHub #2221). Two of one first slot that are passed in turn change places every 32nd
    /// time, which is less than an instruction for each call.
    noinline fn foundBeside(self: *Arguments, first: Index) *CallText {
        const slot = beside(first);
        const pair = first >> 1;
        const text = self.texts[slot];
        self.beside_hits[pair] += 1;
        if (self.beside_hits[pair] < often) return text;
        self.beside_hits[pair] = 0;
        // A long text's place says in which slot it is.
        if (self.long) |long| for ([2]Index{ first, slot }) |one| if (self.keys.keys[one] != 0 and self.texts[one].len > longest) {
            long.slots[long.placeOf(self.texts[one])] = beside(one);
        };
        std.mem.swap(u32, &self.keys.keys[first], &self.keys.keys[slot]);
        self.texts[slot] = self.texts[first];
        self.texts[first] = text;
        self.last[pair] ^= 1;
        self.changed[pair] ^= 1;
        return text;
    }

    /// Whether the String at `key`, which has no slot and whose first one is `first`, was asked for a short while ago (`noteAsked`).
    inline fn askedBefore(self: *const Arguments, key: u32, first: Index) bool {
        const last_two = self.asked[first >> 1];
        return @as(u32, @truncate(last_two)) == key or last_two >> 32 == key;
    }

    /// The String at `key` was asked for, and could be read.
    inline fn noteAsked(self: *Arguments, key: u32) void {
        const last_two = &self.asked[slotOf(key) >> 1];
        last_two.* = last_two.* << 32 | key;
    }

    /// The slot that a String whose first one is `first`, and which has none, is to have: one that is free, or else that of the text which came before
    /// the other. Two that a page passes in turn have a slot each.
    inline fn slotFor(self: *const Arguments, first: Index) Index {
        if (self.keys.keys[first] == 0) return first;
        if (self.keys.keys[beside(first)] == 0) return beside(first);
        return first & ~@as(Index, 1) | ~self.last[first >> 1];
    }

    /// Keep the text of the String argument `index` is now: `text`'s first `length` bytes.
    fn keep(self: *Arguments, info: *const FunctionCallbackInfo, index: c_int, text: *const [longest]u8, length: usize) ?*CallText {
        // Read again: reading a concatenation flattens it, which allocates, and a collection moves the String. The
        // frame's slot is what the collector updates.
        return self.keepAs(@truncate(layout.heapObjectArgument(info, index) orelse return null), text, length);
    }

    /// Keep `text`'s first `length` bytes as the text of the String at `key` now.
    fn keepAs(self: *Arguments, key: u32, text: *const [longest]u8, length: usize) *CallText {
        const slot = self.slotFor(slotOf(key));
        const kept = &self.short[self.placeOf(slot)];
        dom.character_data.letGoOfBlock(&kept.text);
        kept.room = text.*;
        kept.text = .about(kept.room[0..length]);
        kept.text.keeper = self.keeper;
        return self.name(slot, key, &kept.text);
    }

    /// Whether a String finds `text` in `slot`.
    fn names(self: *const Arguments, slot: Index, text: *const CallText) bool {
        return self.keys.keys[slot] != 0 and self.texts[slot] == text;
    }

    /// `text` is the String `key`'s from here on, in its slot.
    inline fn name(self: *Arguments, slot: Index, key: u32, text: *CallText) *CallText {
        self.texts[slot] = text;
        self.keys.keys[slot] = key;
        self.keys.used = 1;
        self.last[slot >> 1] = @truncate(slot);
        return text;
    }

    /// The text of the String argument `index` is, the heap object `object`, which `first`, its first slot, does not have: the other's, or
    /// read where V8 keeps it, with nothing between that could collect - into `once`, and the second time into a slot's own place. Null,
    /// and nothing kept, for one that is not flat, is longer than `longest` or is not ASCII: `readText`'s.
    ///
    /// Out of line: a page that builds its strings pays for the call, one that has them does not.
    noinline fn otherText(self: *Arguments, isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, object: usize, first: Index) ?*CallText {
        const key: u32 = @truncate(object);
        const text = if (self.textBeside(key, first)) |kept| found: {
            protocol_agents.countReadPath(isolate, "argument_string_hits");
            protocol_agents.countReadPath(isolate, "argument_strings_beside");
            break :found kept;
        } else read: {
            const place = self.placeFor(key, first, &self.once[@as(u1, @truncate(@as(u32, @bitCast(index))))]);
            break :read self.flatText(object, place) orelse self.piecesText(object, place) orelse return null;
        };
        if (comptime layout.compared) compareArgument(info, index, text.bytes());
        return text;
    }

    /// Where the text of a String that no slot has is read: a slot's own place, or one of `once`.
    const Place = struct { one: *ShortText, slot: ?Index };

    /// The place for the String at `key`, whose first slot is `first`: `once` the first time that it is asked for, a slot's own from the second, from which
    /// nobody's text is found any more. A property's name is a String that V8 keeps, and has a slot's at once: null is `once` for it.
    inline fn placeFor(self: *Arguments, key: u32, first: Index, once: ?*ShortText) Place {
        if (once) |one| if (!self.askedBefore(key, first)) return .{ .one = one, .slot = null };
        const slot = self.slotFor(first);
        self.keys.keys[slot] = 0;
        const own = &self.short[self.placeOf(slot)];
        dom.character_data.letGoOfBlock(&own.text);
        return .{ .one = own, .slot = slot };
    }

    /// `otherText` of a String that is flat ones, one behind the other: what `'row ' + i` is from 13 characters on, and what
    /// most of them are read as once, for a class, a text, a style. V8 puts them together in another String first, in its
    /// young generation (String::Flatten): 375 of the 967 instructions that such an argument took, and the memory that a loop
    /// of them fills. Read where they stand, there is no other.
    inline fn piecesText(self: *Arguments, object: usize, place: Place) ?*CallText {
        const length = copyPieces(object, &place.one.room) orelse return null;
        place.one.text = .about(place.one.room[0..length]);
        return self.readInto(place, @truncate(object));
    }

    /// The text of the String `object`, which no slot has, whatever passed it, in `place` (`placeFor`).
    inline fn flatText(self: *Arguments, object: usize, place: Place) ?*CallText {
        if (!layout.isFlatOneByte(object)) return null;
        const length = layout.flatLength(object);
        if (length > longest) return null;
        const characters = layout.flatCharacters(object);
        var words: Short = .{};
        if (length <= Short.most) {
            words = .copy(&place.one.room, characters, length);
            if (!words.isAscii()) return null;
        } else if (!copyAscii(&place.one.room, characters[0..length])) return null;
        place.one.text = .{ .len = @intCast(length), .words = words };
        return self.readInto(place, @truncate(object));
    }

    /// The text of the String at `key` was read into `place`: a slot has it from here on, or the String is noted as asked for once.
    inline fn readInto(self: *Arguments, place: Place, key: u32) *CallText {
        if (place.slot) |slot| {
            place.one.text.keeper = self.keeper;
            return self.name(slot, key, &place.one.text);
        }
        self.noteAsked(key);
        return &place.one.text;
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

    /// The place of `text`, which is one of these.
    fn placeOf(self: *const LongTexts, text: *const CallText) usize {
        return @divExact(@intFromPtr(text) - @intFromPtr(&self.texts), @sizeOf(CallText.Kept(longest_long)));
    }

    /// The text in `place` is written over from here on: the String it is of, if its slot still says so, has it no more.
    /// A slot that names another text since, or whose String a collection moved, says so already.
    fn leave(self: *LongTexts, arguments: *Arguments, place: u8) void {
        const slot = self.slots[place] orelse return;
        if (arguments.texts[slot] == &self.texts[place].text) arguments.keys.keys[slot] = 0;
    }
};

/// Argument `index` of the call into `read` and `buffer`, as v8_FunctionCallbackInfo_ReadArgument reads it.
pub fn readArgument(info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8) callconv(hot) void {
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
                if (length > longest) return readKept(isolate, info, index, read, buffer, text);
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

/// `readArgument` of a String whose text is `text` - a longer one, which a direct member passed on or was passed before, or one that is in the
/// other of its slots -: from the table when the buffer has room for it.
noinline fn readKept(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8, text: *const CallText) void {
    const bytes = text.bytes();
    if (bytes.len <= buffer.len) {
        @memcpy(buffer[0..bytes.len], bytes);
        read.* = .{ .kind = .string, .length = @intCast(bytes.len), .number = 0, .boolean = bytes.len != 0, .fits = true, .instance = null };
        if (comptime layout.compared) compareArgument(info, index, bytes);
        protocol_agents.countReadPath(isolate, "argument_string_hits");
        return;
    }
    protocol_agents.countReadPath(isolate, "argument_api_reads");
    FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, read, buffer.ptr, @intCast(buffer.len));
}

noinline fn readAndKeep(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, read: *ffi.ArgumentRead, buffer: []u8) void {
    if (layout.heapObjectArgument(info, index)) |object| if (existing(isolate)) |caches| {
        const key: u32 = @truncate(object);
        if (caches.arguments.textBeside(key, Arguments.slotOf(key))) |text| return readKept(isolate, info, index, read, buffer, text);
    };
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
    const length = if (layout.oneByteArgument(info, index)) |characters| flat: {
        if (characters.len > buffer.len or !copyAscii(buffer.ptr, characters)) return false;
        break :flat characters.len;
    } else copyPieces(layout.heapObjectArgument(info, index) orelse return false, buffer) orelse return false;
    read.* = .{ .kind = .string, .length = @intCast(length), .number = 0, .boolean = length != 0, .fits = true, .instance = null };
    if (comptime layout.compared) compareArgument(info, index, buffer[0..length]);
    return true;
}

/// The text of the String `object` when it is flat ones, one behind the other (`layout.flatPieces`), in `to`: how long it is.
/// Null for any other value, and for a text that `to` has no room for or that is not ASCII; what is in `to` then is nothing.
inline fn copyPieces(object: usize, to: []u8) ?usize {
    var room: [layout.most_pieces]layout.Tagged = undefined;
    const pieces = layout.flatPieces(object, &room) orelse return null;
    // The length of the whole, which each String has.
    if (layout.flatLength(object) > to.len) return null;
    var length: usize = 0;
    for (pieces) |piece| {
        const own = layout.flatLength(piece);
        if (own > to.len - length or !copyAscii(to[length..].ptr, layout.flatCharacters(piece)[0..own])) return null;
        length += own;
    }
    return length;
}

/// Copy `from`, Latin-1, to `to`: true when every character is ASCII, and so its own UTF-8. When one is not, the copy is
/// not text and the caller's buffer is to be written again.
///
/// Names and ids are 4 to 32 characters: a pair of loads from the two ends, which overlap, has no loop and no tail. The
/// bytes behind the last one are never touched: in V8's heap they are the next object's.
pub inline fn copyAscii(noalias to: [*]u8, noalias from: []const u8) bool {
    const length = from.len;
    if (length <= Short.most) return Short.copy(to, from.ptr, length).isAscii();
    const Block = @Vector(16, u8);
    var seen: Block = @splat(0);
    const last = length - 16;
    var at: usize = 0;
    while (at < last) : (at += 16) {
        const block: Block = from[at..][0..16].*;
        to[at..][0..16].* = block;
        seen |= block;
    }
    const block: Block = from[last..][0..16].*;
    to[last..][0..16].* = block;
    return @reduce(.Or, seen | block) < 0x80;
}

/// Argument `index` as a direct member takes it (direct_members.zig): its text in the table, read into it first when it
/// is not there. BORROWED for the call. Null for an argument that is no String of at most `longest_long` bytes: the
/// generic callback's. One word, so that the member has it in a register (dom.CallText).
pub fn textArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) callconv(hot) ?*CallText {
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
        if (arguments.otherText(isolate, info, index, object, slot)) |text| return text;
    }
    return readText(isolate, info, index);
}

/// `textArgument` of a String whose text is in the table already. Null says nothing about any other value.
pub inline fn textInTable(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int) ?*CallText {
    const object = layout.heapObjectArgument(info, index) orelse return null;
    const caches = existing(isolate) orelse return null;
    const key: u32 = @truncate(object);
    const slot = Arguments.slotOf(key);
    const text = if (caches.arguments.keys.keys[slot] == key) caches.arguments.texts[slot] else caches.arguments.textBeside(key, slot) orelse return null;
    if (comptime layout.compared) compareArgument(info, index, text.bytes());
    protocol_agents.countReadPath(isolate, "argument_string_hits");
    return text;
}

/// Argument `index` when it is a Number, for a member that can do without its text. Null for any other value; a String, which
/// most are, is told by its type.
pub inline fn numberArgument(info: *const FunctionCallbackInfo, index: c_int) ?f64 {
    if (layout.smiArgument(info, index)) |integer| return @floatFromInt(integer);
    const object = layout.heapObjectArgument(info, index) orelse return null;
    return if (layout.isString(object)) null else heapNumberArgument(info, index);
}

noinline fn heapNumberArgument(info: *const FunctionCallbackInfo, index: c_int) ?f64 {
    var read: ffi.ArgumentRead = undefined;
    var none: [1]u8 = undefined;
    FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &none, none.len);
    return if (read.kind == .number) read.number else null;
}

/// The text of argument `index` that is a Number or a Boolean: ToString of either runs no script, as of a String. Pages write
/// counts and coordinates as numbers - `textContent = n`, `setAttribute('x', 12.5)` - and states as booleans,
/// `setAttribute('aria-hidden', true)`. Null for any other value, `textArgument`'s Strings among them. It stands in `place` of
/// `Arguments.once`: two arguments whose texts are wanted together have one each.
pub noinline fn primitiveArgument(isolate: *Isolate, info: *const FunctionCallbackInfo, index: c_int, place: u1) ?*CallText {
    const caches = existing(isolate) orelse make(isolate) orelse return null;
    const kept = &caches.arguments.once[place];
    const text = if (layout.smiArgument(info, index)) |integer|
        integerText(integer, kept.room[0..32])
    else if (layout.booleanArgument(isolate, info, index)) |given|
        if (given) "true" else "false"
    else number: {
        var read: ffi.ArgumentRead = undefined;
        var none: [1]u8 = undefined;
        FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &none, none.len);
        if (read.kind != .number) return null;
        break :number dom.reflection.numberToString(kept.room[0..32], read.number);
    };
    if (text.ptr != &kept.room) @memcpy(kept.room[0..text.len], text);
    kept.text = .about(kept.room[0..text.len]);
    return &kept.text;
}

/// `value` in decimal, at the start of `room`.
fn integerText(value: i32, room: *[32]u8) []const u8 {
    var digits: [11]u8 = undefined; // "-2147483648"
    var at: usize = digits.len;
    var rest: u32 = @abs(value);
    while (true) {
        at -= 1;
        digits[at] = '0' + @as(u8, @intCast(rest % 10));
        rest /= 10;
        if (rest == 0) break;
    }
    if (value < 0) {
        at -= 1;
        digits[at] = '-';
    }
    @memcpy(room[0 .. digits.len - at], digits[at..]);
    return room[0 .. digits.len - at];
}

/// `textArgument` of a String the table has not and `Arguments.otherText` cannot read, and of an agent's first.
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
    dom.character_data.letGoOfBlock(&kept.text);
    var read: ffi.ArgumentRead = undefined;
    if (!readInPlace(info, index, &read, &kept.room)) {
        protocol_agents.countReadPath(isolate, "argument_api_reads");
        FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, index, &read, &kept.room, longest_long);
    }
    if (read.kind != .string or !read.fits) return null;
    invariant.assert(read.length > longest, @src());
    // Its address now, as `Arguments.keep` reads it.
    const key: u32 = @truncate(layout.heapObjectArgument(info, index) orelse return null);
    kept.text = .about(kept.room[0..@intCast(read.length)]);
    kept.text.keeper = arguments.keeper;
    const slot = arguments.slotFor(Arguments.slotOf(key));
    long.slots[place] = slot;
    long.next = (place + 1) % long_count;
    return arguments.name(slot, key, &kept.text);
}

noinline fn makeLong(isolate: *Isolate, arguments: *Arguments) ?*LongTexts {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const long = storage.allocator.create(LongTexts) catch return null;
    long.* = .{};
    for (&long.texts) |*one| one.text.block = null;
    arguments.long = long;
    return long;
}

/// The text of the name a named interceptor is asked about (named_members.zig), as `textArgument` gives an argument's and
/// in the same table: V8 has one String for each name it looks up, so the property's next read finds it by its address,
/// until a collection begins. BORROWED for the call. Null for a name of more than `longest` bytes no direct member was
/// passed: the generic steps'.
pub inline fn propertyText(isolate: *Isolate, name: *const ffi.Name) ?*CallText {
    const key: u32 = @truncate(layout.nameString(name));
    if (existing(isolate)) |caches| {
        const arguments = &caches.arguments;
        const slot = Arguments.slotOf(key);
        if (arguments.keys.keys[slot] == key) {
            const text = arguments.texts[slot];
            if (comptime layout.compared) compareName(name, text.bytes());
            return text;
        }
    }
    return readPropertyText(isolate, name);
}

noinline fn readPropertyText(isolate: *Isolate, name: *const ffi.Name) ?*CallText {
    const caches = existing(isolate) orelse make(isolate) orelse return null;
    // V8 looks a property up by a String of its string table, which is flat.
    const object = layout.nameString(name);
    const key: u32 = @truncate(object);
    const first = Arguments.slotOf(key);
    if (caches.arguments.textBeside(key, first)) |text| {
        if (comptime layout.compared) compareName(name, text.bytes());
        return text;
    }
    protocol_agents.countReadPath(isolate, "property_name_reads");
    const text = caches.arguments.flatText(object, caches.arguments.placeFor(key, first, null)) orelse other: {
        var buffer: [longest]u8 = undefined;
        var length: c_int = 0;
        if (ffi.v8_String_ReadWtf8_Raw(@ptrCast(name), &buffer, buffer.len, &length) != 1) return null;
        // Where the String is now: the slot is V8's, which a collection updates.
        break :other caches.arguments.keepAs(@truncate(layout.nameString(name)), &buffer, @intCast(length));
    };
    if (comptime layout.compared) compareName(name, text.bytes());
    return text;
}

/// The text of the value a named interceptor's write is given (named_members.zig `answerWrite`), as `textArgument` gives a
/// call's second argument's and in the same table. BORROWED for the call. Null for a value that is no String of at most
/// `longest` ASCII letters, flat: the generic steps'.
pub inline fn writtenText(isolate: *Isolate, value: *const ffi.Value) ?*CallText {
    const object = layout.writtenObject(value) orelse return null;
    const caches = existing(isolate) orelse return null;
    const arguments = &caches.arguments;
    const key: u32 = @truncate(object);
    const slot = Arguments.slotOf(key);
    const text = if (arguments.keys.keys[slot] == key) arguments.texts[slot] else arguments.textBeside(key, slot) orelse arguments.flatText(object, arguments.placeFor(key, slot, &arguments.once[1])) orelse return null;
    if (comptime layout.compared) compareName(@ptrCast(value), text.bytes());
    return text;
}

fn compareName(name: *const ffi.Name, text: []const u8) void {
    var buffer: [longest_long]u8 = undefined;
    var length: c_int = 0;
    invariant.assert(ffi.v8_String_ReadWtf8_Raw(@ptrCast(name), &buffer, buffer.len, &length) == 1 and std.mem.eql(u8, buffer[0..@intCast(length)], text), @src());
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
    /// `seen` of the texts longer than `longest`, and those of them that were asked for twice: none before the first.
    seen_long: [LongResults.places]u32 = @splat(0),
    long: ?*LongResults = null,
};

/// Texts of `longest` + 1 to `longest_long` bytes, and the Strings made for them, each in the place its hash names.
const LongResults = struct {
    const places = 64;

    /// The Strings: the table has more places than are used here.
    strings: *ffi.ResultStrings,
    /// A place's text: how long it is, 0 for an empty place, its hash and its bytes.
    lengths: [places]u16 = @splat(0),
    hashes: [places]u32 = undefined,
    texts: [places][longest_long]u8 = undefined,

    inline fn keeps(bytes: []const u8) bool {
        return bytes.len -% (longest + 1) < longest_long - longest;
    }

    /// Of the text's length and its bytes at both ends and in the middle, as `Words`: two that differ elsewhere have one place, and
    /// what is found there is held against every byte.
    fn hashOf(bytes: []const u8) u32 {
        var mixed: u64 = bytes.len;
        for ([_]usize{ 0, 8, bytes.len / 2 - 4, bytes.len - 16, bytes.len - 8 }) |at| {
            mixed = (mixed ^ word(u64, bytes, at)) *% 0x9E37_79B9_7F4A_7C15;
            mixed ^= mixed >> 32;
        }
        return @truncate(mixed);
    }

    inline fn placeOf(hash: u32) std.math.IntFittingRange(0, places - 1) {
        return @truncate(hash >> 26);
    }

    /// Where `bytes` is.
    inline fn find(self: *const LongResults, bytes: []const u8) ?usize {
        const hash = hashOf(bytes);
        const place = placeOf(hash);
        if (self.lengths[place] != bytes.len or self.hashes[place] != hash) return null;
        return if (std.mem.eql(u8, self.texts[place][0..bytes.len], bytes)) place else null;
    }

    /// Where `bytes` is from here on, when it was asked for before; null the first time. The caller puts its String there and then says
    /// how long it is.
    fn placeFor(isolate: *Isolate, results: *Results, bytes: []const u8) ?usize {
        const hash = hashOf(bytes);
        const place = placeOf(hash);
        if (results.seen_long[place] != hash or hash == 0) {
            results.seen_long[place] = hash;
            return null;
        }
        const long = results.long orelse make: {
            const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
            const made = storage.allocator.create(LongResults) catch return null;
            made.* = .{ .strings = ffi.v8_ResultStrings_New() orelse {
                storage.allocator.destroy(made);
                return null;
            } };
            results.long = made;
            break :make made;
        };
        // Emptied first: a place that says it has a text has that text's String.
        long.lengths[place] = 0;
        long.hashes[place] = hash;
        @memcpy(long.texts[place][0..bytes.len], bytes);
        return place;
    }
};

/// A text of 1 to `longest` bytes as four words that, with its length, are equal for equal texts alone: the bytes at its
/// start and the bytes at its end, which overlap when it is shorter than both. The most common texts - a tag name, an id, a
/// class - are eight bytes or fewer and have one word that is not 0 (`Words.used`).
const Text = [4]u64;

/// A text's words, how many of them its length uses, and their hash.
const Words = struct {
    text: Text,
    hash: u32,

    fn of(bytes: []const u8) callconv(hot) Words {
        const n = bytes.len;
        if (n <= 8) return made(.{ short(bytes), 0, 0, 0 }, n, 1);
        if (n <= 16) return made(.{ word(u64, bytes, 0), word(u64, bytes, n - 8), 0, 0 }, n, 2);
        return made(.{ word(u64, bytes, 0), word(u64, bytes, 8), word(u64, bytes, n - 16), word(u64, bytes, n - 8) }, n, 4);
    }

    fn short(bytes: []const u8) callconv(hot) u64 {
        const n = bytes.len;
        if (n >= 4) return word(u32, bytes, 0) | @as(u64, word(u32, bytes, n - 4)) << 32;
        return bytes[0] | @as(u64, bytes[n / 2]) << 8 | @as(u64, bytes[n - 1]) << 16;
    }

    /// A multiplication a word: the product's high half has every bit of the word in it, and the slot is its top byte.
    fn made(text: Text, length: usize, comptime used: usize) callconv(hot) Words {
        var mixed: u64 = length;
        inline for (0..used) |i| {
            mixed = (mixed ^ text[i]) *% 0x9E37_79B9_7F4A_7C15;
            if (comptime i + 1 < used) mixed ^= mixed >> 32;
        }
        return .{ .text = text, .hash = @truncate(mixed >> 32) };
    }

    fn slot(self: Words) callconv(hot) Index {
        return @truncate(self.hash >> 24);
    }

    /// The words a text of `length` bytes uses are `other`'s.
    fn same(self: *const Words, other: *const Text, length: usize) callconv(hot) bool {
        if (self.text[0] != other[0]) return false;
        if (length <= 8) return true;
        if (self.text[1] != other[1]) return false;
        return length <= 16 or (self.text[2] == other[2] and self.text[3] == other[3]);
    }
};

fn word(comptime T: type, bytes: []const u8, at: usize) callconv(hot) T {
    return @bitCast(bytes[at..][0..@sizeOf(T)].*);
}

/// `bytes`, WTF-8, as the call's result, when the agent has a String for it. False, and nothing set, when it has none:
/// the caller makes one (`keepResult`).
pub fn returnKept(isolate: *Isolate, info: *const FunctionCallbackInfo, bytes: []const u8) callconv(hot) bool {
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

/// `returnKept` of a text longer than `longest`.
pub fn returnLong(isolate: *Isolate, info: *const FunctionCallbackInfo, bytes: []const u8) bool {
    if (!LongResults.keeps(bytes)) return false;
    const long = (existing(isolate) orelse return false).results.long orelse return false;
    layout.returnKeptString(info, long.strings, long.find(bytes) orelse return false);
    if (comptime layout.compared) invariant.assert(ffi.v8_FunctionCallbackInfo_DebugReturnIsText(info, bytes.ptr, @intCast(bytes.len)), @src());
    protocol_agents.countReadPath(isolate, "result_string_hits");
    return true;
}

/// `returnLong` of an interceptor's call.
pub fn returnLongProperty(isolate: *Isolate, info: *const PropertyCallbackInfo, bytes: []const u8) bool {
    if (!LongResults.keeps(bytes)) return false;
    const long = (existing(isolate) orelse return false).results.long orelse return false;
    layout.returnKeptPropertyString(info, long.strings, long.find(bytes) orelse return false);
    if (comptime layout.compared) invariant.assert(ffi.v8_PropertyCallbackInfo_DebugReturnIsText(info, bytes.ptr, @intCast(bytes.len)), @src());
    protocol_agents.countReadPath(isolate, "result_string_hits");
    return true;
}

/// The call's result was just made from `bytes`: keep it, if `bytes` was asked for before.
pub fn keepResult(info: *const FunctionCallbackInfo, bytes: []const u8) void {
    keepAny(layout.isolateOf(info), .{ .call = info }, bytes);
}

/// `returnKept` of an interceptor's call: the value of the property is `bytes`.
pub inline fn returnKeptProperty(isolate: *Isolate, info: *const PropertyCallbackInfo, bytes: []const u8) bool {
    if (bytes.len -% 1 >= longest) return false;
    const results = &(existing(isolate) orelse return false).results;
    const words = Words.of(bytes);
    const slot = words.slot();
    if (results.lengths[slot] != bytes.len or !words.same(&results.texts[slot], bytes.len)) return false;
    layout.returnKeptPropertyString(info, results.strings, slot);
    if (comptime layout.compared) invariant.assert(ffi.v8_PropertyCallbackInfo_DebugReturnIsText(info, bytes.ptr, @intCast(bytes.len)), @src());
    protocol_agents.countReadPath(isolate, "result_string_hits");
    return true;
}

/// `keepResult` of an interceptor's call.
pub fn keepPropertyResult(isolate: *Isolate, info: *const PropertyCallbackInfo, bytes: []const u8) void {
    keepAny(isolate, .{ .property = info }, bytes);
}

/// `bytes`, a text a call into script passes, in the form that call takes it (ffi.KnownValue): the String the agent keeps
/// of it, or its bytes. A short one is kept from its second time on, as a result is, but for one whose place `before`, the
/// call's other values, need. Null for a text that is no UTF-8: one with a lone surrogate.
pub fn known(isolate: *Isolate, bytes: []const u8, before: []const ffi.KnownValue) ?ffi.KnownValue {
    if (bytes.len -% 1 < longest) {
        if (existing(isolate) orelse make(isolate)) |caches| {
            const results = &caches.results;
            const words = Words.of(bytes);
            const slot = words.slot();
            const kept: ffi.KnownValue = .{ .kind = .kept, .length = slot, .of = .{ .kept = results.strings } };
            if (results.lengths[slot] == bytes.len and words.same(&results.texts[slot], bytes.len)) {
                protocol_agents.countReadPath(isolate, "result_string_hits");
                return kept;
            }
            if (results.seen[slot] != words.hash or words.hash == 0) {
                results.seen[slot] = words.hash;
            } else if (!takesSlot(before, slot)) {
                const ascii = isAscii(bytes);
                if (!ascii and value_operations.hasSurrogateCodePoint(bytes)) return null;
                results.lengths[slot] = 0;
                if (ffi.v8_ResultStrings_KeepText(results.strings, slot, isolate, bytes.ptr, @intCast(bytes.len), ascii)) {
                    results.texts[slot] = words.text;
                    results.lengths[slot] = @intCast(bytes.len);
                    return kept;
                }
            }
        }
    }
    if (bytes.len > std.math.maxInt(c_int)) return null;
    const ascii = isAscii(bytes);
    if (!ascii and value_operations.hasSurrogateCodePoint(bytes)) return null;
    return .{ .kind = if (ascii) .ascii else .utf8, .length = @intCast(bytes.len), .of = .{ .bytes = bytes.ptr } };
}

/// Whether one of `values` is the kept String in `slot`.
fn takesSlot(values: []const ffi.KnownValue, slot: Index) bool {
    for (values) |value| if (value.kind == .kept and value.length == slot) return true;
    return false;
}

fn isAscii(bytes: []const u8) bool {
    for (bytes) |byte| if (byte >= 0x80) return false;
    return true;
}

const AnyCall = union(enum) { call: *const FunctionCallbackInfo, property: *const PropertyCallbackInfo };

fn keepAny(isolate: *Isolate, info: AnyCall, bytes: []const u8) void {
    if (bytes.len == 0 or bytes.len > longest_long) return;
    const results = &(existing(isolate) orelse make(isolate) orelse return).results;
    if (LongResults.keeps(bytes)) {
        const place = LongResults.placeFor(isolate, results, bytes) orelse return;
        if (keepString(results.long.?.strings, place, info)) results.long.?.lengths[place] = @intCast(bytes.len);
        return;
    }
    const words = Words.of(bytes);
    const slot = words.slot();
    if (results.seen[slot] != words.hash or words.hash == 0) {
        results.seen[slot] = words.hash;
        return;
    }
    // Emptied first: a slot that says it has a text has that text's String.
    results.lengths[slot] = 0;
    if (!keepString(results.strings, slot, info)) return;
    results.texts[slot] = words.text;
    results.lengths[slot] = @intCast(bytes.len);
}

fn keepString(strings: *ffi.ResultStrings, slot: usize, info: AnyCall) bool {
    return switch (info) {
        .call => |call| ffi.v8_ResultStrings_Keep(strings, @intCast(slot), call),
        .property => |property| ffi.v8_ResultStrings_KeepProperty(strings, @intCast(slot), property),
    };
}

// ============================================================================
// Tests (the tables with an engine: tests/v8/bind621_string_caches_test.zig)
// ============================================================================

const testing = std.testing;

test "a text is copied whole and nothing past it, and a character past ASCII is seen wherever it is" {
    var from: [100]u8 = undefined;
    for (&from, 0..) |*byte, i| byte.* = @intCast(' ' + i % 95);
    for (0..from.len) |length| {
        var to: [101]u8 = @splat(0xaa);
        try testing.expect(copyAscii(&to, from[0..length]));
        try testing.expectEqualStrings(from[0..length], to[0..length]);
        for (to[length..]) |byte| try testing.expectEqual(@as(u8, 0xaa), byte);
        for (0..length) |at| {
            const kept = from[at];
            defer from[at] = kept;
            from[at] = if (at % 2 == 0) 0x80 else 0xff;
            try testing.expect(!copyAscii(&to, from[0..length]));
        }
        // One just behind the text is not the text's.
        if (length > 0) try testing.expect(copyAscii(&to, from[0 .. length - 1]));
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
