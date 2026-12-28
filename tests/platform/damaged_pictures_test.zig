//! A picture is a stranger's file. With any of its bytes changed it is a picture or it is none, its header and its pixels say the same of it, and whoever asked
//! goes on: a sum that does not fit, a cast that has no meaning and a write behind a block all end the browser that ships, with every page in it (GitHub #1584).
//!
//! As many turns as a test run bears, most of them others each time. tools/damaged_pictures.zig goes on where this stops: millions of them, over thousands of real pictures,
//! in the modes of the program that ships (docs/releasing.md).

const std = @import("std");
const platform = @import("platform");
const damage = @import("picture_damage.zig");
const testing = std.testing;

const turns = 1_000;
/// So many more are of one seed, the same files in each run, and what becomes of these is counted: how many of the others are pictures still is chance (GitHub #2063).
const counted = 400;
const counted_seed = 2063;

const wpt = "tests/wpt/";
const own = "tests/platform/fixtures/";
const canvas = wpt ++ "html/canvas/element/manual/wide-gamut-canvas/resources/";
const orientation = wpt ++ "css/css-images/image-orientation/support/";

const files: std.EnumArray(damage.Format, []const []const u8) = .init(.{
    .png = &.{ wpt ++ "images/apng.png", wpt ++ "images/anim-gr.png", wpt ++ "images/threecolors.png", wpt ++ "images/smiley.png", wpt ++ "images/transparent50.png", wpt ++ "images/lcp-100x50.png", wpt ++ "css/css-images/support/checkerboard.png", canvas ++ "sRGB-FFFF00000000CCCC.png", wpt ++ "css/css-ui/support/PTS/basi6a16.png", wpt ++ "css/css-ui/support/PTS/basi3p04.png", own ++ "colors/profile.png", own ++ "colors/numbers.png" },
    .gif = &.{ wpt ++ "images/anim-gr.gif", wpt ++ "images/anim-rgb.gif", wpt ++ "images/red-green-animated.gif", canvas ++ "pattern-srgb.gif" },
    .bmp = &.{ own ++ "image-py-28.bmp", own ++ "image-py-29.bmp", canvas ++ "pattern-srgb.bmp", canvas ++ "pattern-srgb-transparent.bmp", wpt ++ "permissions-policy/reporting/image.bmp" },
    .ico = &.{ wpt ++ "css/css-ui/support/cursors/arrows.ico", wpt ++ "css/css-ui/support/green.ico", wpt ++ "css/CSS2/ui/support/cursor.cur", wpt ++ "css/support/blue32x32.ico", canvas ++ "pattern-srgb-transparent.ico" },
    .jpeg = &.{ wpt ++ "images/computer.jpg", wpt ++ "images/arrow-oriented-upright.jpg", orientation ++ "exif-orientation-6-ru.jpg", canvas ++ "Generic-CMYK-FF000000.jpg", canvas ++ "pattern-srgb.jpg", own ++ "colors/profile.jpg" },
    .webp = &.{ own ++ "webp/lossy.webp", own ++ "webp/lossy-alpha.webp", own ++ "webp/lossless.webp", own ++ "webp/lossless-palette.webp", own ++ "webp/extended.webp", own ++ "webp/animated.webp", own ++ "colors/profile.webp" },
    .avif = &.{ own ++ "avif/420.avif", own ++ "avif/444-10.avif", own ++ "avif/alpha.avif", own ++ "avif/grid.avif", own ++ "avif/sequence.avif", own ++ "avif/grain.avif", own ++ "colors/numbers.avif" },
    .svg = &.{ wpt ++ "images/colors.svg", wpt ++ "images/checkerboard.svg", wpt ++ "images/pattern.svg", canvas ++ "pattern-srgb.svg", wpt ++ "svg/painting/reftests/paint-order-001.svg", own ++ "drawing.svg" },
});

fn expectPicturesOrNone(format: damage.Format) !void {
    if (!platform.imageMimeTypeSupported(.from(format.mime()))) return;
    var sound: [16][]u8 = undefined;
    const paths = files.get(format);
    var read: usize = 0;
    defer for (sound[0..read]) |bytes| testing.allocator.free(bytes);
    // No more memory than small pictures need: a changed header may say that one is large.
    const limits: platform.ImageLimits = .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 };
    var stage: damage.Stage = .none;
    for (paths) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        sound[read] = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 20));
        read += 1;
        try testing.expectEqual(format, damage.Format.of(sound[read - 1]).?);
        try testing.expectEqual(damage.Became.whole, (try damage.twice(testing.allocator, format, sound[read - 1], limits, &stage, null)).became);
    }
    var damager: damage.Damager = .{ .gpa = testing.allocator, .format = format, .files = sound[0..read] };
    defer damager.deinit();
    var became: std.EnumArray(damage.Became, usize) = .initFill(0);
    for (0..counted + turns) |turn| {
        const seed: u64 = if (turn < counted) counted_seed else testing.random_seed;
        errdefer std.debug.print("turn {d} of the seed {d}, at its {t}\n", .{ turn, seed, stage });
        const changed = try damager.make(seed, turn);
        var own_limits = limits;
        own_limits.colors = damage.limitsOf(changed).colors;
        const result = try damage.twice(testing.allocator, format, changed, own_limits, &stage, null);
        if (turn < counted) became.getPtr(result.became).* += 1;
    }
    // Changes that no file bears, or that none sees, are no test.
    const least = counted / 100;
    if (became.get(.whole) + became.get(.damaged) >= 10 * least and became.get(.damaged) >= least and became.get(.refused) >= 10 * least) return;
    std.debug.print("of {d} turns {d} were whole, {d} damaged and {d} no picture\n", .{ counted, became.get(.whole), became.get(.damaged), became.get(.refused) });
    return error.TestUnexpectedResult;
}

test "a PNG with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.png);
}

test "a GIF with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.gif);
}

test "a BMP with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.bmp);
}

test "an icon with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.ico);
}

test "a JPEG with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.jpeg);
}

test "a WebP with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.webp);
}

test "an AVIF with any of its bytes changed is a picture or none" {
    try expectPicturesOrNone(.avif);
}

test "a drawing with any of its numbers and letters changed is a picture or none" {
    try expectPicturesOrNone(.svg);
}

test "a seed and a turn are always the same file, and seldom the one that it was made of" {
    const text = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><rect width=\"5\" height=\"5\"/></svg>";
    var one: damage.Damager = .{ .gpa = testing.allocator, .format = .svg, .files = &.{text} };
    defer one.deinit();
    var two: damage.Damager = .{ .gpa = testing.allocator, .format = .svg, .files = &.{text} };
    defer two.deinit();
    var same: usize = 0;
    for (0..200) |turn| {
        const file = try one.make(7, turn);
        _ = try two.make(7, 199 - turn);
        try testing.expectEqualStrings(file, try two.make(7, turn));
        same += @intFromBool(std.mem.eql(u8, file, text));
    }
    try testing.expect(same < 20);
}

test "a trace says in which functions of the readers a process was" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const trace =
        \\thread 12 panic: integer overflow
        \\/x/lib/std/debug.zig:1:2: 0x12 in defaultPanic (damaged_pictures)
        \\/x/src/platform/kit/image_decoding/bmp.zig:10:3: 0x34 in readHeader (damaged_pictures)
        \\    const a = b + c;
        \\/x/src/platform/kit/image_decoding/bmp.zig:99:3: 0x56 in decode (damaged_pictures)
        \\/x/src/platform/kit/image_decoding/root.zig:70:3: 0x78 in decodeImage (damaged_pictures)
        \\
    ;
    try testing.expectEqualStrings(" (integer overflow)", try damage.crash_words.reasonIn(arena, trace));
    try testing.expectEqualStrings(" in readHeader (bmp.zig:10), decode (bmp.zig:99)", try damage.crash_words.whereIn(arena, trace));
    try testing.expectEqualStrings("", try damage.crash_words.whereIn(arena, "Segmentation fault at address 0x0\n"));
    const trap =
        \\Illegal instruction at address 0x12
        \\zig-pkg/N/src/nanosvg.h:2895:2: 0x12 in __clang_trap_msg$Undefined Behavior Sanitizer$Floating-point to integer conversion overflowed (src/svg.c)
        \\src/platform/kit/image_codecs/svg.c:108:5: 0x34 in start (src/platform/kit/image_codecs/svg.c)
        \\
    ;
    try testing.expectEqualStrings(" (Floating-point to integer conversion overflowed)", try damage.crash_words.reasonIn(arena, trap));
    try testing.expectEqualStrings(" in (nanosvg.h:2895), start (svg.c:108)", try damage.crash_words.whereIn(arena, trap));
}
