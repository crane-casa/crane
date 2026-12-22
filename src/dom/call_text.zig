//! A string a script passes to a direct member, with what is known of it (lane bind621, GitHub #621).
//!
//! `document.getElementById('app')` in a loop passes one String; the V8 adapter keeps such a String's text for the next
//! call (engines/v8/string_caches.zig). What a member then works out from the text - the number of the attribute value it
//! is, whether it has an ASCII upper alpha to lowercase, its parse as a selector - is the same each time too, or nearly, so
//! it is kept with the text, once asked. Blink's String is a StringImpl, which keeps its is-lower-ASCII flag and whether it
//! is the one AtomicString of its text in its header (platform/wtf/text/string_impl.h, hash_and_flags_).
const std = @import("std");
const SelectorQueryCache = @import("selector").SelectorQueryCache;
const ValueId = @import("attribute_values.zig").ValueId;

/// What is known of one text; the bytes are right behind it (`Kept`).
///
/// A member is given its address, one word, and nothing else: a slice and a pointer beside it were three, written one by one
/// where the text was found and read back two at a time (lane sel667, GitHub #689; tests/dom/sel667_one_word_test.zig says
/// what that costs). BORROWED for the call: a direct member runs nothing that could replace the text.
pub const CallText = extern struct {
    /// The text as a selector: the parse a document's cache keeps of it, and that cache's stamp when it was asked
    /// (selector.SelectorQueryCache.stamp). Read only by a cache whose stamp is still that one: any other may have
    /// freed the entry, or be a cache that never had it.
    selector: ?*SelectorQueryCache.Entry = null,
    selector_stamp: u64 = 0,
    /// The attribute value with these bytes, as it was found last: a guess, which only
    /// dom.attribute_values.Table.recall reads - its record may be gone and its number another's.
    value: ValueId = .empty,
    /// How many bytes the text has.
    len: u16,
    case: Case = .unknown,

    pub const Case = enum(u8) { unknown, no_upper, has_upper };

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
                var kept: @This() = .{ .text = .{ .len = @intCast(content.len) }, .room = undefined };
                @memcpy(kept.room[0..content.len], content);
                return kept;
            }
        };
    }

    pub inline fn bytes(self: *const CallText) []const u8 {
        const start: [*]const u8 = @ptrCast(self);
        return (start + @sizeOf(CallText))[0..self.len];
    }

    /// The bytes in ASCII lowercase are the bytes.
    pub inline fn isLowercase(self: *CallText) bool {
        if (self.case == .unknown) self.case = caseOf(self.bytes());
        return self.case == .no_upper;
    }

    noinline fn caseOf(text: []const u8) Case {
        for (text) |byte| if (std.ascii.isUpper(byte)) return .has_upper;
        return .no_upper;
    }
};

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
    // ASCII lowercase leaves every other letter alone: E with an acute accent is its own.
    var accented: Kept = .of("\xc3\x89");
    try testing.expect(accented.text.isLowercase());
    var empty: Kept = .of("");
    try testing.expectEqualStrings("", empty.text.bytes());
    // The adapter keeps one with each text it keeps.
    try testing.expectEqual(24, @sizeOf(CallText));
}
