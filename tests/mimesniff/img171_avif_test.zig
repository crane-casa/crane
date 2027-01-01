//! An AVIF is one by its first bytes, whatever type its server gives it
//! (GitHub #171): MIME Sniffing's table has no line for it, and all three
//! browsers know it (docs/deviations.md). And a picture is one under an XML type too (upstream: fetch/nosniff/image.html).

const std = @import("std");
const mimesniff = @import("mimesniff");

const testing = std.testing;

/// An `ftyp` box with its major brand, its version and the brands `also`.
inline fn box(comptime major: *const [4]u8, comptime also: []const u8) *const [16 + also.len]u8 {
    return comptime &(std.mem.toBytes(std.mem.nativeToBig(u32, 16 + also.len)) ++ "ftyp".* ++ major.* ++ @as([4]u8, @splat(0)) ++ also[0..also.len].*);
}

fn expectType(want: []const u8, supplied: ?[]const u8, bytes: []const u8) !void {
    var type_ = if (supplied) |value| try mimesniff.parseMimeType(testing.allocator, value) else null;
    defer if (type_) |*mime| mime.deinit();
    var computed = (try mimesniff.sniffInImageContext(testing.allocator, type_, bytes)) orelse return testing.expectEqualStrings(want, "none");
    defer computed.deinit();
    const said = try mimesniff.serializeMimeTypeToBytes(testing.allocator, computed);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

test "a file with a brand of AVIF's is image/avif, whatever its server says" {
    for ([_]?[]const u8{ null, "image/jpeg", "image/png", "text/plain", "application/octet-stream", "image/avif" }) |supplied| {
        try expectType("image/avif", supplied, box("avif", "avifmif1miafMA1B") ++ "\x00\x00\x00\xeameta");
        // An image sequence, and one whose first brand is another's.
        try expectType("image/avif", supplied, box("avis", "avismsf1miaf"));
        try expectType("image/avif", supplied, box("mif1", "miafavif"));
        try expectType("image/avif", supplied, box("avif", ""));
    }
}

test "a picture that its server calls XML is one by its first bytes, and a text is what its type says" {
    const png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR";
    for ([_][]const u8{ "application/xml", "text/xml", "application/blah+xml", "image/svg+xml" }) |supplied| {
        try expectType("image/png", supplied, png);
        try expectType("image/avif", supplied, box("avif", "mif1"));
        try expectType(supplied, supplied, "<svg xmlns=\"http://www.w3.org/2000/svg\"/>");
        try expectType(supplied, supplied, "");
    }
}

test "a file without one is what its server says" {
    try expectType("image/heic", "image/heic", box("heic", "mif1heic"));
    try expectType("video/mp4", "video/mp4", box("isom", "isomiso2avc1mp41"));
    // The version of the brand is no brand.
    try expectType("image/jpeg", "image/jpeg", "\x00\x00\x00\x14ftypmif1avifmiaf");
    // No `ftyp`, one that is cut, and one whose length is none.
    try expectType("image/jpeg", "image/jpeg", "\x00\x00\x00\x1cjunkavif\x00\x00\x00\x00avifmif1miaf");
    try expectType("image/jpeg", "image/jpeg", box("avif", "avifmif1")[0..11]);
    try expectType("image/jpeg", "image/jpeg", "\x00\x00\x00\x00ftypavif\x00\x00\x00\x00");
    try expectType("image/jpeg", "image/jpeg", "\x00\x00\x00\x11ftypavif\x00\x00\x00\x00\x00");
    try expectType("image/jpeg", "image/jpeg", "");
}
