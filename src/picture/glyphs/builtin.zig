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

    fn file(face: Face) []const u8 {
        return switch (face) {
            inline else => |one| @embedFile("faces/" ++ @tagName(one) ++ ".ttf.gz"),
        };
    }
};

/// How many there are.
pub const count = @typeInfo(Face).@"enum".field_names.len;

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
