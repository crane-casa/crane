//! Where a line of text has room to give where it is justified (CSS Text 3 6.4, CSS Text 4 7.4 `text-justify`): behind which of its letters.

const platform = @import("platform");
const joining = @import("glyphs").joining;

pub const How = platform.LayoutStyle.TextJustify;

/// What stands for a box on a line that is no text.
pub const object = 0xFFFC;

/// Whether some of what a line has left goes between letters `a` and `b`, which are beside one another on it. `auto` is by the letters, whatever the language says: behind a space, and on both sides of
/// an ideograph, as in Chrome and Safari (Firefox 162 looks for a text in Chinese or Japanese).
pub fn isPlace(how: How, a: u21, b: u21) bool {
    return switch (how) {
        .none => false,
        .inter_word => isSpace(a),
        .auto => isSpace(a) or isIdeograph(a) or isIdeograph(b),
        // (None between letters of a script that joins them, whether these two are joined or not, as for `letter-spacing`: "it must not apply spacing between any pair of that script's typographic letter
        // units at all", CSS Text 3 7.2.1 and 6.4.4; Chrome 160, Firefox 162 and Safari 27.3. Nor is there any between two pictures, which are no characters: Chrome and Firefox.
        // What is behind the last letter of such a script is that letter's.)
        .inter_character => !joining.isJoining(a) and !(a == object and b == object),
    };
}

fn isSpace(letter: u21) bool {
    return switch (letter) {
        ' ', 0xA0, 0x1361 => true,
        else => false,
    };
}

/// Of Chinese and Japanese: ideographs, kana, bopomofo, and the signs that are as wide.
fn isIdeograph(letter: u21) bool {
    return switch (letter) {
        0x2E80...0x2FDF, 0x2FF0...0x312F, 0x3190...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF9F, 0xFFE0...0xFFE6, 0x1F200...0x1F2FF, 0x20000...0x3FFFF => true,
        else => false,
    };
}

test "a line has room behind its spaces, and beside its ideographs" {
    const testing = @import("std").testing;
    try testing.expect(isPlace(.auto, ' ', 'a') and !isPlace(.auto, 'a', 'b') and !isPlace(.auto, 'a', ' '));
    try testing.expect(isPlace(.auto, 0x6587, 0x5B57) and isPlace(.auto, 'a', 0x6587) and isPlace(.auto, 0x3002, 'a'));
    try testing.expect(!isPlace(.inter_word, 0x6587, 0x5B57) and !isPlace(.none, ' ', 'a'));
    try testing.expect(isPlace(.inter_character, 'a', 'b') and !isPlace(.inter_character, 0x628, 0x628) and !isPlace(.inter_character, 0x627, 0x628) and !isPlace(.inter_character, 0x628, 'a') and isPlace(.inter_character, 'a', 0x628));
}
