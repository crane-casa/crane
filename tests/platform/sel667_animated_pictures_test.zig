//! An animated picture at a time (`platform.ImageLimits.time`; GitHub #717): a GIF, a PNG and a WebP, each the file of a web test, as text. What they show is what Pillow 12.0 has of each of their
//! frames.
const std = @import("std");
const platform = @import("platform");

const testing = std.testing;
const allocator = testing.allocator;

/// Red for 20 ms, green for 200, blue for 10 seconds, again and again (images/anim-rgb.gif).
const gif = "R0lGODlhZAAyAPAAAP8AAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAAgAAACwAAAAAZAAyAAACTYSPqcvtD6OctNqLs968+w+G4kiW5omm6sq27gvH8kzX9o3n+s73/g8MCofEovGITCqXzKbzCY1Kp9Sq9YrNarfcrvcLDovH5LL5bCsAACH5BAAUAAAALAAAAABkADIAgAD/AAAAAAJNhI+py+0Po5y02ouz3rz7D4biSJbmiabqyrbuC8fyTNf2jef6zvf+DwwKh8Si8YhMKpfMpvMJjUqn1Kr1is1qt9yu9wsOi8fksvlsKwAAIfkEAOgDAAAsAAAAAGQAMgCAAAD/AAAAAk2Ej6nL7Q+jnLTai7PevPsPhuJIluaJpurKtu4Lx/JM1/aN5/rO9/4PDAqHxKLxiEwql8ym8wmNSqfUqvWKzWq33K73Cw6Lx+Sy+WwrAAA7";
/// Red for 11 ms, and then green, once (images/apng.png).
const png = "iVBORw0KGgoAAAANSUhEUgAAAGQAAAAyCAMAAACd646MAAAABlBMVEUA/wD/AADRm0quAAAACGFjVEwAAAACAAAAAYSKo+YAAAAaZmNUTAAAAAAAAABkAAAAMgAAAAAAAAAAAAsD6AAAIMBffwAAACxJREFUWIXtzTEBAAAMAiDtX9oMe3ZBAdIHkUgkEolEIpFIJBKJRCKRSCQ3A8NiE4mJlBuzAAAAGmZjVEwAAAABAAAAZAAAADIAAAAAAAAAAAALA+gAALuztasAAAAgZmRBVAAAAAJYhe3BMQEAAADCoPVPbQ0PoAAAAACAPwMTugAB1UHFNwAAAABJRU5ErkJggg==";
/// Three frames, the second and the third of a part of the canvas each, a transparent one of which is over what is there (images/webp-animated.webp).
const webp = "UklGRkwBAABXRUJQVlA4WAoAAAASAAAACgAAHAAAQU5JTQYAAAAAAP//AABBTk1GWgAAAAAAAAAAAAoAABwAAOgDAABWUDhMQgAAAC8KAAcAFyAWTOb/hJzGOI7j/AeOBkWxrVRXO1CCFETw24corsn5ViaI6L+AoMgBO9CcLF51lQXOjyUjLuM2FRcMDUFOTUZaAAAAAQAABQAABgAAEAAA9AEAAFZQOExCAAAALwYABAAXIBBIUl5kfoFAkvIiMwsEkpgHmXn+A38VKIpsp0mj3jGBmu4vxwwyiYmI/k8AgJLV151VJfgHnnCbO2EgQU5NRlwAAAABAAABAAAGAAAPAADoAwAAVlA4TEQAAAAvBsADABcgEEhiHmR+gUCS8iIzCwSSmAeZef4DfxUoahvJud7+Q2LQXOW3z9XCPBQR/U8JOoxGow4J7k9/88PDw83TAw==";

const Row = struct { mime: []const u8, file: []const u8, time: u64, at: [2]u32, wanted: [4]u8 };

const red: [4]u8 = .{ 255, 0, 0, 255 };
const green: [4]u8 = .{ 0, 255, 0, 255 };
const blue: [4]u8 = .{ 0, 0, 255, 255 };

test "an animated picture is what it is at the time that is asked for" {
    if (platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    for ([_]Row{
        .{ .mime = "image/gif", .file = gif, .time = 0, .at = .{ 5, 5 }, .wanted = red },
        .{ .mime = "image/gif", .file = gif, .time = 19, .at = .{ 5, 5 }, .wanted = red },
        .{ .mime = "image/gif", .file = gif, .time = 20, .at = .{ 5, 5 }, .wanted = green },
        .{ .mime = "image/gif", .file = gif, .time = 220, .at = .{ 99, 49 }, .wanted = blue },
        .{ .mime = "image/gif", .file = gif, .time = 10_220, .at = .{ 5, 5 }, .wanted = red },
        .{ .mime = "image/png", .file = png, .time = 0, .at = .{ 5, 5 }, .wanted = red },
        .{ .mime = "image/png", .file = png, .time = 11, .at = .{ 5, 5 }, .wanted = green },
        .{ .mime = "image/png", .file = png, .time = 1_000_000, .at = .{ 99, 49 }, .wanted = green },
        .{ .mime = "image/webp", .file = webp, .time = 999, .at = .{ 4, 20 }, .wanted = green },
        .{ .mime = "image/webp", .file = webp, .time = 1000, .at = .{ 4, 20 }, .wanted = .{ 142, 142, 142, 255 } },
        .{ .mime = "image/webp", .file = webp, .time = 1499, .at = .{ 5, 5 }, .wanted = .{ 142, 142, 142, 255 } },
        .{ .mime = "image/webp", .file = webp, .time = 1500, .at = .{ 5, 5 }, .wanted = red },
        .{ .mime = "image/webp", .file = webp, .time = 1500, .at = .{ 4, 20 }, .wanted = .{ 142, 142, 142, 255 } },
        .{ .mime = "image/webp", .file = webp, .time = 2500, .at = .{ 4, 20 }, .wanted = green },
    }) |row| {
        const bytes = try allocator.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(row.file));
        defer allocator.free(bytes);
        try std.base64.standard.Decoder.decode(bytes, row.file);
        const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 24, .time = row.time };
        try testing.expect((try platform.decodeImageMetadata(.from(row.mime), .from(bytes), limits)).moves);
        const image = try platform.decodeImage(allocator, .from(row.mime), .from(bytes), limits);
        defer image.free(allocator);
        const got = image.pixels.slice()[(@as(usize, row.at[1]) * image.width + row.at[0]) * 4 ..][0..4].*;
        testing.expectEqual(row.wanted, got) catch |err| {
            std.debug.print("{s} after {d} ms, at {d}, {d}\n", .{ row.mime, row.time, row.at[0], row.at[1] });
            return err;
        };
    }
}

test "a cut file shows as much of it as there is" {
    if (platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    for ([_]struct { []const u8, []const u8 }{ .{ "image/gif", gif }, .{ "image/png", png }, .{ "image/webp", webp } }) |row| {
        const bytes = try allocator.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(row[1]));
        defer allocator.free(bytes);
        try std.base64.standard.Decoder.decode(bytes, row[1]);
        for (0..bytes.len) |length| {
            const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 24, .time = 700 };
            const still = platform.decodeImageMetadata(.from(row[0]), .from(bytes[0..length]), limits);
            const image = platform.decodeImage(allocator, .from(row[0]), .from(bytes[0..length]), limits) catch |err| {
                // It has a picture at any time, or at none.
                try testing.expectError(err, still);
                continue;
            };
            defer image.free(allocator);
            try testing.expectEqual((try still).width, image.width);
        }
    }
}
