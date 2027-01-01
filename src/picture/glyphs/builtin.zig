//! The fonts that a page's text is drawn with where the page brings none: small ones that tools/fonts/make_built_in_faces.zig made, whose widths the layout has.
//!
//! There is no bold one of those for code, and none of them or of DejaVu's leans: who wants one takes the nearest and has it lean or be bolder (`Look`), as the three
//! browsers do with a family that has no such face.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub const Face = enum(u8) {
    serif,
    serif_bold,
    serif_italic,
    serif_bold_italic,
    sans,
    sans_bold,
    sans_italic,
    sans_bold_italic,
    mono,
    dejavu_serif,
    dejavu_serif_bold,
    /// The one with the most characters: what no other has may be in it.
    dejavu_sans,
    dejavu_sans_bold,
    dejavu_sans_mono,
    /// Signs of formulas alone, each with what makes it larger, and no letter: nothing is written in it, and no page can ask for it (`names`).
    math,

    fn file(face: Face) []const u8 {
        return switch (face) {
            inline else => |one| @embedFile("faces/" ++ @tagName(one) ++ ".ttf.gz"),
        };
    }
};

/// How many there are.
pub const count = @typeInfo(Face).@"enum".field_names.len;

/// The font that is called so, by its full name or by its PostScript name, in small letters or in capitals: null for none of ours. Each has the names of the released font that it is made of, and
/// those of the fonts that it is as wide as and is taken for wherever a page names their family (html_layout/text_metrics.zig `names`).
pub fn named(name: []const u8) ?Face {
    for (&names) |*one| for (one[1]) |own| if (std.ascii.eqlIgnoreCase(own, name)) return one[0];
    return null;
}

const names = [_]struct { Face, []const []const u8 }{
    .{ .serif, &.{ "Times New Roman", "TimesNewRomanPSMT", "Times", "Times Roman", "Times-Roman", "Liberation Serif", "LiberationSerif", "Tinos", "Tinos-Regular" } },
    .{ .serif_bold, &.{ "Times New Roman Bold", "TimesNewRomanPS-BoldMT", "Times Bold", "Times-Bold", "Liberation Serif Bold", "LiberationSerif-Bold", "Tinos Bold", "Tinos-Bold" } },
    .{ .serif_italic, &.{ "Times New Roman Italic", "TimesNewRomanPS-ItalicMT", "Times Italic", "Times-Italic", "Liberation Serif Italic", "LiberationSerif-Italic", "Tinos Italic", "Tinos-Italic" } },
    .{ .serif_bold_italic, &.{ "Times New Roman Bold Italic", "TimesNewRomanPS-BoldItalicMT", "Times Bold Italic", "Times-BoldItalic", "Liberation Serif Bold Italic", "LiberationSerif-BoldItalic", "Tinos Bold Italic", "Tinos-BoldItalic" } },
    .{ .sans, &.{ "Arial", "ArialMT", "Helvetica", "Liberation Sans", "LiberationSans", "Arimo", "Arimo-Regular" } },
    .{ .sans_bold, &.{ "Arial Bold", "Arial-BoldMT", "Helvetica Bold", "Helvetica-Bold", "Liberation Sans Bold", "LiberationSans-Bold", "Arimo Bold", "Arimo-Bold" } },
    .{ .sans_italic, &.{ "Arial Italic", "Arial-ItalicMT", "Helvetica Oblique", "Helvetica-Oblique", "Liberation Sans Italic", "LiberationSans-Italic", "Arimo Italic", "Arimo-Italic" } },
    .{ .sans_bold_italic, &.{ "Arial Bold Italic", "Arial-BoldItalicMT", "Helvetica Bold Oblique", "Helvetica-BoldOblique", "Liberation Sans Bold Italic", "LiberationSans-BoldItalic", "Arimo Bold Italic", "Arimo-BoldItalic" } },
    .{ .mono, &.{ "Courier New", "CourierNewPSMT", "Courier", "Liberation Mono", "LiberationMono", "Cousine", "Cousine-Regular" } },
    .{ .dejavu_serif, &.{ "DejaVu Serif", "DejaVuSerif" } },
    .{ .dejavu_serif_bold, &.{ "DejaVu Serif Bold", "DejaVuSerif-Bold" } },
    .{ .dejavu_sans, &.{ "DejaVu Sans", "DejaVuSans" } },
    .{ .dejavu_sans_bold, &.{ "DejaVu Sans Bold", "DejaVuSans-Bold" } },
    .{ .dejavu_sans_mono, &.{ "DejaVu Sans Mono", "DejaVuSansMono" } },
    .{ .math, &.{} },
};

test "each font of ours has a name, and no name is that of two" {
    const testing = std.testing;
    try testing.expectEqual(count, names.len);
    for (names, 0..) |one, i| {
        try testing.expectEqual(@as(Face, @fromBackingInt(@intCast(i))), one[0]);
        for (one[1]) |own| try testing.expectEqual(one[0], named(own));
    }
    try testing.expectEqual(.sans_bold, named("arial bold"));
    try testing.expectEqual(null, named("Arial Regular"));
    try testing.expectEqual(null, named(""));
}

/// The font's file, which is the caller's.
pub fn data(allocator: Allocator, face: Face) Allocator.Error![]u8 {
    return unpacked(allocator, face.file()) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // (They are ours, and a test opens each.)
        error.BadFont => invariant.fail(@src(), "a font of ours is damaged"),
    };
}

/// What a file of gzip has in it. (RFC 1952: the last four bytes say how long that is.)
pub fn unpacked(allocator: Allocator, small: []const u8) (error{BadFont} || Allocator.Error)![]u8 {
    if (small.len < 18) return error.BadFont;
    const out = try allocator.alloc(u8, std.mem.readInt(u32, small[small.len - 4 ..][0..4], .little));
    errdefer allocator.free(out);
    var reader: std.Io.Reader = .fixed(small);
    var inflate: std.compress.flate.Decompress = .init(&reader, .gzip, &.{});
    var writer: std.Io.Writer = .fixed(out);
    const written = inflate.reader.streamRemaining(&writer) catch return error.BadFont;
    if (written != out.len) return error.BadFont;
    return out;
}
