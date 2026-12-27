//! A string a script passes to a direct member, with what is known of it (lane bind621, GitHub #621).
//!
//! `document.getElementById('app')` in a loop passes one String; the V8 adapter keeps such a String's text for the next
//! call (engines/v8/string_caches.zig). What a member then works out from the text - the number of the attribute value it
//! is, whether it has an ASCII upper alpha to lowercase, its parse as a selector, its place among HTML's tag names - is the
//! same each time too, or nearly, so it is kept with the text, once asked. Blink's String is a StringImpl, which keeps its is-lower-ASCII flag and whether it
//! is the one AtomicString of its text in its header (platform/wtf/text/string_impl.h, hash_and_flags_).
const std = @import("std");
const hot = @import("invariant").hot;
const runtime = @import("runtime");
const names = @import("names.zig");
const SelectorQueryCache = @import("selector").SelectorQueryCache;
const ValueId = @import("attribute_values.zig").ValueId;

/// A text of `most` bytes or fewer - a name, an id, a class, an enumerated state: most of what a page asks with - as two
/// words: the bytes at its start and the bytes at its end, which overlap when it is shorter than both. Two texts of one
/// length are the same exactly when their words are.
///
/// Read once where the text is, they are its hash, its compare and its case with no further load: `getElementById('row-' + i)`
/// loaded the bytes for each of them in turn, and waited each time for the two stores that had just written them side by side
/// (lane sel667, GitHub #595).
pub const Words = extern struct {
    first: u64 = 0,
    last: u64 = 0,

    pub const most = 16;
    const each = 0x0101010101010101;

    /// The words of the `length` bytes at `text`, `most` or fewer.
    ///
    /// Two numbers until the one return: with an answer made at each return, each was two stores side by side that whoever
    /// kept the words read back in one load, and such a load waits until both stores are in the cache - 95 of the 257 cycles
    /// of a `getElementById('row-' + i)` (GitHub #551).
    pub inline fn of(text: [*]const u8, length: usize) Words {
        var first: u64 = 0;
        var last: u64 = 0;
        if (length >= 8) {
            first = @bitCast(text[0..8].*);
            last = @bitCast(text[length - 8 ..][0..8].*);
        } else if (length >= 4) {
            first = @as(u32, @bitCast(text[0..4].*));
            last = @as(u32, @bitCast(text[length - 4 ..][0..4].*));
        } else if (length != 0) {
            first = @as(u64, text[0]) | @as(u64, text[length / 2]) << 8 | @as(u64, text[length - 1]) << 16;
        }
        return .{ .first = first, .last = last };
    }

    /// `of`, and the bytes copied to `to`. The bytes behind the last one are not touched, on either side.
    pub inline fn copy(noalias to: [*]u8, noalias from: [*]const u8, length: usize) Words {
        const words: Words = .of(from, length);
        words.write(to, length);
        return words;
    }

    /// The bytes they are the words of, `length` of them, written to `to`.
    pub inline fn write(self: Words, to: [*]u8, length: usize) void {
        if (length >= 8) {
            to[0..8].* = @bitCast(self.first);
            to[length - 8 ..][0..8].* = @bitCast(self.last);
        } else if (length >= 4) {
            to[0..4].* = @bitCast(@as(u32, @truncate(self.first)));
            to[length - 4 ..][0..4].* = @bitCast(@as(u32, @truncate(self.last)));
        } else if (length != 0) {
            to[0] = @truncate(self.first);
            to[length / 2] = @truncate(self.first >> 8);
            to[length - 1] = @truncate(self.first >> 16);
        }
    }

    pub inline fn same(self: Words, other: Words) bool {
        return (self.first ^ other.first) | (self.last ^ other.last) == 0;
    }

    pub inline fn isAscii(self: Words) bool {
        return (self.first | self.last) & (each * 0x80) == 0;
    }

    /// Whether one of the bytes, all ASCII, is an upper alpha: a byte plus 0x3f has its top bit from 'A' on, plus 0x25 from
    /// '[' on, and carries into no other.
    fn hasUpper(self: Words) bool {
        const first = (self.first +% each * 0x3f) & ~(self.first +% each * 0x25);
        const last = (self.last +% each * 0x3f) & ~(self.last +% each * 0x25);
        return (first | last) & (each * 0x80) != 0;
    }

    /// What dom.attribute_values.hashOf answers for the `length` bytes: one multiplication whose halves are mixed (Wyhash's
    /// own step, `mum`, with its first two secrets). The length keeps "a" and "aa" apart, multiplied first so that it meets
    /// every byte of the last word: as it was, it met the lowest one alone, and "baaa" and "baaaaaa" were one hash.
    pub inline fn hash(self: Words, length: usize) u64 {
        const product = @as(u128, self.first ^ 0xa0761d6478bd642f) *% (self.last ^ 0xe7037ed1a0b428db ^ length *% 0x9E3779B97F4A7C15);
        return @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
    }
};

/// What is known of one text; the bytes are right behind it (`Kept`).
///
/// A member is given its address, one word, and nothing else: a slice and a pointer beside it were three, written one by one
/// where the text was found and read back two at a time (lane sel667, GitHub #689; tests/dom/sel667_one_word_test.zig says
/// what that costs). BORROWED for the call: a direct member runs nothing that could replace the text.
pub const CallText = extern struct {
    /// What the last one that was asked about the text found, and the stamp it had then: a document's cache, the parse it
    /// keeps of the text as a selector (selector.SelectorQueryCache); an object with named properties, the place of the name
    /// (name_answers.NameAnswers). A stamp is given once in an agent (agent_hosts.stampsOf) and its owner takes
    /// another when what it found may be no more, so it says whose the other word is, and that it is so still: read by the
    /// one whose stamp it is, and by nobody else. No owner has 0.
    found_stamp: u64 = 0,
    found: Found = .{ .place = 0 },
    /// The attribute value with these bytes, as it was found last: a guess, which only
    /// dom.attribute_values.Table.recall reads - its record may be gone and its number another's.
    value: ValueId = .empty,
    /// How many bytes the text has.
    len: u16,
    case: Case = .unknown,
    attribute_name: AttributeName = .unknown,
    /// The bytes' place among HTML's tag names (`tagOf`), among SVG's and among MathML's: `no_tag` when they are none of them,
    /// `tag_unasked` until then.
    html_tag: u8 = tag_unasked,
    svg_tag: u8 = tag_unasked,
    mathml_tag: u8 = tag_unasked,
    /// How many UTF-16 code units `block` has; the text's own number once there is one.
    units: u16 = 0,
    /// Whose the text is for longer than the call: the table of an agent that has a place for its String. Null for one read for a
    /// call alone, whose place the next String's takes.
    keeper: ?*Keeper = null,
    /// The bytes as a Text or a Comment made of them has them: its block, which the next one made of the String has with it
    /// (dom.character_data Data.Holders). One of those that have it is this text; null for none, before the first.
    block: ?[*]const u8 = null,
    /// The bytes of a text of `Words.most` or fewer again; zero for a longer one.
    words: Words = .{},

    /// The heap that the blocks of its Browser's texts come from, the figure they are in, and how many of them its texts have.
    pub const Keeper = struct { allocator: std.mem.Allocator, memory: *runtime.gc.ExternalMemory, held: u32 = 0 };

    pub const Found = extern union { selector: *SelectorQueryCache.Entry, place: usize };

    pub const Case = enum(u8) { unknown, no_upper, has_upper };
    pub const AttributeName = enum(u8) { unknown, plain, other };
    pub const Short = Words;

    const no_tag: u8 = 0xff;
    const tag_unasked: u8 = 0xfe;
    /// The most tag names there can be.
    pub const max_tags = tag_unasked;
    /// A place among HTML's tag names (html_core.tag_name_intern.html_tag_names): what a direct member that makes an element of
    /// a name is given of it.
    pub const HtmlTag = enum(u8) { _ };
    /// A name of an element of HTML's, SVG's or MathML's (dom.prepared_elements.placeOf): what a direct member that makes an element
    /// of a namespace and a name is given of the two.
    pub const ElementPlace = enum(u16) { _ };
    /// The namespaces whose element names have a table (html_core.tag_name_intern).
    pub const Tabled = enum { html, svg, mathml };

    /// `text` with nothing known of it but what its bytes are.
    pub inline fn about(text: []const u8) CallText {
        return .{ .len = @intCast(text.len), .words = if (text.len <= Words.most) .of(text.ptr, text.len) else .{} };
    }

    /// A text with room for `capacity` bytes behind it.
    pub fn Kept(comptime capacity: usize) type {
        return extern struct {
            text: CallText,
            room: [capacity]u8,

            comptime {
                if (@offsetOf(@This(), "room") != @sizeOf(CallText)) @compileError("a text's bytes are right behind what is known of it");
            }

            /// `content` with nothing known of it (a test's; the adapter reads its Strings into `room`).
            pub fn of(content: []const u8) @This() {
                var kept: @This() = .{ .text = .about(content), .room = undefined };
                @memcpy(kept.room[0..content.len], content);
                return kept;
            }
        };
    }

    pub fn bytes(self: *const CallText) callconv(hot) []const u8 {
        const start: [*]const u8 = @ptrCast(self);
        return (start + @sizeOf(CallText))[0..self.len];
    }

    /// The bytes that a node is given, or the ones of the String's text that it is given: a `[]const u8` or a `*CallText`.
    pub inline fn bytesOf(given: anytype) []const u8 {
        return if (comptime @TypeOf(given) == *CallText) given.bytes() else given;
    }

    /// The bytes' place among the tag names of `namespace`, or null when they are none of them, exactly as written. `placeOf` is the
    /// table's (html_core.tag_name_intern.htmlTagPlace and its likes), asked once a text.
    pub inline fn tagOf(self: *CallText, comptime namespace: Tabled, comptime placeOf: fn (name: []const u8) ?u8) ?u8 {
        const tag = &@field(self, @tagName(namespace) ++ "_tag");
        if (tag.* == tag_unasked) tag.* = placeOf(self.bytes()) orelse no_tag;
        return if (tag.* == no_tag) null else tag.*;
    }

    /// The bytes in ASCII lowercase are the bytes.
    pub inline fn isLowercase(self: *CallText) bool {
        if (self.case == .unknown) self.case = caseOf(self);
        return self.case == .no_upper;
    }

    /// None of the bytes is part of a character past U+007F: a USVString and a ByteString are this text then, with nothing to convert.
    pub inline fn isAscii(self: *const CallText) bool {
        if (self.len <= Words.most) return self.words.isAscii();
        for (self.bytes()) |byte| if (byte >= 0x80) return false;
        return true;
    }

    noinline fn caseOf(self: *const CallText) Case {
        if (self.len <= Words.most and self.words.isAscii()) return if (self.words.hasUpper()) .has_upper else .no_upper;
        for (self.bytes()) |byte| if (std.ascii.isUpper(byte)) return .has_upper;
        return .no_upper;
    }

    /// The bytes are a valid attribute local name (DOM 1.4) that ASCII lowercase leaves as it is: the name `setAttribute`
    /// looks for and gives, on every element.
    pub inline fn isPlainAttributeName(self: *CallText) bool {
        if (self.attribute_name == .unknown) self.attribute_name = if (self.isLowercase() and names.isValidAttributeLocalName(self.bytes())) .plain else .other;
        return self.attribute_name == .plain;
    }

    /// dom.attribute_values.hashOf of the bytes.
    pub inline fn hash(self: *const CallText) u64 {
        return if (self.len <= Words.most) self.words.hash(self.len) else @import("attribute_values.zig").hashOf(self.bytes());
    }

    /// Whether the bytes are `text`'s.
    pub inline fn is(self: *const CallText, text: []const u8) bool {
        if (text.len != self.len) return false;
        return if (text.len <= Words.most) self.words.same(.of(text.ptr, text.len)) else std.mem.eql(u8, self.bytes(), text);
    }
};

/// The second parameter of a direct member whose operation has one argument, an optional one: the member answers the call that
/// leaves it out - `node.getRootNode()` - and the generic callback any other.
pub const Omitted = enum { omitted };

/// An optional `unsigned long` of a direct member that makes an object, `default` where the call gives none or undefined. A number, and no
/// `?u32`: that one was put together in memory from two words and read back as one, which the processor waits for.
pub fn NumberOr(comptime default: u32) type {
    return enum(u32) {
        given_none = default,
        _,

        pub inline fn value(self: @This()) u32 {
            return @backingInt(self);
        }
    };
}

/// The one argument of a direct member that reads bytes: an ArrayBuffer, or a view of one, whose memory is this agent's alone and which
/// script cannot resize; any other is the generic callback's. BORROWED until V8 allocates next: the member makes nothing before it is done
/// with them, and a text it answers with may stand in them.
pub const CallBytes = struct { bytes: []const u8 };

/// The one argument of a direct member that reads a String's characters and not its text: each is below U+0100 and one byte here; a
/// String with another character is the generic callback's. BORROWED, as `CallBytes` is. Its result is of a type of its own, which writes
/// itself where the binding has room for it:
///
///     pub fn most(self) usize                           no more characters than these
///     pub fn write(self, room: []u8) ?[]const u8        the characters it wrote, or null for the generic callback's to answer
pub const CallCharacters = struct { characters: []const u8 };

/// The USVString argument of a direct member that reads nothing of it: its result says what the engine, which has the String, makes of it. Any
/// other value is the generic callback's.
pub const CallString = struct {};
/// The second argument of one, a Uint8Array whose memory is this agent's alone and which script cannot resize.
pub const CallArray = struct {};
/// What the engine makes of a `CallString`: a new Uint8Array of its UTF-8, the call's result;
pub const Utf8 = struct {};
/// or its UTF-8 in the `CallArray`, as many whole code points as there is room for, and a new object that says how many UTF-16 code units
/// were `read` and how many bytes `written`.
pub const Utf8Into = struct {};

/// The object a direct member is asked of, for one that needs the object as well as its State: a getter that may have to do the
/// work of the generic one, which is given the object.
pub fn WithState(comptime State: type) type {
    return struct { instance: *const @import("runtime").Instance, state: *const State };
}

/// The same for a writer, which is given both to write.
pub fn ToWrite(comptime State: type) type {
    return struct { instance: *@import("runtime").Instance, state: *State };
}

/// The result of a direct member whose operation answers with a list of texts, which the member writes. Each is BORROWED, as a text
/// result is: the binding makes a String of it before anything else runs.
pub const TextList = struct {
    count: usize,
    texts: [capacity][]const u8,

    pub const capacity = 16;

    /// False when there is no room: the member then asks for the generic callback.
    pub inline fn add(self: *TextList, text: []const u8) bool {
        if (self.count == capacity) return false;
        self.texts[self.count] = text;
        self.count += 1;
        return true;
    }

    pub inline fn slice(self: *const TextList) []const []const u8 {
        return self.texts[0..self.count];
    }
};

test "a list of texts holds as many as there is room for, in order" {
    const testing = std.testing;
    var list: TextList = .{ .count = 0, .texts = undefined };
    try testing.expectEqual(0, list.slice().len);
    for (0..TextList.capacity) |i| try testing.expect(list.add(if (i % 2 == 0) "even" else "odd"));
    try testing.expect(!list.add("one more"));
    try testing.expectEqual(TextList.capacity, list.slice().len);
    for (list.slice(), 0..) |text, i| try testing.expectEqualStrings(if (i % 2 == 0) "even" else "odd", text);
}

test "a text's bytes are behind it, and its case is read once" {
    const testing = std.testing;
    const Kept = CallText.Kept(32);
    var kept: Kept = .of("data-id");
    const text = &kept.text;
    try testing.expectEqualStrings("data-id", text.bytes());
    try testing.expect(text.isLowercase());
    try testing.expectEqual(CallText.Case.no_upper, text.case);
    var other: Kept = .of("viewBox");
    try testing.expect(!other.text.isLowercase());
    try testing.expectEqual(CallText.Case.has_upper, other.text.case);
    // Its place among the tag names is asked of the table once too, and none is an answer: a second table is not asked.
    const tables = struct {
        fn first(name: []const u8) ?u8 {
            return if (std.mem.eql(u8, name, "data-id")) 7 else null;
        }
        fn second(_: []const u8) ?u8 {
            return 9;
        }
    };
    try testing.expectEqual(@as(?u8, 7), text.tagOf(.html, tables.first));
    try testing.expectEqual(@as(?u8, null), other.text.tagOf(.html, tables.first));
    try testing.expectEqual(@as(?u8, 7), text.tagOf(.html, tables.second));
    try testing.expectEqual(@as(?u8, null), other.text.tagOf(.html, tables.second));
    // Each namespace's by itself: a title is an element of HTML's and of SVG's.
    try testing.expectEqual(@as(?u8, 9), text.tagOf(.svg, tables.second));
    try testing.expectEqual(@as(?u8, 9), other.text.tagOf(.mathml, tables.second));
    try testing.expectEqual(@as(?u8, null), other.text.tagOf(.svg, tables.first));
    // ASCII lowercase leaves every other letter alone: E with an acute accent is its own.
    var accented: Kept = .of("\xc3\x89");
    try testing.expect(accented.text.isLowercase());
    try testing.expect(!accented.text.isAscii() and text.isAscii());
    var long: Kept = .of("a name of more bytes, \xc3\x89");
    try testing.expect(!long.text.isAscii());
    var empty: Kept = .of("");
    try testing.expectEqualStrings("", empty.text.bytes());
    // An attribute's name: at least one character, none of them whitespace, NULL, `/`, `=` or `>`, nor to lowercase.
    for ([_][]const u8{ "", "a b", "a=", "a/b", "a>", "\x00", "ID" }) |other_name| {
        var kept_name: Kept = .of(other_name);
        try testing.expect(!kept_name.text.isPlainAttributeName());
        try testing.expectEqual(CallText.AttributeName.other, kept_name.text.attribute_name);
    }
    try testing.expect(text.isPlainAttributeName() and accented.text.isPlainAttributeName());
    // The adapter keeps one with each text it keeps: 40 bytes, and 8 for the places among the tag names.
    // One line of the cache.
    try testing.expectEqual(64, @sizeOf(CallText));
}

test "a short text's words are its bytes, whatever its length" {
    const testing = std.testing;
    // The bytes on both sides of the upper alphas, and the first and the last of all.
    const bytes = "aZ[@A`z{0~\x00\x7fMmQq-_";
    comptime std.debug.assert(bytes.len > Words.most + 1);
    for (0..Words.most + 1) |length| {
        var text = bytes[0..bytes.len].*;
        var to: [Words.most + 2]u8 = @splat(0xaa);
        const words: Words = .copy(to[1..].ptr, &text, length);
        try testing.expectEqualSlices(u8, text[0..length], to[1..][0..length]);
        try testing.expectEqual(0xaa, to[0]);
        for (to[1 + length ..]) |byte| try testing.expectEqual(0xaa, byte);
        try testing.expect(words.isAscii() and words.same(.of(&text, length)));
        const upper = for (text[0..length]) |byte| {
            if (std.ascii.isUpper(byte)) break true;
        } else false;
        try testing.expectEqual(upper, words.hasUpper());
        for (0..length) |at| {
            defer text[at] = bytes[at];
            text[at] = bytes[at] ^ 1;
            try testing.expect(!words.same(.of(&text, length)));
            // Every other a letter in lower case: one upper alpha is seen wherever it is.
            var alone: [Words.most]u8 = @splat('x');
            alone[at] = 'Q';
            try testing.expect(Words.of(&alone, length).hasUpper());
            alone[at] = '[';
            try testing.expect(!Words.of(&alone, length).hasUpper());
            alone[at] = 0x80;
            try testing.expect(!Words.of(&alone, length).isAscii());
        }
    }
}
