//! A short string a script passes to a direct member, with what is known of it (lane bind621, GitHub #621).
//!
//! `document.getElementById('app')` in a loop passes one String; the V8 adapter keeps such a String's text for the next
//! call (engines/v8/string_caches.zig). What a member then works out from the text - the number of the attribute value it
//! is, whether it has an ASCII upper alpha to lowercase - is the same each time too, or nearly, so it is kept beside the
//! text, once asked. Blink's String is a StringImpl, which keeps its is-lower-ASCII flag and whether it is the one
//! AtomicString of its text in its header (platform/wtf/text/string_impl.h, hash_and_flags_); this is the same knowledge
//! for bytes with no header.
const std = @import("std");
const SelectorQueryCache = @import("selector").SelectorQueryCache;
const ValueId = @import("attribute_values.zig").ValueId;

/// The text is BORROWED for the call: a direct member runs nothing that could replace it.
pub const CallText = struct {
    bytes: []const u8,
    /// Where what is known of `bytes` is kept.
    known: *Known,

    pub const Known = struct {
        /// The attribute value with these bytes, as it was found last: a guess, which only
        /// dom.attribute_values.Table.recall reads - its record may be gone and its number another's.
        value: ValueId = .empty,
        case: Case = .unknown,
        /// `bytes` as a selector: the parse a document's cache keeps of it, and that cache's stamp when it was asked
        /// (selector.SelectorQueryCache.stamp). Read only by a cache whose stamp is still that one: any other may have
        /// freed the entry, or be a cache that never had it.
        selector: ?*SelectorQueryCache.Entry = null,
        selector_stamp: u64 = 0,
    };

    pub const Case = enum(u8) { unknown, no_upper, has_upper };

    /// `bytes` in ASCII lowercase is `bytes`.
    pub inline fn isLowercase(self: CallText) bool {
        if (self.known.case == .unknown) self.known.case = caseOf(self.bytes);
        return self.known.case == .no_upper;
    }

    noinline fn caseOf(bytes: []const u8) Case {
        for (bytes) |byte| if (std.ascii.isUpper(byte)) return .has_upper;
        return .no_upper;
    }
};

test "a text's case is read once, and what is known of one is three words" {
    const testing = std.testing;
    var known: CallText.Known = .{};
    const text: CallText = .{ .bytes = "data-id", .known = &known };
    try testing.expect(text.isLowercase());
    try testing.expectEqual(CallText.Case.no_upper, known.case);
    var other: CallText.Known = .{};
    try testing.expect(!(CallText{ .bytes = "viewBox", .known = &other }).isLowercase());
    try testing.expectEqual(CallText.Case.has_upper, other.case);
    // ASCII lowercase leaves every other letter alone: E with an acute accent is its own.
    var accented: CallText.Known = .{};
    try testing.expect((CallText{ .bytes = "\xc3\x89", .known = &accented }).isLowercase());
    // The adapter keeps one beside each text it keeps.
    try testing.expectEqual(24, @sizeOf(CallText.Known));
}
