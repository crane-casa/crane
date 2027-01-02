//! The letters of a picture (GitHub #717): what a font file has for a character, its outline, and how much of each pixel that covers. The raster and the PDF
//! writer read fonts with it, and the plain drawer; it knows nothing of a page, and what it is given may be any bytes.
//!
//! | File | What |
//! |---|---|
//! | font.zig | a file that is open: letters by character, widths, outlines |
//! | characters.zig | `cmap` |
//! | glyf.zig | outlines of TrueType |
//! | cff.zig | those of PostScript |
//! | compositions.zig | a letter and its mark as one character |
//! | coloured.zig | letters in colours: small pictures, and layers of others |
//! | painted.zig | letters that are drawings of others, with gradients, turns and blend modes |
//! | ligatures.zig | one letter for several |
//! | rules.zig | all that a font does with letters beside one another |
//! | syllables.zig | the syllables of the scripts of India, by those rules |
//! | mainland.zig | those of Khmer, Burmese, Thai and Lao |
//! | universal.zig | those of Sinhala, Tibetan, Javanese and fifty more |
//! | grammar.zig | where a syllable ends |
//! | words.zig | what a font has for them, and how wide its words are |
//! | morx.zig | the same as Apple's own fonts have it |
//! | substitutes.zig | one letter for another, where a style asks for it |
//! | variations.zig | where a variable font stands, and what that adds to its numbers |
//! | outline.zig | an outline, and how a bolder and a slanted one is made of it |
//! | coverage.zig | how much of each pixel an outline covers |
//! | masks.zig | that of letters, kept for the next one |
//! | math.zig | what a font says of formulas, and how its signs grow |
//! | builtin.zig | the fonts for a page that brings none |

pub const Font = @import("font.zig").Font;
pub const coloured = @import("coloured.zig");
pub const painted = @import("painted.zig");
pub const facts = @import("facts.zig");
pub const joining = @import("joining.zig");
pub const arabic = @import("arabic.zig");
pub const compositions = @import("compositions.zig");
pub const arabic_marks = @import("arabic_marks.zig");
pub const bidi = @import("bidi.zig");
pub const marks = @import("marks.zig");
pub const math = @import("math.zig");
pub const syllables = @import("syllables.zig");
pub const fractions = @import("fractions.zig");
pub const words = @import("words.zig");
pub const Place = @import("variations.zig").Place;
pub const Look = @import("outline.zig").Look;
pub const Outline = @import("outline.zig").Outline;
pub const Ligature = @import("ligatures.zig").Ligature;
pub const Feature = @import("substitutes.zig").Feature;
pub const Substitutes = @import("substitutes.zig").Substitutes;
pub const goDown = @import("substitutes.zig").goDown;
pub const Adjustments = @import("adjustments.zig").Adjustments;
pub const halves = @import("halves.zig");
pub const Mask = @import("coverage.zig").Mask;
pub const cover = @import("coverage.zig").cover;
pub const Masks = @import("masks.zig").Masks;
pub const builtin = @import("builtin.zig");
/// Fonts for the tests of who uses this.
pub const made_fonts = @import("made_fonts.zig");
/// A font every number of which is known, for the tests of who uses this.
pub const sample = @import("display_list").samples.font.data;

test {
    _ = @import("outline.zig");
    _ = @import("characters.zig");
    _ = @import("coloured.zig");
    _ = @import("painted.zig");
    _ = @import("facts.zig");
    _ = @import("joining.zig");
    _ = @import("arabic.zig");
    _ = @import("arabic_marks.zig");
    _ = @import("bidi.zig");
    _ = @import("compositions.zig");
    _ = @import("marks.zig");
    _ = @import("math.zig");
    _ = @import("rules.zig");
    _ = @import("fractions.zig");
    _ = @import("adjustments.zig");
    _ = @import("halves.zig");
    _ = @import("syllables.zig");
    _ = @import("words.zig");
    _ = @import("mainland.zig");
    _ = @import("universal.zig");
    _ = @import("syllables_test.zig");
    _ = @import("morx.zig");
    _ = @import("coverage.zig");
    _ = @import("masks.zig");
    _ = @import("fitting.zig");
    _ = @import("glyphs_test.zig");
    _ = @import("kinds_test.zig");
    _ = @import("damage_test.zig");
}
