//! A short string a script passes to a direct member, with what is known of it (lane bind621, GitHub #621).
//!
//! `document.getElementById('app')` in a loop passes one String; the V8 adapter keeps such a String's text for the next
//! call (engines/v8/string_caches.zig). What a member then computes from the text alone - the hash its map is keyed by,
//! whether it has an ASCII upper alpha to lowercase - is the same each time too, so it is kept beside the text, once
//! asked. Blink's String is a StringImpl, which keeps its hash and its is-lower-ASCII flag in one word of its header
//! (platform/wtf/text/string_impl.h, hash_and_flags_); this is the same knowledge for bytes with no header. So is the
//! text's place among HTML's tag names, which Blink finds by the StringImpl's address.
const std = @import("std");
const SelectorQueryCache = @import("selector").SelectorQueryCache;

/// The text is BORROWED for the call: a direct member runs nothing that could replace it.
pub const CallText = struct {
    bytes: []const u8,
    /// Where the hash and the case are kept, both of `bytes` once known.
    known: *Known,

    pub const Known = struct {
        /// `std.hash_map.hashString(bytes)`; 0 while not asked (a text whose hash is 0 is hashed each time).
        hash: u64 = 0,
        case: Case = .unknown,
        /// `bytes`' place among HTML's tag names (`htmlTag`), `no_tag` when it is none of them, `tag_unasked` until then.
        html_tag: u8 = tag_unasked,
        /// `bytes` as a selector: the parse a document's cache keeps of it, and that cache's stamp when it was asked
        /// (selector.SelectorQueryCache.stamp). Read only by a cache whose stamp is still that one: any other may have
        /// freed the entry, or be a cache that never had it.
        selector: ?*SelectorQueryCache.Entry = null,
        selector_stamp: u64 = 0,
    };

    pub const Case = enum(u8) { unknown, no_upper, has_upper };

    const no_tag: u8 = 0xff;
    const tag_unasked: u8 = 0xfe;
    /// The most tag names there can be.
    pub const max_tags = tag_unasked;

    /// The hash a std.StringHashMap has `bytes` under.
    pub inline fn hash(self: CallText) u64 {
        if (self.known.hash == 0) self.known.hash = std.hash_map.hashString(self.bytes);
        return self.known.hash;
    }

    /// `bytes` in ASCII lowercase is `bytes`.
    pub inline fn isLowercase(self: CallText) bool {
        if (self.known.case == .unknown) self.known.case = caseOf(self.bytes);
        return self.known.case == .no_upper;
    }

    /// `bytes`' place among HTML's tag names, or null when it is none of them, exactly as written. `placeOf` is the
    /// table's (html_core.tag_name_intern.htmlTagPlace), asked once a text.
    pub inline fn htmlTag(self: CallText, comptime placeOf: fn (name: []const u8) ?u8) ?u8 {
        if (self.known.html_tag == tag_unasked) self.known.html_tag = placeOf(self.bytes) orelse no_tag;
        return if (self.known.html_tag == no_tag) null else self.known.html_tag;
    }

    noinline fn caseOf(bytes: []const u8) Case {
        for (bytes) |byte| if (std.ascii.isUpper(byte)) return .has_upper;
        return .no_upper;
    }

    /// A std.StringHashMap's context for a lookup by a text whose hash is known.
    pub const Lookup = struct {
        hashed: u64,

        pub inline fn hash(self: Lookup, _: []const u8) u64 {
            return self.hashed;
        }

        pub inline fn eql(_: Lookup, wanted: []const u8, key: []const u8) bool {
            return std.mem.eql(u8, wanted, key);
        }
    };
};

test "a text's hash is the one its map uses, and its case is read once" {
    const testing = std.testing;
    var map: std.StringHashMapUnmanaged(u32) = .empty;
    defer map.deinit(testing.allocator);
    try map.put(testing.allocator, "data-id", 7);
    var known: CallText.Known = .{};
    const text: CallText = .{ .bytes = "data-id", .known = &known };
    try testing.expectEqual(std.hash_map.hashString("data-id"), text.hash());
    try testing.expectEqual(text.hash(), known.hash);
    try testing.expectEqual(@as(?u32, 7), map.getAdapted(@as([]const u8, text.bytes), CallText.Lookup{ .hashed = text.hash() }));
    try testing.expect(text.isLowercase());
    try testing.expectEqual(CallText.Case.no_upper, known.case);
    var other: CallText.Known = .{};
    try testing.expect(!(CallText{ .bytes = "viewBox", .known = &other }).isLowercase());
    try testing.expectEqual(CallText.Case.has_upper, other.case);
    // Its place among the tag names is asked of the table once too, and none is an answer: a second table is not asked.
    const tables = struct {
        fn first(name: []const u8) ?u8 {
            return if (std.mem.eql(u8, name, "data-id")) 7 else null;
        }
        fn second(_: []const u8) ?u8 {
            return 9;
        }
    };
    const none: CallText = .{ .bytes = "viewBox", .known = &other };
    try testing.expectEqual(@as(?u8, 7), text.htmlTag(tables.first));
    try testing.expectEqual(@as(?u8, null), none.htmlTag(tables.first));
    try testing.expectEqual(@as(?u8, 7), text.htmlTag(tables.second));
    try testing.expectEqual(@as(?u8, null), none.htmlTag(tables.second));
    // ASCII lowercase leaves every other letter alone: E with an acute accent is its own.
    var accented: CallText.Known = .{};
    try testing.expect((CallText{ .bytes = "\xc3\x89", .known = &accented }).isLowercase());
}
