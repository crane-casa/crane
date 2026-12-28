//! Pictures of strangers, and what is made of them by changing some of their bytes: for the tests (damaged_pictures_test.zig) and for the campaign that a
//! release runs (tools/damaged_pictures.zig), which goes on where these stop.
//!
//! A change is seldom of any byte: most of a file is samples, and what ends a process is a number that says where something is, how much there is of it or how
//! large it is. `places` finds those for each format. What was changed is made whole again where the format has a checksum over it, or no change would get
//! past the checksum (`repair`).
//!
//! Files of real pictures have what their makers wrote. What nobody writes is not reached by changing them: an SVG's style that names its own class ended the
//! browser (GitHub #1566), and three million changed drawings had not one. So each format has the words that its reader knows (`words`), which are put where
//! others stood, and drawings are made of nothing but such words, one in the other (`compose`).
//!
//! The door is that of a page's picture: its header by itself (platform.decodeImageMetadata), which says how large an `<img>` is, then its pixels
//! (platform.decodeImage), all of them read as a canvas reads them. The two have to agree, whatever the file is; and a second reading with other memory below it
//! has to give the same (`twice`), for what a decoder does not write a page would read (GitHub #1573).

const std = @import("std");
const platform = @import("platform");
const Allocator = std.mem.Allocator;
pub const crash_words = @import("crash_words.zig");

pub const Format = enum {
    png,
    gif,
    bmp,
    ico,
    jpeg,
    webp,
    avif,
    svg,

    pub fn mime(self: Format) []const u8 {
        return switch (self) {
            .ico => "image/x-icon",
            .svg => "image/svg+xml",
            inline else => |format| "image/" ++ @tagName(format),
        };
    }

    /// The format of a sound file, by how it begins.
    pub fn of(bytes: []const u8) ?Format {
        const starts = std.mem.startsWith;
        if (starts(u8, bytes, "\x89PNG\r\n\x1a\n")) return .png;
        if (starts(u8, bytes, "GIF87a") or starts(u8, bytes, "GIF89a")) return .gif;
        if (starts(u8, bytes, "BM")) return .bmp;
        if (starts(u8, bytes, "\x00\x00\x01\x00") or starts(u8, bytes, "\x00\x00\x02\x00")) return .ico;
        if (starts(u8, bytes, "\xff\xd8\xff")) return .jpeg;
        if (bytes.len >= 12 and starts(u8, bytes, "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return .webp;
        if (bytes.len >= 12 and std.mem.eql(u8, bytes[4..8], "ftyp") and (std.mem.eql(u8, bytes[8..12], "avif") or std.mem.eql(u8, bytes[8..12], "avis"))) return .avif;
        const text = std.mem.trimStart(u8, if (starts(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes, " \t\r\n");
        if (starts(u8, text, "<") and std.mem.find(u8, text[0..@min(text.len, 4096)], "<svg") != null) return .svg;
        return null;
    }
};

/// The limits that a page's pictures have (src/dom/style/available_images.zig).
pub const page_limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 };

/// ... and those of a changed file: every other one is for a canvas that has more colours than sRGB (GitHub #2011).
pub fn limitsOf(file: []const u8) platform.ImageLimits {
    var limits = page_limits;
    if (file.len % 2 == 1) limits.colors = .srgb_or_p3;
    return limits;
}

/// Some bytes of a file.
pub const Place = struct { at: usize, len: usize };

/// Where a file has the numbers that say where everything else is and how much there is of it. Of a file that is no longer what it says: as far as it goes.
pub fn places(gpa: Allocator, format: Format, bytes: []const u8, list: *std.ArrayList(Place)) Allocator.Error!void {
    list.clearRetainingCapacity();
    const add = struct {
        fn add(to: *std.ArrayList(Place), alloc: Allocator, all: usize, at: usize, len: usize) Allocator.Error!void {
            if (at < all and len > 0) try to.append(alloc, .{ .at = at, .len = @min(len, all - at) });
        }
    }.add;
    const n = bytes.len;
    switch (format) {
        .png => {
            var at: usize = 8;
            while (at + 12 <= n) {
                const len = std.mem.readInt(u32, bytes[at..][0..4], .big);
                try add(list, gpa, n, at, 8);
                try add(list, gpa, n, at + 8, @min(len, 64));
                at = std.math.add(usize, at + 12, len) catch break;
            }
        },
        .gif => {
            try add(list, gpa, n, 0, 13);
            if (n < 13) return;
            var at: usize = 13 + colors(bytes[10]);
            while (at < n) switch (bytes[at]) {
                0x21 => {
                    try add(list, gpa, n, at, 20);
                    at = afterSubBlocks(bytes, at + 2);
                },
                0x2c => {
                    try add(list, gpa, n, at, 14);
                    if (at + 9 >= n) return;
                    const data = at + 10 + colors(bytes[at + 9]);
                    try add(list, gpa, n, data, 24);
                    at = afterSubBlocks(bytes, data + 1);
                },
                else => return,
            };
        },
        .bmp => try bitmapPlaces(gpa, bytes, 14, list),
        .ico => {
            try add(list, gpa, n, 0, 6);
            if (n < 6) return;
            for (0..@min(std.mem.readInt(u16, bytes[4..6], .little), 32)) |i| {
                const entry = 6 + 16 * i;
                if (entry + 16 > n) return;
                try add(list, gpa, n, entry, 16);
                const at = std.mem.readInt(u32, bytes[entry + 12 ..][0..4], .little);
                if (at >= n) continue;
                if (std.mem.startsWith(u8, bytes[at..], "\x89PNG")) try add(list, gpa, n, at, 41) else try bitmapPlaces(gpa, bytes, at, list);
            }
        },
        .jpeg => {
            var at: usize = 0;
            while (std.mem.findScalarPos(u8, bytes, at, 0xff)) |marker| {
                at = marker + 2;
                if (at + 2 > n) return;
                switch (bytes[marker + 1]) {
                    // In the samples: a 0xff of theirs, a fill byte, a restart.
                    0x00, 0xff, 0x01, 0xd0...0xd9 => continue,
                    else => {},
                }
                const len = std.mem.readInt(u16, bytes[at..][0..2], .big);
                try add(list, gpa, n, marker, @min(@as(usize, len) + 2, 200));
                if (bytes[marker + 1] == 0xda) try add(list, gpa, n, at + len, 64);
                at += len;
            }
        },
        .webp => {
            try add(list, gpa, n, 0, 12);
            var at: usize = 12;
            while (at + 8 <= n) {
                try add(list, gpa, n, at, 48);
                const len = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .little);
                // A frame of an animation has chunks of its own, behind 16 bytes.
                if (std.mem.eql(u8, bytes[at..][0..4], "ANMF")) {
                    at += 8 + 16;
                    continue;
                }
                at = std.math.add(usize, at + 8, @as(usize, len) + (len & 1)) catch break;
            }
        },
        .avif => try boxPlaces(gpa, bytes, .{ .at = 0, .len = n }, 0, list),
        .svg => {
            // Every number of the text; `changeText` does the rest.
            var at: usize = 0;
            while (at < n) {
                const len = numberLength(bytes[at..]);
                if (len > 0) try list.append(gpa, .{ .at = at, .len = len });
                at += @max(len, 1);
            }
        },
    }
}

fn colors(flags: u8) usize {
    return if (flags & 0x80 != 0) @as(usize, 6) << @intCast(flags & 7) else 0;
}

fn afterSubBlocks(bytes: []const u8, from: usize) usize {
    var at = from;
    while (at < bytes.len and bytes[at] != 0) at += 1 + @as(usize, bytes[at]);
    return at + 1;
}

fn bitmapPlaces(gpa: Allocator, bytes: []const u8, header: usize, list: *std.ArrayList(Place)) Allocator.Error!void {
    if (header == 14 and bytes.len > 0) try list.append(gpa, .{ .at = 0, .len = @min(14, bytes.len) });
    if (header + 4 > bytes.len) return;
    const len = @min(std.mem.readInt(u32, bytes[header..][0..4], .little), 124);
    try list.append(gpa, .{ .at = header, .len = @min(@max(len, 4), bytes.len - header) });
    if (header + len < bytes.len) try list.append(gpa, .{ .at = header + len, .len = @min(48, bytes.len - header - len) });
}

const containers = [_]*const [4]u8{ "meta", "iprp", "ipco", "iinf", "iref", "moov", "trak", "mdia", "minf", "stbl", "dinf", "grpl" };

fn boxPlaces(gpa: Allocator, bytes: []const u8, within: Place, depth: usize, list: *std.ArrayList(Place)) Allocator.Error!void {
    var at = within.at;
    const end = within.at + within.len;
    while (at + 8 <= end) {
        const size = std.mem.readInt(u32, bytes[at..][0..4], .big);
        const len = if (size == 0 or size > end - at) end - at else @max(size, 8);
        const kind = bytes[at + 4 ..][0..4];
        try list.append(gpa, .{ .at = at, .len = @min(len, 72) });
        const inner: usize = for (containers) |container| {
            if (std.mem.eql(u8, kind, container)) break if (std.mem.eql(u8, kind, "meta") or std.mem.eql(u8, kind, "iref")) 12 else if (std.mem.eql(u8, kind, "iinf")) 14 else 8;
        } else 0;
        if (inner > 0 and inner < len and depth < 8) try boxPlaces(gpa, bytes, .{ .at = at + inner, .len = len - inner }, depth + 1, list);
        at += len;
    }
}

/// How many letters at the beginning of `text` are a number of an SVG.
fn numberLength(text: []const u8) usize {
    var at: usize = 0;
    var digits: usize = 0;
    if (text.len > 0 and (text[0] == '-' or text[0] == '+')) at = 1;
    while (at < text.len and (std.ascii.isDigit(text[at]) or text[at] == '.')) : (at += 1) digits += @intFromBool(text[at] != '.');
    return if (digits > 0) at else 0;
}

/// The names that a format's reader knows, and how far into a place one of them stands.
const Words = struct { list: []const []const u8, at: usize = 0 };

fn words(format: Format) Words {
    return switch (format) {
        .png => .{ .at = 4, .list = &.{ "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "mDCV", "cLLI", "eXIf", "acTL", "fcTL", "fdAT", "bKGD", "hIST", "sBIT", "sPLT", "pHYs", "tIME", "tEXt", "zTXt", "iTXt", "CgBI" } },
        .gif => .{ .list = &.{ "\x21\xf9\x04", "\x21\xff\x0bNETSCAPE2.0\x03\x01", "\x21\xff\x0bICCRGBG1012", "\x21\xfe", "\x21\x01\x0c", "\x2c", "\x3b", "\x00\x2c", "GIF87a" } },
        .bmp => .{ .list = &.{ "\x0c\x00\x00\x00", "\x10\x00\x00\x00", "\x28\x00\x00\x00", "\x34\x00\x00\x00", "\x38\x00\x00\x00", "\x40\x00\x00\x00", "\x6c\x00\x00\x00", "\x7c\x00\x00\x00", "\x01\x00\x01\x00", "\x01\x00\x04\x00", "\x01\x00\x08\x00", "\x01\x00\x10\x00", "\x01\x00\x18\x00", "\x01\x00\x20\x00", "\x03\x00\x00\x00", "\x06\x00\x00\x00", "BGRs", "DEBM", "KNIL" } },
        .ico => .{ .list = &.{ "\x89PNG\r\n\x1a\n", "\x28\x00\x00\x00", "\x01\x00\x01\x00", "\x01\x00\x04\x00", "\x01\x00\x08\x00", "\x01\x00\x18\x00", "\x01\x00\x20\x00", "\x00\x00\x01\x00", "\x00\x00\x02\x00" } },
        .jpeg => .{ .list = &.{ "\xff\xc0", "\xff\xc1", "\xff\xc2", "\xff\xc3", "\xff\xc4", "\xff\xc5", "\xff\xc6", "\xff\xc7", "\xff\xc9", "\xff\xca", "\xff\xcb", "\xff\xcc", "\xff\xcd", "\xff\xce", "\xff\xcf", "\xff\xd0", "\xff\xd3", "\xff\xd7", "\xff\xd8", "\xff\xd9", "\xff\xda", "\xff\xdb", "\xff\xdc", "\xff\xdd", "\xff\xde", "\xff\xdf", "\xff\xe0", "\xff\xe1", "\xff\xe2", "\xff\xee", "\xff\xfe", "\xff\x01", "\xff\xf8" } },
        .webp => .{ .list = &.{ "VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP", "EXIF", "XMP ", "RIFF", "WEBP" } },
        .avif => .{ .at = 4, .list = &.{ "ftyp", "meta", "hdlr", "pitm", "iloc", "iinf", "infe", "iprp", "ipco", "ipma", "ispe", "pixi", "av1C", "colr", "pasp", "auxC", "clap", "irot", "imir", "a1op", "a1lx", "lsel", "grid", "iden", "iovl", "tmap", "iref", "auxl", "dimg", "prem", "cdsc", "thmb", "grpl", "altr", "idat", "mdat", "free", "skip", "uuid", "moov", "mvhd", "trak", "tkhd", "mdia", "mdhd", "minf", "stbl", "stsd", "stts", "stsc", "stsz", "stco", "co64", "stss", "av01", "auxv", "pict", "avif", "avis", "mif1", "miaf", "msf1", "nclx", "nclc", "rICC", "prof", "Exif", "mime" } },
        .svg => .{ .list = &(elements ++ attributes ++ values) },
    };
}

const elements = [_][]const u8{ "g", "svg", "a", "switch", "defs", "mask", "clipPath", "symbol", "pattern", "marker", "style", "linearGradient", "radialGradient", "stop", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "use", "image", "text", "title", "foreignObject", "unknown" };

/// Those that the library draws, once more, and more of them: what a drawing is made of.
const drawn = [_][]const u8{ "g", "g", "g", "path", "path", "rect", "circle", "line", "polygon", "linearGradient", "stop", "stop", "style" };

const attributes = [_][]const u8{ "class", "style", "id", "fill", "stroke", "opacity", "fill-opacity", "fill-rule", "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stop-color", "stop-opacity", "offset", "font-size", "transform", "paint-order", "display", "color", "visibility", "d", "points", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy", "width", "height", "viewBox", "preserveAspectRatio", "gradientUnits", "gradientTransform", "spreadMethod", "href", "xlink:href", "media", "type", "mask", "clip-path" };

/// What a rule's selector is made of, right and wrong.
const selectors = [_][]const u8{ ".a", ".a", ".b", ".c", ".a.b", ".c.b.a", "#a", "#b", "*", "g", "g", "rect", "path", "svg", "stop", "title", "g.a", "rect#a.b", ":first-child", "g:first-child", ":root", ":root.a", "[a]", "[a=\",.b,\"]", ":not(.a,.b)", ".a::before", "\\61 ", ".\\62", ".1", "..a", "#", "&", "a|b", "-", "--a", "" };

const values = [_][]const u8{ "a", "b", "c", "a b", "c b a", "#a", "#b", "#c", "url(#a)", "url(#b)", "url(#c)", "url(#a) red", "none", "inherit", "currentColor", "transparent", "red", "lime", "Blue", "#f00", "#f008", "#112233", "#11223344", "#1", "rgb(1,2,3)", "rgb(300%,0%,-1%)", "rgba(1,2,3,.5)", "rgb(1 2 3 / 50%)", "hsl(120,100%,50%)", "hsla(1e30,1%,1%,1)", "round", "miter", "bevel", "butt", "square", "evenodd", "nonzero", "pad", "reflect", "repeat", "userSpaceOnUse", "objectBoundingBox", "xMinYMin slice", "xMaxYMax meet", "0 0 9 9", "0 0 1e-30 1", "0 0 0 0", "stroke fill", "markers", "5", "50%", "1em", "2ex", "3mm", "translate(5)", "translate()", "translate(1px,2px)", "scale(2)", "scale(0)", "scale(1e-20)", "scale()", "rotate(45)", "rotate(45 5 5)", "rotate(9 9)", "skewX(80)", "skewY(90)", "matrix(1 0 0 1 5 5)", "matrix(1 1 1 1 1 1)", "matrix(1)", "scale(", ")", "1 2", "0 .1", "3,0,1", "fill:red", "fill:url(#a)", "class:a", "class:b", "style:class:a", "style:style:fill:red", "id:a", "fill:red!important", "transform:scale(2)", "transform:translate(1px)", "stroke:lime;stroke-width:3", ";", ":", "{", "}", "/*", "*/", "!important", "@media print{", "&a;", "&#60;", "M0 0h9v9z", "M0 0c9 9 9 0 0 9s9 9 1 1", "M5 5a5 5 0 1 1 1 1z", "M0 0a1e30 1e30 0 0 1 9 9", "M1 1q9 0 9 9t1 1", "M0 0h0 0 0 0", "M0 0L9 9 0 9 9 0z", "m9 9l-9 9", "0,0 9,9 0,9" };

/// A file with some of its bytes changed, made again and again in the same memory.
pub const Damager = struct {
    gpa: Allocator,
    format: Format,
    /// The files that a turn begins with, sound ones, none of them empty.
    files: []const []const u8,
    bytes: std.ArrayList(u8) = .empty,
    places: std.ArrayList(Place) = .empty,
    /// Of eight changes of the turn, how many are where the file has its numbers; the rest are anywhere in it.
    in_places: u8 = 7,

    pub fn deinit(self: *Damager) void {
        self.bytes.deinit(self.gpa);
        self.places.deinit(self.gpa);
    }

    /// The file of the turn `turn` of `seed`: the same one each time. Valid until the next.
    pub fn make(self: *Damager, seed: u64, turn: u64) Allocator.Error![]const u8 {
        var prng: std.Random.DefaultPrng = .init(std.hash.Wyhash.hash(seed, std.mem.asBytes(&turn)));
        const random = prng.random();
        // Of two the shorter one, mostly: it has more numbers for its bytes, and is read in less time.
        const one = self.files[random.uintLessThan(usize, self.files.len)];
        const two = self.files[random.uintLessThan(usize, self.files.len)];
        self.bytes.clearRetainingCapacity();
        if (self.format == .svg and random.uintLessThan(u8, 3) == 0) {
            try self.compose(random);
            // (Half of them as they are.)
            if (random.boolean()) return self.bytes.items;
        } else try self.bytes.appendSlice(self.gpa, if ((one.len < two.len) == (random.uintLessThan(u8, 8) != 0)) one else two);
        try places(self.gpa, self.format, self.bytes.items, &self.places);
        // (A turn in four leaves the header alone, mostly: what is behind it is read then.)
        self.in_places = if (random.uintLessThan(u8, 4) == 0) 1 else 7;
        const changes = 1 + @min(random.uintLessThan(usize, 5), random.uintLessThan(usize, 5));
        for (0..changes) |_| {
            if (self.format == .svg and random.uintLessThan(u8, 8) != 0) try self.changeText(random) else try self.change(random);
        }
        if (self.format == .png and random.uintLessThan(u8, 8) != 0) repairPng(self.bytes.items);
        return self.bytes.items;
    }

    /// Some bytes of the file, mostly of a place that has numbers.
    fn choose(self: *Damager, random: std.Random) Place {
        const all = self.bytes.items.len;
        if (self.places.items.len > 0 and random.uintLessThan(u8, 8) < self.in_places) {
            const place = self.places.items[random.uintLessThan(usize, self.places.items.len)];
            if (place.at + place.len <= all) return place;
        }
        return .{ .at = 0, .len = all };
    }

    fn change(self: *Damager, random: std.Random) Allocator.Error!void {
        const list = self.bytes.items;
        if (list.len < 8) return;
        const place = self.choose(random);
        const at = place.at + random.uintLessThan(usize, place.len);
        const rest = list.len - at;
        switch (random.uintLessThan(u8, 28)) {
            0...3 => list[at] ^= @as(u8, 1) << random.int(u3),
            4, 5 => list[at] = random.int(u8),
            6, 7 => list[at] = pick(u8, random, &.{ 0, 1, 2, 0x7f, 0x80, 0xfe, 0xff }),
            8 => list[at] +%= if (random.boolean()) 1 else 0xff,
            // A number of two, three or four bytes at the end of what it holds, or one that the file has itself.
            9...11 => self.number(at, 2, pick(u32, random, &.{ 0, 1, 0x7fff, 0x8000, 0xffff, 0xfffe, @truncate(list.len), 0x4000, 0x2000 }), random.boolean()),
            12 => self.number(at, 3, pick(u32, random, &.{ 0, 0x7fffff, 0xffffff, 0xfffffe }), random.boolean()),
            13...15 => self.number(at, 4, pick(u32, random, &.{ 0, 1, 0x7fffffff, 0x80000000, 0xffffffff, 0xfffffff8, 0xfffffff0, 0x40000000, 0x3fffffff, @truncate(list.len), @truncate(rest), 0x10000, 0x8001 }), random.boolean()),
            // Cut off.
            16 => self.bytes.shrinkRetainingCapacity(at),
            // Taken out, doubled, moved, and brought in from another file.
            17 => try self.bytes.replaceRange(self.gpa, at, length(random, rest), &.{}),
            18, 19 => try self.insert(at, at, length(random, rest)),
            20, 21 => {
                const len = length(random, rest);
                try self.insert(random.uintLessThan(usize, list.len), at, len);
                self.bytes.replaceRange(self.gpa, @min(at, self.bytes.items.len - len), len, &.{}) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                };
            },
            22 => {
                const other = self.files[random.uintLessThan(usize, self.files.len)];
                const from = random.uintLessThan(usize, other.len);
                try self.bytes.insertSlice(self.gpa, at, other[from..][0..length(random, other.len - from)]);
            },
            // A run of one byte.
            23 => @memset(list[at..][0..length(random, @min(rest, 64))], pick(u8, random, &.{ 0, 0xff, 0x55 })),
            // Another word of the format's, where one stands or anywhere.
            24...26 => {
                const known = words(self.format);
                const name = pick([]const u8, random, known.list);
                const to = if (random.uintLessThan(u8, 4) != 0) place.at + known.at else at;
                if (to + name.len <= list.len) @memcpy(list[to..][0..name.len], name);
            },
            // The same again and again: what takes the square of it is seen by its time.
            else => {
                const len = @max(1, length(random, @min(rest, 256)));
                const times = pick(usize, random, &.{ 2, 10, 100, 1000 });
                if (len <= rest and len * times <= 1 << 17) for (0..times) |_| try self.insert(at, at, len);
            },
        }
    }

    /// A drawing of nothing but the words that its reader knows: elements in each other, with whatever attributes and declarations, and three names that they
    /// all have and use.
    fn compose(self: *Damager, random: std.Random) Allocator.Error!void {
        const gpa = self.gpa;
        const to = &self.bytes;
        if (random.uintLessThan(u8, 8) == 0) {
            try to.appendSlice(gpa, "<!DOCTYPE svg [<!ENTITY a \"");
            for (0..random.uintLessThan(usize, 40)) |_| try self.word(random, &values);
            try to.appendSlice(gpa, "\">]>");
        }
        try to.appendSlice(gpa, "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\"");
        for ([_][]const u8{ " width=\"", " height=\"", " viewBox=\"" }) |name| {
            if (random.uintLessThan(u8, 4) == 0) continue;
            try to.appendSlice(gpa, name);
            try to.appendSlice(gpa, if (name[1] == 'v') pick([]const u8, random, &.{ "0 0 9 9", "0 0 20 20", "-5 -5 1e3 1e3", "0 0 1e-9 1e-9" }) else pick([]const u8, random, &.{ "9", "20", "64", "100%", "1em", "300", "0.5" }));
            try to.append(gpa, '"');
        }
        try to.append(gpa, '>');
        var open: [40][]const u8 = undefined;
        var depth: usize = 0;
        for (0..random.uintAtMost(usize, 40)) |_| {
            if (depth > 0 and random.uintLessThan(u8, 3) == 0) {
                depth -= 1;
                try self.close(open[depth]);
                continue;
            }
            const name = if (random.uintLessThan(u8, 3) == 0) pick([]const u8, random, &elements) else pick([]const u8, random, &drawn);
            try to.append(gpa, '<');
            try to.appendSlice(gpa, name);
            // (No attribute twice: that is no XML.)
            var seen: [attributes.len]bool = @splat(false);
            for (0..random.uintLessThan(usize, 6)) |_| {
                // Of what is asked for by name there is more.
                const which = if (random.uintLessThan(u8, 3) == 0) random.uintLessThan(usize, 5) else random.uintLessThan(usize, attributes.len);
                if (seen[which]) continue;
                seen[which] = true;
                try to.append(gpa, ' ');
                try to.appendSlice(gpa, attributes[which]);
                try to.appendSlice(gpa, "=\"");
                switch (which) {
                    0 => for (0..random.uintAtMost(usize, 3)) |_| try self.word(random, values[0..5]),
                    1 => try self.declarations(random),
                    2 => try self.word(random, values[0..3]),
                    else => if (random.uintLessThan(u8, 3) == 0) try to.appendSlice(gpa, pick([]const u8, random, &numbers)) else try self.word(random, &values),
                }
                try to.append(gpa, '"');
            }
            if (std.mem.eql(u8, name, "style")) {
                try to.append(gpa, '>');
                for (0..random.uintLessThan(usize, 5)) |_| {
                    for (0..random.uintAtMost(usize, 5)) |i| {
                        if (i > 0) try to.append(gpa, pick(u8, random, ",,  >+~"));
                        try to.appendSlice(gpa, pick([]const u8, random, &selectors));
                    }
                    try to.append(gpa, '{');
                    try self.declarations(random);
                    if (random.uintLessThan(u8, 16) != 0) try to.append(gpa, '}');
                }
                try self.close(name);
            } else if (random.boolean() and depth < open.len) {
                try to.append(gpa, '>');
                open[depth] = name;
                depth += 1;
            } else try to.appendSlice(gpa, "/>");
        }
        while (depth > 0) {
            depth -= 1;
            try self.close(open[depth]);
        }
        try self.close("svg");
    }

    fn close(self: *Damager, name: []const u8) Allocator.Error!void {
        try self.bytes.appendSlice(self.gpa, "</");
        try self.bytes.appendSlice(self.gpa, name);
        try self.bytes.append(self.gpa, '>');
    }

    fn word(self: *Damager, random: std.Random, from: []const []const u8) Allocator.Error!void {
        try self.bytes.appendSlice(self.gpa, pick([]const u8, random, from));
        if (random.uintLessThan(u8, 4) == 0) try self.bytes.append(self.gpa, ' ');
    }

    /// Any attribute's name may stand there, `class` and `style` among them.
    fn declarations(self: *Damager, random: std.Random) Allocator.Error!void {
        for (0..random.uintLessThan(usize, 5)) |_| {
            try self.bytes.appendSlice(self.gpa, attributes[if (random.uintLessThan(u8, 3) == 0) random.uintLessThan(usize, 5) else random.uintLessThan(usize, attributes.len)]);
            try self.bytes.append(self.gpa, ':');
            if (random.uintLessThan(u8, 3) == 0) try self.bytes.appendSlice(self.gpa, pick([]const u8, random, &numbers)) else try self.word(random, &values);
            try self.bytes.append(self.gpa, ';');
        }
    }

    fn number(self: *Damager, at: usize, len: usize, value: u32, little: bool) void {
        for (0..len) |i| {
            if (at + i >= self.bytes.items.len) return;
            self.bytes.items[at + i] = @truncate(value >> @intCast(8 * (if (little) i else len - 1 - i)));
        }
    }

    /// `len` bytes from `from` on, once more at `to`.
    fn insert(self: *Damager, to: usize, from: usize, len: usize) Allocator.Error!void {
        const old = self.bytes.items.len;
        const room = try self.bytes.addManyAt(self.gpa, to, len);
        // (Where they stand now: what lies behind `to` has moved.)
        for (room, 0..) |*byte, i| {
            const source = from + i;
            byte.* = self.bytes.items[if (source < to) source else source + len];
        }
        std.debug.assert(self.bytes.items.len == old + len);
    }

    /// A change that a text can bear: another number, a word doubled, a part of it repeated.
    fn changeText(self: *Damager, random: std.Random) Allocator.Error!void {
        const place = self.choose(random);
        if (place.len == 0 or place.at + place.len > self.bytes.items.len) return;
        // (`choose` gives the whole text at times: then a change like another file's.)
        if (place.at == 0 and place.len == self.bytes.items.len) return self.change(random);
        switch (random.uintLessThan(u8, 12)) {
            0...6 => try self.bytes.replaceRange(self.gpa, place.at, place.len, pick([]const u8, random, &numbers)),
            7, 8 => try self.bytes.replaceRange(self.gpa, place.at, place.len, pick([]const u8, random, words(.svg).list)),
            9 => try self.bytes.insertSlice(self.gpa, place.at, pick([]const u8, random, &.{ "-", ".", "0", "9", "1e", " ", "99999999", "0.0000", "%", "," })),
            10 => try self.insert(place.at, place.at, @min(self.bytes.items.len - place.at, random.uintAtMost(usize, 200))),
            else => try self.bytes.replaceRange(self.gpa, place.at, @min(self.bytes.items.len - place.at, random.uintAtMost(usize, 40)), &.{}),
        }
        // Where the numbers are now.
        try places(self.gpa, self.format, self.bytes.items, &self.places);
    }

    const numbers = [_][]const u8{
        "0",           "-0",         "1",                    "-1",          "0.5",  "1e-7",  "1e-30",  "0.0001",                                      "1e7",        "1e10",
        "1e30",        "-1e30",      "1e38",                 "3.5e38",      "1e39", "1e400", "-1e400", "1e-400",                                      "2147483647", "2147483648",
        "-2147483648", "4294967295", "99999999999999999999", "9999999999%", "100%", "-100%", "1e30%",  "300",                                         "32768",      "8192",
        "65536",       "360",        "1e5",                  "-32768",      ".",    "-",     "1e",     "0.00000000000000000000000000000000000000001",
    };
};

fn pick(comptime T: type, random: std.Random, from: []const T) T {
    return from[random.uintLessThan(usize, from.len)];
}

/// How much is taken out or doubled: mostly little.
fn length(random: std.Random, most: usize) usize {
    return random.uintAtMost(usize, @min(most, pick(usize, random, &.{ 4, 16, 64, 1024, 1 << 16 })));
}

/// The checksum of every chunk of a PNG, made again.
fn repairPng(bytes: []u8) void {
    var at: usize = 8;
    while (at + 12 <= bytes.len) {
        const len = std.mem.readInt(u32, bytes[at..][0..4], .big);
        if (len > bytes.len - at - 12) return;
        std.mem.writeInt(u32, bytes[at + 8 + len ..][0..4], std.hash.Crc32.hash(bytes[at + 4 ..][0 .. 4 + len]), .big);
        at += 12 + @as(usize, len);
    }
}

/// How far a file has come (`through`): what a process was at when it ended.
pub const Stage = enum(u32) { none, header, decode, read };

pub const Became = enum { whole, damaged, refused };

pub const Result = struct {
    became: Became,
    /// The size that the header says, 0 of no picture.
    width: u32 = 0,
    height: u32 = 0,
    /// Of all of the pixels.
    hash: u64 = 0,

    pub fn pixels(self: Result) u64 {
        return @as(u64, self.width) * self.height;
    }
};

/// The mean color of each of eight by eight fields of a picture, row by row, in RGBA with the alpha worked in: whether two decoders draw the same, where no
/// two draw an edge alike. Null for no picture.
pub fn fields(allocator: Allocator, format: Format, bytes: []const u8, limits: platform.ImageLimits) ?[256]u8 {
    const image = platform.decodeImage(allocator, .from(format.mime()), .from(bytes), limits) catch return null;
    defer image.free(allocator);
    var sums: [256]u64 = @splat(0);
    var counts: [64]u64 = @splat(0);
    const pixels = image.pixels.slice();
    for (0..image.height) |y| for (0..image.width) |x| {
        const pixel = pixels[(y * image.width + x) * 4 ..][0..4];
        const field = y * 8 / image.height * 8 + x * 8 / image.width;
        for (sums[field * 4 ..][0..3], pixel[0..3]) |*sum, sample| sum.* += @as(u64, sample) * pixel[3];
        sums[field * 4 + 3] += @as(u64, pixel[3]) * 255;
        counts[field] += 255;
    };
    var means: [256]u8 = undefined;
    for (&means, sums, 0..) |*mean, sum, i| mean.* = @intCast(sum / @max(counts[i / 4], 1));
    return means;
}

/// Memory that somebody had before: each new block is full of one byte.
const Filled = struct {
    child: Allocator,
    byte: u8,

    fn allocator(self: *Filled) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Filled = @ptrCast(@alignCast(context));
        const memory = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        @memset(memory[0..len], self.byte);
        return memory;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Filled = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, return_address);
    }
};

/// Leaves `byte` all over the stack that a decoder's frames will lie on.
noinline fn fillStack(byte: u8) void {
    var below: [256 << 10]u8 = undefined;
    @memset(&below, byte);
    std.mem.doNotOptimizeAway(&below);
}

/// `bytes` through the door twice, with other memory each time: below it, in the decode's allocator, and in the C library's where `fill` can say so. What a
/// decoder does not write it finds there, and a page would read it.
pub fn twice(allocator: Allocator, format: Format, bytes: []const u8, limits: platform.ImageLimits, stage: *Stage, fill: ?*const fn (u8) void) Disagreement!Result {
    var results: [2]Result = undefined;
    // (0x41 is 12 as a float, which is a place in a picture that can be seen.)
    for (&results, [_]u8{ 0, 0x41 }) |*result, byte| {
        var filled: Filled = .{ .child = allocator, .byte = byte };
        if (fill) |f| f(byte);
        fillStack(byte);
        result.* = try through(filled.allocator(), format, bytes, limits, stage);
    }
    if (!std.meta.eql(results[0], results[1])) return error.NotOfTheFileAlone;
    return results[0];
}

pub const Disagreement = error{
    /// Two readings of one file, with other memory below them, are two pictures.
    NotOfTheFileAlone,
    /// The header and the pixels do not say the same: one is an error and the other is none, or they are of two sizes.
    HeaderSaysOtherwise,
    /// There are not as many pixels as the size says.
    PixelsMissing,
    OutOfMemory,
};

/// `bytes` through the door of a page's picture.
pub fn through(allocator: Allocator, format: Format, bytes: []const u8, limits: platform.ImageLimits, stage: *Stage) Disagreement!Result {
    const mime: platform.Str = .from(format.mime());
    stage.* = .header;
    const header = platform.decodeImageMetadata(mime, .from(bytes), limits);
    stage.* = .decode;
    const image = platform.decodeImage(allocator, mime, .from(bytes), limits) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (header) |_| return error.HeaderSaysOtherwise else |said| if (said != err) return error.HeaderSaysOtherwise;
        return .{ .became = .refused };
    };
    defer image.free(allocator);
    const size = header catch return error.HeaderSaysOtherwise;
    if (size.width != image.width or size.height != image.height) return error.HeaderSaysOtherwise;
    stage.* = .read;
    if (image.pixels.slice().len != @as(u64, image.width) * image.height * 4) return error.PixelsMissing;
    const hash = std.hash.Wyhash.hash(0, image.pixels.slice());
    stage.* = .none;
    return .{ .became = if (image.status == .complete) .whole else .damaged, .width = image.width, .height = image.height, .hash = hash };
}
