//! What an AVIF file says of its picture (GitHub #171): the boxes of the ISO
//! base media file format (ISO/IEC 14496-12) and of HEIF (ISO/IEC 23008-12) that
//! the AV1 Image File Format 1.2 is made of, as far as one still picture needs
//! them. No pixel is read here and no library is asked.
//!
//! The rules are the ones that Chrome 160's parser has, CrabbyAvif at 08bbf5bf
//! (Apache-2.0: src/parser/mp4box.rs, src/decoder/item.rs, src/decoder/mod.rs)
//! as AVIFImageDecoder::UpdateDemuxer sets it, read and written anew: which file
//! is no picture is what an `<img>`'s error event tells a page, and Firefox's
//! mp4parse draws the lines nearly where it does.
//!
//! - A file is AVIF when its first box, `ftyp`, has the brand `avif` or `avis`.
//!   The boxes are read up to the last one that its brands ask for: `meta` for
//!   `avif`, `moov` for `avis`. Each has to be there whole.
//! - `meta` holds items, each with an id: coded pictures (`av01`), and a `grid`
//!   that says how others stand side by side. `pitm` names the one to show; a
//!   group of alternatives (`altr`) that it is in, the first of them that can be
//!   shown. Where that is a picture with a map to brighten it (`tmap`), what is
//!   shown is the picture that the map is for.
//! - What is said of an item is in its properties: its size, how its AV1 is
//!   coded, its colours, and what is done with the picture before it is shown -
//!   cut (`clap`), then turned (`irot`), then mirrored (`imir`). A property that
//!   nobody knows and the file calls essential takes the item out.
//! - Its opacity is the picture of another item that names it (`auxl`), or, of a
//!   grid, one for each of its tiles.
//! - A file whose first brand is `avis` is an image sequence, kept in `moov`'s
//!   tracks as a video is. Its first frame is the picture.
//!
//! Not read, so such a file is no picture: overlays (`iovl`), an item that only
//! turns another (`iden`), sample transforms (`sato`), and the short form of the
//! boxes that HEIF's third edition adds (`mini`).

const std = @import("std");
const sorting = @import("sorting");

const Allocator = std.mem.Allocator;

pub const Error = error{ Corrupt, OutOfMemory };

/// What the file says. Its slices are `gpa`'s, or parts of the file: an arena is
/// what `read` wants.
pub const Picture = struct {
    /// The size that the file gives the picture, before it is cut and turned.
    width: u32,
    height: u32,
    /// How its AV1 is coded, by the file's word.
    coding: Coding,
    /// The matrix and the range of its colours, where the file has a word of its
    /// own for them; else the AV1 data's is taken.
    colors: ?Colors,
    /// The ICC profile of its colours, in the file.
    profile: ?[]const u8,
    color: Tiles,
    alpha: ?Tiles,
    /// The colours were multiplied with the opacity before they were coded.
    premultiplied: bool,
    clap: ?Clap,
    /// Quarter turns against the clock.
    turns: u2,
    /// 0: top and bottom change places; 1: left and right.
    mirror: ?u1,
};

pub const Coding = struct {
    depth: u8,
    /// Luma alone: `shift_x` and `shift_y` say nothing then.
    monochrome: bool,
    /// The colour planes are half as wide, half as high.
    shift_x: u1,
    shift_y: u1,
};

pub const Colors = struct {
    /// ISO/IEC 23091-2's numbers.
    primaries: u16,
    /// (2: nobody said.)
    transfer: u16 = 2,
    matrix: u16,
    full_range: bool,
};

/// One coded picture of AV1 data, or a grid of them.
pub const Tiles = struct {
    /// Row by row.
    tiles: []const Tile,
    columns: u32 = 1,
    rows: u32 = 1,
    /// What the grid shows: its tiles may reach over the right and the lower edge.
    width: u32,
    height: u32,
};

pub const Tile = struct {
    width: u32,
    height: u32,
    /// Where its AV1 data are, in order.
    extents: []const Extent,
    /// Which of the coded layers are shown: the operating point, and one layer
    /// alone where the file asks for it.
    operating_point: u8 = 0,
    layer: ?u8 = null,

    pub fn len(self: Tile) usize {
        var sum: usize = 0;
        for (self.extents) |extent| sum += extent.len;
        return sum;
    }

    /// The bytes that the file has of it, joined in `into` where they are in
    /// pieces. The end that is missing, where the file was cut, is not in them.
    pub fn data(self: Tile, gpa: Allocator, into: *std.ArrayList(u8)) Allocator.Error![]const u8 {
        if (self.extents.len == 1) return self.extents[0].bytes;
        into.clearRetainingCapacity();
        for (self.extents) |extent| {
            try into.appendSlice(gpa, extent.bytes);
            if (extent.bytes.len < extent.len) break;
        }
        return into.items;
    }
};

/// A piece of an item's data: how long the file says it is, and what the file
/// has of it.
pub const Extent = struct { len: usize, bytes: []const u8 };

/// `clap`: a width, a height, and how far the middle of the cut is from the
/// middle of the picture, each a fraction.
pub const Clap = struct {
    width: [2]u32,
    height: [2]u32,
    right: [2]u32,
    down: [2]u32,
};

pub fn read(gpa: Allocator, bytes: []const u8) Error!Picture {
    const boxes = try topBoxes(bytes);
    const items: Items = if (boxes.meta) |meta| try .read(gpa, bytes, meta) else .{};
    const tracks: []const Track = if (boxes.moov) |moov| try readTracks(gpa, moov) else &.{};
    if (boxes.brands.has("tmap") and !items.any("tmap")) return error.Corrupt;
    for (items.list) |item| try item.checkSize();
    const sequence = if (eql(boxes.brands.major, "avis"))
        true
    else if (eql(boxes.brands.major, "avif"))
        false
    else
        tracks.len > 0;
    return if (sequence) firstFrame(gpa, bytes, tracks) else stillPicture(gpa, &items, &boxes);
}

/// How many bytes a coded picture may have: more than that is no file for a page
/// (kMaxAvifFileSize in Chrome's avif_image_decoder.cc).
const most_bytes = 1 << 28;

/// How many items a file may speak of: a grid has 65,536 tiles at most, and each of
/// them may have its opacity, its thumbnail and what a camera says of it. One that
/// is spoken of costs the file four bytes, and here some forty times as many.
const most_items = 1 << 18;

/// The largest picture that anybody reads: a file that speaks of a larger one is
/// not read at all.
fn sizeAllowed(width: u32, height: u32) bool {
    const most = 1 << 15;
    return width > 0 and height > 0 and width <= most and height <= most and @as(u64, width) * height <= 1 << 28;
}

// ---------------------------------------------------------------------------
// The file's own boxes

const Name = [4]u8;

fn eql(name: Name, comptime other: []const u8) bool {
    return @as(u32, @bitCast(name)) == comptime @as(u32, @bitCast(other[0..4].*));
}

const Brands = struct {
    major: Name = @splat(0),
    compatible: []const u8 = "",

    fn has(self: Brands, comptime brand: []const u8) bool {
        if (eql(self.major, brand)) return true;
        var at: usize = 0;
        while (at < self.compatible.len) : (at += 4) if (eql(self.compatible[at..][0..4].*, brand)) return true;
        return false;
    }
};

const TopBoxes = struct {
    brands: Brands,
    /// The boxes that the brands ask for: asked once, for a file may have a
    /// hundred thousand brands, and as many boxes.
    wants_meta: bool,
    wants_moov: bool,
    meta: ?[]const u8 = null,
    moov: ?[]const u8 = null,
};

fn topBoxes(bytes: []const u8) Error!TopBoxes {
    var found: ?TopBoxes = null;
    var reader: Reader = .{ .bytes = bytes };
    while (reader.left() > 0) {
        const box = try reader.topBox();
        const kind: enum { ftyp, meta, moov } = if (eql(box.kind, "ftyp"))
            .ftyp
        else if (eql(box.kind, "meta"))
            .meta
        else if (eql(box.kind, "moov"))
            .moov
        else {
            // The pictures' own data, or something that nobody asks for. A file
            // may end within it.
            const len = box.len orelse break;
            if (len > reader.left()) break;
            reader.at += len;
            continue;
        };
        const payload = try reader.take(box.len orelse reader.left());
        if (kind == .ftyp) {
            if (payload.len < 8 or payload.len % 4 != 0) return error.Corrupt;
            const brands: Brands = .{ .major = payload[0..4].*, .compatible = payload[8..] };
            const old = found;
            found = .{
                .brands = brands,
                .wants_meta = brands.has("avif"),
                .wants_moov = brands.has("avis"),
                .meta = if (old) |o| o.meta else null,
                .moov = if (old) |o| o.moov else null,
            };
            if (!found.?.wants_meta and !found.?.wants_moov) return error.Corrupt;
        }
        // Nothing may stand before `ftyp`.
        const now = if (found) |*boxes| boxes else return error.Corrupt;
        switch (kind) {
            .ftyp => {},
            .meta => now.meta = payload,
            .moov => now.moov = payload,
        }
        if ((now.meta != null or !now.wants_meta) and (now.moov != null or !now.wants_moov)) return now.*;
    }
    return error.Corrupt;
}

const Box = struct {
    kind: Name,
    /// Null for one that goes on to the end of the file.
    len: ?usize,
};

/// Reads big-endian numbers and boxes out of a piece of the file. Past its end is
/// a file that breaks the rules.
const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn left(self: *const Reader) usize {
        return self.bytes.len - self.at;
    }

    fn take(self: *Reader, len: usize) Error![]const u8 {
        if (len > self.left()) return error.Corrupt;
        defer self.at += len;
        return self.bytes[self.at..][0..len];
    }

    fn int(self: *Reader, comptime T: type) Error!T {
        const size = @divExact(@bitSizeOf(T), 8);
        return std.mem.readInt(T, (try self.take(size))[0..size], .big);
    }

    /// A number whose size the file says: none, 4 or 8 bytes.
    fn sized(self: *Reader, size: u8) Error!u64 {
        return switch (size) {
            0 => 0,
            4 => try self.int(u32),
            8 => try self.int(u64),
            else => error.Corrupt,
        };
    }

    fn zero(self: *Reader, comptime T: type) Error!void {
        if (try self.int(T) != 0) return error.Corrupt;
    }

    fn name(self: *Reader) Error!Name {
        return (try self.take(4))[0..4].*;
    }

    /// The bytes before the next zero, which is taken too.
    fn text(self: *Reader) Error![]const u8 {
        const len = std.mem.indexOfScalar(u8, self.bytes[self.at..], 0) orelse return error.Corrupt;
        defer self.at += len + 1;
        return self.bytes[self.at..][0..len];
    }

    const Version = struct { version: u8, flags: u24 };

    fn version(self: *Reader) Error!Version {
        return .{ .version = try self.int(u8), .flags = try self.int(u24) };
    }

    fn versionZero(self: *Reader) Error!void {
        if ((try self.version()).version != 0) return error.Corrupt;
    }

    /// The header of a box of the file itself.
    fn topBox(self: *Reader) Error!Box {
        const start = self.at;
        var len: u64 = try self.int(u32);
        const kind = try self.name();
        if (len == 1) len = try self.int(u64);
        if (eql(kind, "uuid")) _ = try self.take(16);
        if (len == 0) return .{ .kind = kind, .len = null };
        const header = self.at - start;
        if (len < header) return error.Corrupt;
        return .{ .kind = kind, .len = std.math.cast(usize, len - header) orelse return error.Corrupt };
    }

    /// The next box inside another, which holds all of it.
    fn box(self: *Reader) Error!?struct { kind: Name, reader: Reader } {
        if (self.left() == 0) return null;
        const header = try self.topBox();
        const len = header.len orelse return error.Corrupt;
        return .{ .kind = header.kind, .reader = .{ .bytes = try self.take(len) } };
    }
};

// ---------------------------------------------------------------------------
// Items

/// What is said of an item, or of the pictures of a track. Of two that say the
/// same the first counts.
const Properties = struct {
    size: ?[2]u32 = null,
    /// `av1C`'s bytes: the tiles of a grid have the same.
    config: ?[]const u8 = null,
    coding: Coding = undefined,
    colors: ?Colors = null,
    /// More than one `nclx`, or more than one profile: no reader could choose.
    colors_twice: bool = false,
    profile: ?[]const u8 = null,
    profile_twice: bool = false,
    /// What `pixi` says of the samples.
    samples: ?Samples = null,
    auxiliary: enum { none, alpha, other } = .none,
    clap: ?Clap = null,
    turns: ?u2 = null,
    mirror: ?u1 = null,
    operating_point: ?u8 = null,
    layer: ?u16 = null,
    layer_sizes: ?[3]u32 = null,

    fn add(self: *Properties, property: Property) void {
        switch (property) {
            .size => |size| if (self.size == null) {
                self.size = size;
            },
            .config => |config| if (self.config == null) {
                self.config = config.bytes;
                self.coding = config.coding;
            },
            .colors => |colors| if (self.colors == null) {
                self.colors = colors;
            } else {
                self.colors_twice = true;
            },
            .profile => |profile| {
                self.profile_twice = self.profile != null;
                self.profile = profile;
            },
            .samples => |samples| if (self.samples == null) {
                self.samples = samples;
            },
            .auxiliary => |alpha| if (self.auxiliary == .none) {
                self.auxiliary = if (alpha) .alpha else .other;
            },
            .clap => |clap| if (self.clap == null) {
                self.clap = clap;
            },
            .turns => |turns| if (self.turns == null) {
                self.turns = turns;
            },
            .mirror => |mirror| if (self.mirror == null) {
                self.mirror = mirror;
            },
            .operating_point => |point| if (self.operating_point == null) {
                self.operating_point = point;
            },
            .layer => |layer| if (self.layer == null) {
                self.layer = layer;
            },
            .layer_sizes => |sizes| if (self.layer_sizes == null) {
                self.layer_sizes = sizes;
            },
            .harmless, .unknown => {},
        }
    }

    /// The colours, where the file gives them once.
    fn onlyColors(self: *const Properties) Error!?Colors {
        if (self.colors_twice or self.profile_twice) return error.Corrupt;
        return self.colors;
    }

    /// The samples that `pixi` speaks of are the ones that `av1C` speaks of.
    fn check(self: *const Properties) Error!void {
        if (self.config == null) return error.Corrupt;
        if (self.samples) |samples| try samples.check(&self.coding);
    }
};

/// `pixi`: the bits of each sample, and, of a file that says it, how many pixels
/// share one of the second and the third channel.
const Samples = struct {
    depth: u8,
    shifts: ?[2]u1 = null,

    fn check(self: Samples, coding: *const Coding) Error!void {
        if (self.depth != coding.depth) return error.Corrupt;
        const shifts = self.shifts orelse return;
        if (coding.monochrome or shifts[0] != coding.shift_x or shifts[1] != coding.shift_y) return error.Corrupt;
    }

    /// ISO/IEC 23008-12 6.5.6, and what its second amendment adds.
    fn read(reader: *Reader) Error!Samples {
        const head = try reader.version();
        if (head.version != 0) return error.Corrupt;
        const channels = try reader.int(u8);
        if (channels == 0 or channels > 4) return error.Corrupt;
        const depths = try reader.take(channels);
        for (depths) |depth| if (depth != depths[0]) return error.Corrupt;
        if (depths[0] != 8 and depths[0] != 10 and depths[0] != 12 and depths[0] != 16) return error.Corrupt;
        var samples: Samples = .{ .depth = depths[0] };
        if (head.flags & 1 != 0) for (0..channels) |_| {
            const channel: packed struct(u8) { labelled: bool, shared: bool, format: u2, reserved: u1, what: u3 } = @bitCast(try reader.int(u8));
            // Whole numbers without a sign, and no others.
            if (channel.format != 0) return error.Corrupt;
            if (channel.shared) {
                const how = try reader.int(u8);
                const shifts: [2]u1 = switch (how >> 4) {
                    0 => .{ 0, 0 },
                    1 => .{ 1, 0 },
                    2 => .{ 1, 1 },
                    else => return error.Corrupt,
                };
                // Where the sample lies between its pixels.
                if (how & 15 > @as(u8, 4) + shifts[1]) return error.Corrupt;
                if (channel.what == 3 or channel.what == 4) {
                    if (samples.shifts) |other| if (!std.meta.eql(other, shifts)) return error.Corrupt;
                    samples.shifts = shifts;
                }
            }
            if (channel.labelled) _ = try reader.text();
        };
        return samples;
    }
};

const Property = union(enum) {
    size: [2]u32,
    config: struct { bytes: []const u8, coding: Coding },
    colors: Colors,
    profile: []const u8,
    samples: Samples,
    auxiliary: bool,
    clap: Clap,
    turns: u2,
    mirror: u1,
    operating_point: u8,
    layer: u16,
    layer_sizes: [3]u32,
    /// Known, and nothing to a picture's pixels here.
    harmless,
    unknown,

    fn read(kind: Name, from: Reader, of_track: bool) Error!Property {
        var reader = from;
        if (eql(kind, "ispe")) {
            try reader.versionZero();
            return .{ .size = .{ try reader.int(u32), try reader.int(u32) } };
        }
        if (eql(kind, "av1C")) {
            const bytes = reader.bytes;
            if (try reader.int(u8) != 0x81) return error.Corrupt;
            _ = try reader.int(u8);
            const how: packed struct(u8) { position: u2, shift_y: u1, shift_x: u1, monochrome: bool, twelve_bits: bool, high: bool, tier: u1 } = @bitCast(try reader.int(u8));
            const delay = try reader.int(u8);
            if (delay & 0xe0 != 0 or (delay & 0x10 == 0 and delay & 0x0f != 0)) return error.Corrupt;
            return .{
                .config = .{
                    .bytes = bytes,
                    .coding = .{
                        .depth = if (how.twelve_bits) 12 else if (how.high) 10 else 8,
                        .monochrome = how.monochrome,
                        .shift_x = how.shift_x,
                        // 4:4:0 is no format of AV1's: such a file is taken for 4:4:4.
                        .shift_y = how.shift_y & how.shift_x,
                    },
                },
            };
        }
        if (eql(kind, "colr")) {
            const type_ = try reader.name();
            if (eql(type_, "rICC") or eql(type_, "prof")) return if (reader.left() == 0) error.Corrupt else .{ .profile = reader.bytes[reader.at..] };
            if (!eql(type_, "nclx")) return .harmless;
            const primaries = try reader.int(u16);
            const transfer = try reader.int(u16);
            const matrix = try reader.int(u16);
            const range = try reader.int(u8);
            if (range & 0x7f != 0) return error.Corrupt;
            return .{ .colors = .{ .primaries = primaries, .transfer = transfer, .matrix = matrix, .full_range = range != 0 } };
        }
        if (eql(kind, "pixi")) return .{ .samples = try .read(&reader) };
        if (if (of_track) eql(kind, "auxi") else eql(kind, "auxC")) {
            try reader.versionZero();
            const of = try reader.text();
            return .{ .auxiliary = std.mem.eql(u8, of, "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha") or
                std.mem.eql(u8, of, "urn:mpeg:hevc:2015:auxid:1") };
        }
        if (eql(kind, "clap")) {
            var fractions: [4][2]u32 = undefined;
            for (&fractions) |*fraction| fraction.* = .{ try reader.int(u32), try reader.int(u32) };
            return .{ .clap = .{ .width = fractions[0], .height = fractions[1], .right = fractions[2], .down = fractions[3] } };
        }
        if (eql(kind, "irot")) return .{ .turns = std.math.cast(u2, try reader.int(u8)) orelse return error.Corrupt };
        if (eql(kind, "imir")) return .{ .mirror = std.math.cast(u1, try reader.int(u8)) orelse return error.Corrupt };
        if (eql(kind, "a1op")) {
            const point = try reader.int(u8);
            return if (point > 31) error.Corrupt else .{ .operating_point = point };
        }
        if (eql(kind, "lsel")) {
            const layer = try reader.int(u16);
            return if (layer > 3 and layer != 0xffff) error.Corrupt else .{ .layer = layer };
        }
        if (eql(kind, "a1lx")) {
            const large = std.math.cast(u1, try reader.int(u8)) orelse return error.Corrupt;
            var sizes: [3]u32 = undefined;
            for (&sizes) |*size| size.* = if (large == 1) try reader.int(u32) else try reader.int(u16);
            return .{ .layer_sizes = sizes };
        }
        if (eql(kind, "pasp")) {
            _ = try reader.take(8);
            return .harmless;
        }
        if (eql(kind, "clli")) {
            _ = try reader.take(4);
            return .harmless;
        }
        return .unknown;
    }

    fn readAll(gpa: Allocator, from: Reader, of_track: bool) Error![]const Property {
        var reader = from;
        var list: std.ArrayList(Property) = .empty;
        while (try reader.box()) |box| try list.append(gpa, try .read(box.kind, box.reader, of_track));
        return list.toOwnedSlice(gpa);
    }
};

const Item = struct {
    id: u32,
    kind: Name = @splat(0),
    properties: Properties = .{},
    has_properties: bool = false,
    /// The file calls a property of it essential that is not known here.
    unknown_essential: bool = false,
    /// `iloc` says where its data are, and these are the pieces with something
    /// in them.
    placed: bool = false,
    extents: []const Extent = &.{},
    len: usize = 0,
    thumbnail: bool = false,
    /// Into `Items.sources`: what a grid's tiles are.
    sources: []const u32 = &.{},

    fn isPicture(self: *const Item) bool {
        inline for (.{ "av01", "grid", "iovl", "iden", "tmap", "sato" }) |kind| if (eql(self.kind, kind)) return true;
        return false;
    }

    /// Not to be looked at: nothing in it, or nothing for a reader like this one.
    fn skipped(self: *const Item) bool {
        return (self.len == 0 and !eql(self.kind, "iden")) or self.unknown_essential or !self.isPicture();
    }

    fn isAlpha(self: *const Item) bool {
        return self.properties.auxiliary == .alpha and !eql(self.kind, "sato") and !self.thumbnail;
    }

    /// Every picture of a file says its size, whether anybody shows it or not.
    fn checkSize(self: *const Item) Error!void {
        if (self.skipped()) return;
        const size = self.properties.size orelse return error.Corrupt;
        if (!sizeAllowed(size[0], size[1])) return error.Corrupt;
    }
};

/// `from` is said to be something for `to`.
const Reference = struct {
    from: u32,
    to: u32,

    fn before(_: void, a: Reference, b: Reference) bool {
        return if (a.to != b.to) a.to < b.to else a.from < b.from;
    }
};

const Items = struct {
    /// The boxes of `meta` that are read, each of which stands there once.
    const Part = enum { iloc, pitm, iprp, iinf, iref, idat, grpl };

    /// By id.
    list: []Item = &.{},
    primary: u32 = 0,
    /// `auxl` and `prem`, by whom they are for.
    auxiliaries: []const Reference = &.{},
    premultiplied: []const Reference = &.{},
    /// The ids of the first group of alternatives with the primary item.
    alternatives: ?[]const u8 = null,

    fn find(self: *const Items, id: u32) ?*Item {
        const at = std.sort.lowerBound(Item, self.list, id, struct {
            fn order(want: u32, item: Item) std.math.Order {
                return std.math.order(want, item.id);
            }
        }.order);
        return if (at < self.list.len and self.list[at].id == id) &self.list[at] else null;
    }

    fn any(self: *const Items, comptime kind: []const u8) bool {
        for (self.list) |item| if (eql(item.kind, kind)) return true;
        return false;
    }

    fn read(gpa: Allocator, file: []const u8, meta: []const u8) Error!Items {
        var reader: Reader = .{ .bytes = meta };
        try reader.versionZero();
        // The handler says that these are pictures, before anything else.
        const first = try reader.box() orelse return error.Corrupt;
        if (!eql(first.kind, "hdlr") or !eql(try handler(first.reader), "pict")) return error.Corrupt;
        var parts: std.EnumArray(Part, ?Reader) = .initFill(null);
        while (try reader.box()) |box| {
            if (eql(box.kind, "hdlr")) return error.Corrupt;
            inline for (comptime std.enums.values(Part)) |name| if (eql(box.kind, @tagName(name))) {
                const part = parts.getPtr(name);
                if (part.* != null) return error.Corrupt;
                part.* = box.reader;
            };
        }
        var items: Items = .{};
        if (parts.getPtr(.pitm).*) |*pitm| {
            const version = (try pitm.version()).version;
            items.primary = if (version == 0) try pitm.int(u16) else try pitm.int(u32);
        }
        const idat: ?[]const u8 = if (parts.get(.idat)) |idat| idat.bytes else null;
        if (idat) |bytes| if (bytes.len == 0) return error.Corrupt;

        // 1. Who there is. An item that only its place or a reference names is an
        //    item too, of no kind that anybody knows.
        const names: []const Named = if (parts.getPtr(.iinf).*) |*iinf| try readNames(gpa, iinf) else &.{};
        const places: []const Place = if (parts.getPtr(.iloc).*) |*iloc| try readPlaces(gpa, iloc, file, idat) else &.{};
        const said: Said = if (parts.getPtr(.iprp).*) |*iprp| try readProperties(gpa, iprp) else .{};
        const references: []const Typed = if (parts.getPtr(.iref).*) |*iref| try readReferences(gpa, iref) else &.{};
        var ids: std.ArrayList(u32) = try .initCapacity(gpa, names.len + places.len + said.of.len + 2 * references.len);
        for (names) |named| ids.appendAssumeCapacity(named.id);
        for (places) |place| ids.appendAssumeCapacity(place.id);
        for (said.of) |of| if (of.indexes.len > 0) ids.appendAssumeCapacity(of.id);
        for (references) |reference| {
            ids.appendAssumeCapacity(reference.from);
            if (eql(reference.kind, "dimg")) ids.appendAssumeCapacity(reference.to);
        }
        sorting.unstable(u32, ids.items, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (ids.items) |id| {
            if (kept > 0 and ids.items[kept - 1] == id) continue;
            ids.items[kept] = id;
            kept += 1;
        }
        if (kept > most_items) return error.Corrupt;
        items.list = try gpa.alloc(Item, kept);
        for (items.list, ids.items[0..kept]) |*item, id| item.* = .{ .id = id };
        // Of two names for one id the last counts.
        for (names) |named| items.find(named.id).?.kind = named.kind;

        // 2. Where the data of each are.
        for (places) |place| {
            const item = items.find(place.id).?;
            if (item.placed) return error.Corrupt;
            item.placed = place.placed;
            item.extents = place.extents;
            var there: usize = 0;
            for (place.extents) |extent| {
                item.len = std.math.add(usize, item.len, extent.len) catch return error.Corrupt;
                there += extent.bytes.len;
                // Pieces that lie over each other could be joined to more than
                // any memory has.
                if (there > file.len) return error.Corrupt;
            }
        }

        // 3. What is said of each.
        for (said.of) |of| {
            if (of.indexes.len == 0) continue;
            const item = items.find(of.id).?;
            if (item.has_properties) return error.Corrupt;
            item.has_properties = true;
            var at: usize = 0;
            while (at < of.indexes.len) : (at += of.size) {
                const word: u16 = if (of.size == 2) std.mem.readInt(u16, of.indexes[at..][0..2], .big) else @as(u16, of.indexes[at] & 0x80) << 8 | (of.indexes[at] & 0x7f);
                const essential = word & 0x8000 != 0;
                const index = word & 0x7fff;
                if (index == 0) {
                    if (essential) return error.Corrupt;
                    continue;
                }
                if (index > said.properties.len) return error.Corrupt;
                const property = said.properties[index - 1];
                switch (property) {
                    .unknown => if (essential) {
                        item.unknown_essential = true;
                    },
                    // How a picture is cut and turned, and which layer of it is
                    // shown, a reader has to know; where its layers end, it has not.
                    .operating_point, .layer, .clap, .turns, .mirror => if (!essential) return error.Corrupt,
                    .layer_sizes => if (essential) return error.Corrupt,
                    else => {},
                }
                item.properties.add(property);
            }
        }

        // 4. What each is for the others.
        var auxiliaries: std.ArrayList(Reference) = .empty;
        var premultiplied: std.ArrayList(Reference) = .empty;
        var sources: std.ArrayList(u32) = .empty;
        try sources.ensureTotalCapacityPrecise(gpa, references.len);
        for (references, 0..) |reference, i| {
            const pair: Reference = .{ .from = reference.from, .to = reference.to };
            if (eql(reference.kind, "thmb")) items.find(reference.from).?.thumbnail = true;
            if (eql(reference.kind, "auxl")) try auxiliaries.append(gpa, pair);
            if (eql(reference.kind, "prem")) try premultiplied.append(gpa, pair);
            if (!eql(reference.kind, "dimg")) continue;
            // One item's list stands in one box. A second one for it goes on
            // where the first ended only when nothing came between.
            const item = items.find(reference.from).?;
            const start = if (item.sources.len > 0) sources.items.len - item.sources.len else sources.items.len;
            if (item.sources.len > 0 and (i == 0 or references[i - 1].from != reference.from)) return error.Corrupt;
            sources.appendAssumeCapacity(reference.to);
            item.sources = sources.items[start..];
        }
        sorting.stable(Reference, auxiliaries.items, {}, Reference.before);
        sorting.stable(Reference, premultiplied.items, {}, Reference.before);
        items.auxiliaries = auxiliaries.items;
        items.premultiplied = premultiplied.items;
        for (items.list) |item| if (!eql(item.kind, "iovl")) try distinct(gpa, item.sources);
        if (parts.getPtr(.grpl).*) |*grpl| items.alternatives = try readAlternatives(grpl, items.primary);
        return items;
    }

    /// An item is a source of another once.
    fn distinct(gpa: Allocator, ids: []const u32) Error!void {
        if (ids.len < 2) return;
        const sorted = try gpa.dupe(u32, ids);
        defer gpa.free(sorted);
        sorting.unstable(u32, sorted, {}, std.sort.asc(u32));
        for (sorted[1..], sorted[0 .. sorted.len - 1]) |a, b| if (a == b) return error.Corrupt;
    }

    /// Those that say they are something for `to`, by their ids.
    fn forItem(references: []const Reference, to: u32) []const Reference {
        const start = std.sort.lowerBound(Reference, references, to, struct {
            fn order(want: u32, reference: Reference) std.math.Order {
                return std.math.order(want, reference.to);
            }
        }.order);
        var end = start;
        while (end < references.len and references[end].to == to) end += 1;
        return references[start..end];
    }
};

/// The kind of thing that a `meta` or a track holds.
fn handler(from: Reader) Error!Name {
    var reader = from;
    try reader.versionZero();
    try reader.zero(u32);
    const kind = try reader.name();
    for (0..3) |_| try reader.zero(u32);
    _ = try reader.text();
    return kind;
}

const Named = struct { id: u32, kind: Name };

fn readNames(gpa: Allocator, reader: *Reader) Error![]const Named {
    const version = (try reader.version()).version;
    const count = if (version == 0) try reader.int(u16) else try reader.int(u32);
    var list: std.ArrayList(Named) = .empty;
    for (0..count) |_| {
        const box = try reader.box() orelse return error.Corrupt;
        if (!eql(box.kind, "infe")) return error.Corrupt;
        var infe = box.reader;
        const entry = (try infe.version()).version;
        const id = switch (entry) {
            2 => try infe.int(u16),
            3 => try infe.int(u32),
            else => return error.Corrupt,
        };
        if (id == 0) return error.Corrupt;
        _ = try infe.int(u16);
        const kind = try infe.name();
        _ = try infe.text();
        if (eql(kind, "mime")) _ = try infe.text();
        try list.append(gpa, .{ .id = id, .kind = kind });
    }
    return list.items;
}

const Place = struct { id: u32, placed: bool, extents: []const Extent };

fn readPlaces(gpa: Allocator, reader: *Reader, file: []const u8, idat: ?[]const u8) Error![]const Place {
    const version = (try reader.version()).version;
    if (version > 2) return error.Corrupt;
    const sizes = try reader.int(u16);
    const offset_size: u8 = @intCast(sizes >> 12);
    const length_size: u8 = @intCast(sizes >> 8 & 15);
    const base_size: u8 = @intCast(sizes >> 4 & 15);
    const index_size: u8 = if (version == 0) 0 else @intCast(sizes & 15);
    for ([_]u8{ offset_size, length_size, base_size, index_size }) |size| if (size != 0 and size != 4 and size != 8) return error.Corrupt;
    const count = if (version < 2) try reader.int(u16) else try reader.int(u32);
    var list: std.ArrayList(Place) = .empty;
    for (0..count) |_| {
        const id = if (version < 2) try reader.int(u16) else try reader.int(u32);
        if (id == 0) return error.Corrupt;
        // 0: in the file; 1: in `idat`.
        const where = if (version == 0) 0 else try reader.int(u16);
        if (where > 1) return error.Corrupt;
        _ = try reader.int(u16);
        const base = try reader.sized(base_size);
        const pieces = try reader.int(u16);
        const from = if (where == 1) idat orelse file else file;
        // A piece without a length has nothing of the picture. Where the file
        // spends no byte on one, 65,535 of them for each item cost it nothing
        // either, and so they may not cost anything here.
        var extents: std.ArrayList(Extent) = .empty;
        if (index_size + offset_size + length_size > 0) for (0..pieces) |_| {
            _ = try reader.sized(index_size);
            const offset = std.math.add(u64, base, try reader.sized(offset_size)) catch return error.Corrupt;
            const len = std.math.cast(usize, try reader.sized(length_size)) orelse return error.Corrupt;
            if (len > 0) try extents.append(gpa, piece(from, offset, len));
        };
        try list.append(gpa, .{ .id = id, .placed = pieces > 0, .extents = extents.items });
    }
    return list.items;
}

/// `len` bytes at `offset`, as many of them as there are.
fn piece(from: []const u8, offset: u64, len: usize) Extent {
    if (offset >= from.len) return .{ .len = len, .bytes = "" };
    const rest = from[@intCast(offset)..];
    return .{ .len = len, .bytes = rest[0..@min(len, rest.len)] };
}

/// What is said of the items.
const Said = struct {
    properties: []const Property = &.{},
    of: []const Of = &.{},

    /// For an item, which of them: a byte or two for each, the highest bit for
    /// one that is essential.
    const Of = struct { id: u32, size: u2, indexes: []const u8 };
};

fn readProperties(gpa: Allocator, reader: *Reader) Error!Said {
    const container = try reader.box() orelse return error.Corrupt;
    if (!eql(container.kind, "ipco")) return error.Corrupt;
    const properties = try Property.readAll(gpa, container.reader, false);
    var list: std.ArrayList(Said.Of) = .empty;
    while (try reader.box()) |box| {
        if (!eql(box.kind, "ipma")) return error.Corrupt;
        var ipma = box.reader;
        const head = try ipma.version();
        const size: u2 = if (head.flags & 1 == 1) 2 else 1;
        var last: u32 = 0;
        for (0..try ipma.int(u32)) |_| {
            const id = if (head.version == 0) try ipma.int(u16) else try ipma.int(u32);
            if (id <= last) return error.Corrupt;
            last = id;
            const count = try ipma.int(u8);
            try list.append(gpa, .{ .id = id, .size = size, .indexes = try ipma.take(@as(usize, count) * size) });
        }
    }
    return .{ .properties = properties, .of = list.items };
}

const Typed = struct { kind: Name, from: u32, to: u32 };

fn readReferences(gpa: Allocator, reader: *Reader) Error![]const Typed {
    const version = (try reader.version()).version;
    if (version > 1) return &.{};
    var list: std.ArrayList(Typed) = try .initCapacity(gpa, reader.left() / @as(usize, if (version == 0) 2 else 4));
    while (try reader.box()) |box| {
        var refs = box.reader;
        const from = if (version == 0) try refs.int(u16) else try refs.int(u32);
        if (from == 0) return error.Corrupt;
        for (0..try refs.int(u16)) |_| {
            const to = if (version == 0) try refs.int(u16) else try refs.int(u32);
            if (to == 0) return error.Corrupt;
            list.appendAssumeCapacity(.{ .kind = box.kind, .from = from, .to = to });
        }
    }
    return list.items;
}

fn readAlternatives(reader: *Reader, primary: u32) Error!?[]const u8 {
    var found: ?[]const u8 = null;
    while (try reader.box()) |box| {
        var group = box.reader;
        _ = try group.version();
        _ = try group.int(u32);
        const ids = try group.take(std.math.mul(usize, try group.int(u32), 4) catch return error.Corrupt);
        if (found != null or !eql(box.kind, "altr")) continue;
        var at: usize = 0;
        while (at < ids.len) : (at += 4) if (std.mem.readInt(u32, ids[at..][0..4], .big) == primary) {
            found = ids;
            break;
        };
    }
    return found;
}

// ---------------------------------------------------------------------------
// A still picture

fn stillPicture(gpa: Allocator, items: *const Items, boxes: *const TopBoxes) Error!Picture {
    const color = try shownItem(items, boxes) orelse return error.Corrupt;
    const tiles = try readTiles(gpa, items, color);
    const colors = try color.properties.onlyColors() orelse if (tiles.of_first) |first| try first.properties.onlyColors() else null;
    const alpha = try findAlpha(gpa, items, color, &tiles.of);
    try requireStart(tiles.of, colors);
    const size = color.properties.size.?;
    return .{
        .width = size[0],
        .height = size[1],
        .coding = tiles.coding,
        .colors = colors,
        .profile = color.properties.profile orelse if (tiles.of_first) |first| first.properties.profile else null,
        .color = tiles.of,
        .alpha = if (alpha) |found| found.tiles else null,
        .premultiplied = premultiplied: {
            const by = if (alpha) |found| found.id orelse break :premultiplied false else break :premultiplied false;
            for (Items.forItem(items.premultiplied, by)) |reference| if (reference.from == color.id) break :premultiplied true;
            break :premultiplied false;
        },
        .clap = color.properties.clap,
        .turns = color.properties.turns orelse 0,
        .mirror = color.properties.mirror,
    };
}

/// The item to show: the primary one, or the first of its alternatives that can
/// be shown here.
fn shownItem(items: *const Items, boxes: *const TopBoxes) Error!?*const Item {
    var single: [4]u8 = undefined;
    std.mem.writeInt(u32, &single, items.primary, .big);
    const ids = items.alternatives orelse &single;
    var at: usize = 0;
    while (at < ids.len) : (at += 4) {
        const id = std.mem.readInt(u32, ids[at..][0..4], .big);
        const item = items.find(id) orelse continue;
        if (item.skipped() or (id != items.primary and item.thumbnail)) continue;
        if (eql(item.kind, "av01") or eql(item.kind, "grid")) return item;
        if (!eql(item.kind, "tmap") or !boxes.brands.has("tmap")) continue;
        // The picture that the map is for, and the map.
        if (item.sources.len != 2) return error.Corrupt;
        const base = items.find(item.sources[0]).?;
        if (base.skipped()) continue;
        if (!eql(base.kind, "av01") and !eql(base.kind, "grid")) return error.Corrupt;
        return base;
    }
    return null;
}

const ReadTiles = struct {
    of: Tiles,
    coding: Coding,
    /// A grid says of itself what it does not leave to its first tile.
    of_first: ?*const Item,
};

fn readTiles(gpa: Allocator, items: *const Items, item: *const Item) Error!ReadTiles {
    const size = item.properties.size.?;
    if (!eql(item.kind, "grid")) {
        if (item.sources.len > 0) return error.Corrupt;
        try item.properties.check();
        const tiles = try gpa.alloc(Tile, 1);
        tiles[0] = try oneTile(item);
        return .{ .of = .{ .tiles = tiles, .width = size[0], .height = size[1] }, .coding = item.properties.coding, .of_first = null };
    }
    var grid: Reader = .{ .bytes = try wholeData(gpa, item) };
    if (try grid.int(u8) != 0) return error.Corrupt;
    const large = try grid.int(u8) & 1 == 1;
    const rows = @as(u32, try grid.int(u8)) + 1;
    const columns = @as(u32, try grid.int(u8)) + 1;
    const width = if (large) try grid.int(u32) else try grid.int(u16);
    const height = if (large) try grid.int(u32) else try grid.int(u16);
    if (!sizeAllowed(width, height) or grid.left() > 0) return error.Corrupt;
    if (item.sources.len != rows * columns) return error.Corrupt;
    const first = items.find(item.sources[0]).?;
    const config = item.properties.config orelse first.properties.config orelse return error.Corrupt;
    const coding = if (item.properties.config != null) item.properties.coding else first.properties.coding;
    if (item.properties.samples) |samples| try samples.check(&coding);
    const tiles = try gpa.alloc(Tile, item.sources.len);
    var together: usize = 0;
    for (tiles, item.sources) |*tile, id| {
        const source = items.find(id).?;
        if (source.skipped() or !eql(source.kind, "av01")) return error.Corrupt;
        try addTile(&together, source, config);
        if (!std.mem.eql(u8, config, source.properties.config orelse return error.Corrupt)) return error.Corrupt;
        tile.* = try oneTile(source);
    }
    return .{ .of = .{ .tiles = tiles, .columns = columns, .rows = rows, .width = width, .height = height }, .coding = coding, .of_first = first };
}

/// All of an item's data, which are more of the file's words here.
fn wholeData(gpa: Allocator, item: *const Item) Error![]const u8 {
    for (item.extents) |extent| if (extent.bytes.len < extent.len) return error.Corrupt;
    var joined: std.ArrayList(u8) = .empty;
    return (Tile{ .width = 0, .height = 0, .extents = item.extents }).data(gpa, &joined);
}

/// Tiles may be one and the same piece of the file, and each of them is compared
/// and decoded: 65,536 times a file of a megabyte is hours. So all that is read for
/// the tiles of a grid is no more than what one picture may have.
fn addTile(together: *usize, item: *const Item, config: []const u8) Error!void {
    together.* +|= item.len +| config.len;
    if (together.* > most_bytes) return error.Corrupt;
}

fn oneTile(item: *const Item) Error!Tile {
    if (item.len > most_bytes) return error.Corrupt;
    const size = item.properties.size.?;
    var tile: Tile = .{ .width = size[0], .height = size[1], .extents = item.extents, .operating_point = item.properties.operating_point orelse 0 };
    // `a1lx` says how long the layers are that come first. The last one has the
    // rest, and has to have some.
    var ends: [4]usize = undefined;
    var layers: usize = 0;
    if (item.properties.layer_sizes) |sizes| {
        var at: usize = 0;
        for (sizes) |layer| {
            if (layer == 0) break;
            if (layer >= item.len - at) return error.Corrupt;
            at += layer;
            ends[layers] = at;
            layers += 1;
        }
        ends[layers] = item.len;
        layers += 1;
    }
    const layer = item.properties.layer orelse return tile;
    if (layer == 0xffff) return tile;
    if (layers > 0 and layer >= layers) return error.Corrupt;
    tile.layer = @intCast(layer);
    return tile;
}

const Alpha = struct { tiles: Tiles, id: ?u32 };

fn findAlpha(gpa: Allocator, items: *const Items, color: *const Item, of_color: *const Tiles) Error!?Alpha {
    for (Items.forItem(items.auxiliaries, color.id)) |reference| {
        const item = items.find(reference.from).?;
        if (item.skipped() or !item.isAlpha()) continue;
        if (!eql(item.kind, "av01") and !eql(item.kind, "grid")) return error.Corrupt;
        const tiles = try readTiles(gpa, items, item);
        // It is cut and turned as the picture is, or, as older writers have it,
        // nothing is said of that.
        const own = &item.properties;
        if ((own.clap != null or own.turns != null or own.mirror != null) and
            !(std.meta.eql(own.clap, color.properties.clap) and std.meta.eql(own.turns, color.properties.turns) and std.meta.eql(own.mirror, color.properties.mirror)))
            return error.Corrupt;
        return .{ .tiles = tiles.of, .id = item.id };
    }
    if (!eql(color.kind, "grid")) return null;
    // Each tile of a grid may have its own.
    const tiles = try gpa.alloc(Tile, color.sources.len);
    var config: []const u8 = undefined;
    var together: usize = 0;
    for (tiles, color.sources, 0..) |*tile, id, i| {
        const item = for (Items.forItem(items.auxiliaries, id)) |reference| {
            const item = items.find(reference.from).?;
            if (item.isAlpha()) break item;
        } else return if (i == 0) null else error.Corrupt;
        const own = item.properties.config orelse return if (i == 0) null else error.Corrupt;
        if (i == 0) config = own;
        try addTile(&together, item, config);
        if (!std.mem.eql(u8, config, own) or item.len == 0 or item.properties.size == null) return error.Corrupt;
        tile.* = try oneTile(item);
    }
    var all = of_color.*;
    all.tiles = tiles;
    return .{ .tiles = all, .id = null };
}

/// Of a file with no word on its colours the AV1 data are asked, so its first
/// ones have to be there: the sequence header is in them.
fn requireStart(tiles: Tiles, colors: ?Colors) Error!void {
    if (colors != null) return;
    var want: usize = @min(64, tiles.tiles[0].len());
    for (tiles.tiles[0].extents) |extent| {
        if (want == 0) return;
        const some = @min(want, extent.len);
        if (extent.bytes.len < some) return error.Corrupt;
        want -= some;
    }
}

// ---------------------------------------------------------------------------
// The first frame of an image sequence

const Track = struct {
    id: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    kind: Name = @splat(0),
    /// The tracks that this one is something for, and the one that its colours
    /// were multiplied with.
    auxiliary_for: []const u32 = &.{},
    premultiplied_by: ?u32 = null,
    frames: ?Frames = null,

    fn isVideo(self: *const Track) bool {
        return eql(self.kind, "pict") or eql(self.kind, "vide") or eql(self.kind, "auxv");
    }

    fn hasPictures(self: *const Track) bool {
        const frames = self.frames orelse return false;
        return self.isVideo() and self.id != 0 and frames.chunks.len > 0 and frames.properties != null;
    }

    fn read(gpa: Allocator, from: Reader) Error!Track {
        var reader = from;
        var track: Track = .{};
        var auxiliary_for: std.ArrayList(u32) = .empty;
        var header = false;
        var edited = false;
        while (try reader.box()) |box| {
            var inner = box.reader;
            if (eql(box.kind, "tkhd")) {
                if (header) return error.Corrupt;
                header = true;
                // When it was made, its id, and how long it is.
                const long = switch ((try inner.version()).version) {
                    0 => false,
                    1 => true,
                    else => return error.Corrupt,
                };
                _ = try inner.take(if (long) 16 else 8);
                track.id = try inner.int(u32);
                try inner.zero(u32);
                _ = try inner.take(if (long) 8 else 4);
                try inner.zero(u64);
                _ = try inner.take(6);
                try inner.zero(u16);
                _ = try inner.take(4 * 9);
                track.width = try inner.int(u32) >> 16;
                track.height = try inner.int(u32) >> 16;
            } else if (eql(box.kind, "mdia")) {
                while (try inner.box()) |of_media| {
                    var media = of_media.reader;
                    if (eql(of_media.kind, "hdlr")) track.kind = try handler(media);
                    if (eql(of_media.kind, "mdhd")) try mediaHeader(&media);
                    if (!eql(of_media.kind, "minf")) continue;
                    while (try media.box()) |of_information| {
                        if (!eql(of_information.kind, "stbl")) continue;
                        if (track.frames != null) return error.Corrupt;
                        track.frames = try .read(gpa, of_information.reader);
                    }
                }
            } else if (eql(box.kind, "tref")) {
                while (try inner.box()) |reference| {
                    var ids = reference.reader;
                    if (eql(reference.kind, "auxl")) {
                        try auxiliary_for.append(gpa, try ids.int(u32));
                        while (ids.left() >= 4) try auxiliary_for.append(gpa, try ids.int(u32));
                    } else if (eql(reference.kind, "prem")) {
                        if (track.premultiplied_by != null or ids.left() >= 8) return error.Corrupt;
                        track.premultiplied_by = try ids.int(u32);
                    }
                }
            } else if (eql(box.kind, "edts")) {
                if (edited) return error.Corrupt;
                while (try inner.box()) |edit| if (eql(edit.kind, "elst")) {
                    if (edited) return error.Corrupt;
                    edited = true;
                    try editList(edit.reader);
                };
                if (!edited) return error.Corrupt;
            }
        }
        if (!header) return error.Corrupt;
        track.auxiliary_for = auxiliary_for.items;
        return track;
    }

    fn mediaHeader(reader: *Reader) Error!void {
        const long = switch ((try reader.version()).version) {
            0 => false,
            1 => true,
            else => return error.Corrupt,
        };
        _ = try reader.take(if (long) 28 else 16);
        if (try reader.int(u16) & 0x8000 != 0) return error.Corrupt;
        _ = try reader.int(u16);
    }

    /// How often the sequence is shown is nothing to its first frame. That it is
    /// said as it has to be is.
    fn editList(from: Reader) Error!void {
        var reader = from;
        const head = try reader.version();
        if (head.flags & 1 == 0) return;
        if (try reader.int(u32) != 1) return error.Corrupt;
        const length = switch (head.version) {
            0 => try reader.int(u32),
            1 => try reader.int(u64),
            else => return error.Corrupt,
        };
        _ = try reader.take(if (head.version == 1) 12 else 8);
        if (length == 0) return error.Corrupt;
    }
};

fn readTracks(gpa: Allocator, moov: []const u8) Error![]const Track {
    var reader: Reader = .{ .bytes = moov };
    var list: std.ArrayList(Track) = .empty;
    while (try reader.box()) |box| {
        if (!eql(box.kind, "trak")) continue;
        const track: Track = try .read(gpa, box.reader);
        if (track.isVideo() and !sizeAllowed(track.width, track.height)) return error.Corrupt;
        try list.append(gpa, track);
    }
    if (list.items.len == 0) return error.Corrupt;
    return list.items;
}

/// `stbl`: what the frames of a track are, and where. They stand in chunks, one
/// after another in each.
const Frames = struct {
    /// Of the first kind of frame that is AV1.
    properties: ?Properties = null,
    /// `stco` or `co64`: where each chunk begins, in 4 or 8 bytes.
    chunks: []const u8 = "",
    offset_size: u8 = 4,
    /// `stsc`: from which chunk on how many frames are in one, 12 bytes each.
    in_chunks: []const u8 = "",
    /// `stsz`: how long all of them are, or each, in 4 bytes.
    each: u32 = 0,
    lengths: []const u8 = "",
    /// `stss`: those that can be shown first, by their numbers.
    sync: []const u8 = "",

    fn read(gpa: Allocator, from: Reader) Error!Frames {
        const Part = enum { stsd, stco, co64, stsc, stsz, stss, stts };
        var reader = from;
        var parts: std.EnumArray(Part, ?Reader) = .initFill(null);
        while (try reader.box()) |box| {
            inline for (comptime std.enums.values(Part)) |name| if (eql(box.kind, @tagName(name))) {
                const part = parts.getPtr(name);
                if (part.* != null) return error.Corrupt;
                part.* = box.reader;
            };
        }
        var frames: Frames = .{};
        if (parts.getPtr(.stsd).*) |*stsd| {
            if ((try stsd.version()).version > 1) return error.Corrupt;
            for (0..try stsd.int(u32)) |_| {
                const box = try stsd.box() orelse return error.Corrupt;
                const properties = try readFrameKind(gpa, box.kind, box.reader) orelse continue;
                if (frames.properties == null) frames.properties = properties;
            }
        }
        if (parts.get(.stco) != null and parts.get(.co64) != null) return error.Corrupt;
        if (parts.getPtr(.stco).*) |*stco| frames.chunks = try table(stco, 4);
        if (parts.getPtr(.co64).*) |*co64| {
            frames.chunks = try table(co64, 8);
            frames.offset_size = 8;
        }
        if (parts.getPtr(.stsc).*) |*stsc| {
            frames.in_chunks = try table(stsc, 12);
            var entries: Reader = .{ .bytes = frames.in_chunks };
            var last: u32 = 0;
            while (entries.left() > 0) {
                const chunk = try entries.int(u32);
                _ = try entries.int(u32);
                if (last == 0 and chunk != 1) return error.Corrupt;
                if (chunk <= last or try entries.int(u32) == 0) return error.Corrupt;
                last = chunk;
            }
        }
        if (parts.getPtr(.stsz).*) |*stsz| {
            try stsz.versionZero();
            frames.each = try stsz.int(u32);
            const count = try stsz.int(u32);
            if (frames.each == 0) frames.lengths = try stsz.take(std.math.mul(usize, count, 4) catch return error.Corrupt);
        }
        if (parts.getPtr(.stss).*) |*stss| frames.sync = try table(stss, 4);
        // When each is shown.
        if (parts.getPtr(.stts).*) |*stts| _ = try table(stts, 8);
        return frames;
    }

    /// A table is there whole.
    fn table(reader: *Reader, size: usize) Error![]const u8 {
        try reader.versionZero();
        return reader.take(std.math.mul(usize, try reader.int(u32), size) catch return error.Corrupt);
    }

    /// The first frame, where what is said of all of them can be so.
    fn first(self: *const Frames, file: []const u8) Error!Extent {
        var chunks: Reader = .{ .bytes = self.chunks };
        var entries: Reader = .{ .bytes = self.in_chunks };
        var lengths: Reader = .{ .bytes = self.lengths };
        var found: ?Extent = null;
        var frames: u64 = 0;
        var chunk: u32 = 0;
        var in_chunk: u32 = 0;
        while (chunks.left() > 0) {
            chunk += 1;
            var offset = try chunks.sized(self.offset_size);
            while (entries.left() > 0 and std.mem.readInt(u32, entries.bytes[entries.at..][0..4], .big) <= chunk) {
                _ = try entries.int(u32);
                in_chunk = try entries.int(u32);
                _ = try entries.int(u32);
            }
            if (in_chunk == 0) return error.Corrupt;
            frames += in_chunk;
            // One after another they do not go past what a file may have.
            if (self.each > 0) {
                if (found == null) found = piece(file, offset, self.each);
                offset = std.math.add(u64, offset, @as(u64, in_chunk) * self.each) catch return error.Corrupt;
                if (offset > most_bytes) return error.Corrupt;
            } else for (0..in_chunk) |_| {
                const len = try lengths.int(u32);
                if (found == null) found = piece(file, offset, len);
                offset = std.math.add(u64, offset, len) catch return error.Corrupt;
                if (offset > most_bytes) return error.Corrupt;
            }
        }
        var sync: Reader = .{ .bytes = self.sync };
        while (sync.left() > 0) {
            const number = try sync.int(u32);
            if (number == 0 or number > frames) return error.Corrupt;
        }
        const extent = found orelse return error.Corrupt;
        return if (extent.len == 0) error.Corrupt else extent;
    }
};

/// One entry of `stsd`: what it says of its frames if they are AV1.
fn readFrameKind(gpa: Allocator, kind: Name, from: Reader) Error!?Properties {
    var reader = from;
    for (try reader.take(6)) |byte| if (byte != 0) return error.Corrupt;
    _ = try reader.int(u16);
    if (!eql(kind, "av01")) return null;
    _ = try reader.int(u16);
    try reader.zero(u16);
    _ = try reader.take(12 + 2 + 2 + 4 + 4);
    try reader.zero(u32);
    _ = try reader.take(2 + 32);
    if (try reader.int(u16) != 24) return error.Corrupt;
    _ = try reader.int(u16);
    var properties: Properties = .{};
    for (try Property.readAll(gpa, .{ .bytes = reader.bytes[reader.at..] }, true)) |property| properties.add(property);
    return if (properties.config == null) error.Corrupt else properties;
}

fn firstFrame(gpa: Allocator, file: []const u8, tracks: []const Track) Error!Picture {
    const color = for (tracks) |*track| {
        if (track.hasPictures() and track.auxiliary_for.len == 0) break track;
    } else return error.Corrupt;
    const properties = &color.frames.?.properties.?;
    const colors = try properties.onlyColors();
    const tiles = try frameTiles(gpa, file, color);
    try requireStart(tiles, colors);
    const alpha: ?*const Track = for (tracks) |*track| {
        if (track.hasPictures() and std.mem.indexOfScalar(u32, track.auxiliary_for, color.id) != null and
            track.frames.?.properties.?.auxiliary != .other) break track;
    } else null;
    return .{
        .width = color.width,
        .height = color.height,
        .coding = properties.coding,
        .colors = colors,
        .profile = properties.profile,
        .color = tiles,
        .alpha = if (alpha) |track| try frameTiles(gpa, file, track) else null,
        .premultiplied = if (alpha) |track| color.premultiplied_by == track.id else false,
        .clap = properties.clap,
        .turns = properties.turns orelse 0,
        .mirror = properties.mirror,
    };
}

fn frameTiles(gpa: Allocator, file: []const u8, track: *const Track) Error!Tiles {
    const tiles = try gpa.alloc(Tile, 1);
    tiles[0] = .{ .width = track.width, .height = track.height, .extents = try gpa.dupe(Extent, &.{try track.frames.?.first(file)}) };
    return .{ .tiles = tiles, .width = track.width, .height = track.height };
}

const testing = std.testing;

/// A file of the tests: `ftyp`, and `meta` with its handler and `boxes`.
fn testFile(gpa: Allocator, boxes: []const []const u8) Allocator.Error![]const u8 {
    const said = try std.mem.concat(gpa, u8, boxes);
    return std.mem.concat(gpa, u8, &.{
        try testBox(gpa, "ftyp", "avif\x00\x00\x00\x00avif"),
        try testBox(gpa, "meta", try std.mem.concat(gpa, u8, &.{
            "\x00\x00\x00\x00",
            try testBox(gpa, "hdlr", "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00" ++ "pict" ++ @as([13]u8, @splat(0))),
            said,
        })),
    });
}

fn testBox(gpa: Allocator, kind: *const [4]u8, payload: []const u8) Allocator.Error![]const u8 {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(8 + payload.len), .big);
    return std.mem.concat(gpa, u8, &.{ &len, kind, payload });
}

test "pieces that the file spends no byte on cost no memory" {
    // 2,000 items of 65,535 pieces each, that have neither a place nor a length.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var iloc: std.ArrayList(u8) = .empty;
    try iloc.appendSlice(gpa, "\x00\x00\x00\x00" ++ "\x00\x00" ++ "\x07\xd0");
    for (1..2001) |id| try iloc.appendSlice(gpa, &.{ @intCast(id >> 8), @intCast(id & 0xff), 0, 0, 0xff, 0xff });
    const file = try testFile(gpa, &.{try testBox(gpa, "iloc", iloc.items)});
    var limited: std.heap.FixedBufferAllocator = .init(try gpa.alloc(u8, 4 << 20));
    try testing.expectError(error.Corrupt, read(limited.allocator(), file));
}

test "a picture's pieces have no more bytes than the file" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    // One item of 64 by 64, whose data are the file itself: in one piece, in two
    // halves, and twice.
    for ([_]struct { u16, u32, ?usize }{ .{ 1, 1, 1 }, .{ 2, 2, 1 }, .{ 2, 1, null }, .{ 65535, 1, null } }) |case| {
        const pieces, const parts, const files = case;
        var len: usize = 0;
        for (0..2) |_| {
            var iloc: std.ArrayList(u8) = .empty;
            try iloc.appendSlice(gpa, "\x00\x00\x00\x00" ++ "\x44\x00" ++ "\x00\x01" ++ "\x00\x01\x00\x00");
            var number: [4]u8 = undefined;
            std.mem.writeInt(u16, number[0..2], pieces, .big);
            try iloc.appendSlice(gpa, number[0..2]);
            const each: u32 = @intCast(len / parts);
            for (0..pieces) |i| for ([_]u32{ @intCast(if (parts == 1) 0 else i * each), each }) |word| {
                std.mem.writeInt(u32, &number, word, .big);
                try iloc.appendSlice(gpa, &number);
            };
            const file = try testFile(gpa, &.{
                try testBox(gpa, "pitm", "\x00\x00\x00\x00" ++ "\x00\x01"),
                try testBox(gpa, "iloc", iloc.items),
                try testBox(gpa, "iinf", try std.mem.concat(gpa, u8, &.{
                    "\x00\x00\x00\x00" ++ "\x00\x01",
                    try testBox(gpa, "infe", "\x02\x00\x00\x00" ++ "\x00\x01\x00\x00" ++ "av01" ++ "\x00"),
                })),
                try testBox(gpa, "iprp", try std.mem.concat(gpa, u8, &.{
                    try testBox(gpa, "ipco", try std.mem.concat(gpa, u8, &.{
                        try testBox(gpa, "ispe", "\x00\x00\x00\x00" ++ "\x00\x00\x00\x40" ++ "\x00\x00\x00\x40"),
                        try testBox(gpa, "av1C", "\x81\x00\x0c\x00"),
                    })),
                    try testBox(gpa, "ipma", "\x00\x00\x00\x00" ++ "\x00\x00\x00\x01" ++ "\x00\x01\x02\x01\x82"),
                })),
            });
            // The first round says how long the file is.
            if (len != file.len) {
                len = file.len;
                continue;
            }
            const some = files orelse {
                try testing.expectError(error.Corrupt, read(gpa, file));
                break;
            };
            const picture = try read(gpa, file);
            try testing.expectEqual(@as(usize, 1), picture.color.tiles.len);
            var joined: std.ArrayList(u8) = .empty;
            try testing.expectEqual(some * len / parts * parts, (try picture.color.tiles[0].data(gpa, &joined)).len);
            break;
        } else return error.TestUnexpectedResult;
    }
}

test "what a file says of its items takes no more than so many times its bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    // One item's tiles, by references of two bytes that name the same one again
    // and again, and of four that name another each time: a grid's worth of them,
    // and more than anybody could show.
    for ([_]struct { bool, usize, usize }{ .{ false, 262_140, 64 }, .{ true, 131_070, 64 }, .{ true, 327_675, 16 } }) |case| {
        const long, const count, const times = case;
        const size: usize = if (long) 4 else 2;
        var iref: std.ArrayList(u8) = .empty;
        try iref.appendSlice(gpa, &.{ @intFromBool(long), 0, 0, 0 });
        var number: [4]u8 = undefined;
        for (0..count / 65_535) |box| {
            var references: std.ArrayList(u8) = .empty;
            std.mem.writeInt(u32, &number, @intCast(box + 1), .big);
            try references.appendSlice(gpa, number[4 - size ..]);
            try references.appendSlice(gpa, "\xff\xff");
            for (0..65_535) |i| {
                std.mem.writeInt(u32, &number, @intCast(if (long) 100 + box * 65_535 + i else 100), .big);
                try references.appendSlice(gpa, number[4 - size ..]);
            }
            try iref.appendSlice(gpa, try testBox(gpa, "dimg", references.items));
        }
        const file = try testFile(gpa, &.{try testBox(gpa, "iref", iref.items)});
        var limited: std.heap.FixedBufferAllocator = .init(try gpa.alloc(u8, times * file.len));
        try testing.expectError(error.Corrupt, read(limited.allocator(), file));
    }
}

/// A grid of `side` by `side` tiles of 64 by 64, each of them the whole file or its
/// first 64 bytes. `more` bytes stand at the end of each of the two `av1C`, one for
/// the first tile and one for all others.
fn testGrid(gpa: Allocator, side: u16, whole: bool, more: usize) Allocator.Error![]const u8 {
    const tiles = side * side;
    var len: u32 = 64;
    while (true) {
        var iloc: std.ArrayList(u8) = .empty;
        var iinf: std.ArrayList(u8) = .empty;
        var ipma: std.ArrayList(u8) = .empty;
        var iref: std.ArrayList(u8) = .empty;
        var count: [2]u8 = undefined;
        std.mem.writeInt(u16, &count, tiles + 1, .big);
        try iloc.appendSlice(gpa, "\x01\x00\x00\x00" ++ "\x44\x00" ++ .{ count[0], count[1] });
        try iinf.appendSlice(gpa, "\x00\x00\x00\x00" ++ .{ count[0], count[1] });
        try ipma.appendSlice(gpa, "\x00\x00\x00\x00" ++ "\x00\x00" ++ .{ count[0], count[1] });
        std.mem.writeInt(u16, &count, tiles, .big);
        try iref.appendSlice(gpa, "\x00\x01" ++ .{ count[0], count[1] });
        for (1..@as(u32, tiles) + 2) |i| {
            var id: [2]u8 = undefined;
            std.mem.writeInt(u16, &id, @intCast(i), .big);
            var length: [4]u8 = undefined;
            std.mem.writeInt(u32, &length, if (i == 1) 8 else len, .big);
            try iloc.appendSlice(gpa, &id);
            try iloc.appendSlice(gpa, if (i == 1) "\x00\x01" else "\x00\x00");
            try iloc.appendSlice(gpa, "\x00\x00" ++ "\x00\x01" ++ "\x00\x00\x00\x00");
            try iloc.appendSlice(gpa, &length);
            try iinf.appendSlice(gpa, try testBox(gpa, "infe", "\x02\x00\x00\x00" ++ .{ id[0], id[1] } ++ "\x00\x00" ++ (if (i == 1) "grid" else "av01") ++ "\x00"));
            try ipma.appendSlice(gpa, &id);
            try ipma.appendSlice(gpa, if (i == 1) "\x01\x01" else if (i == 2) "\x02\x02\x83" else "\x02\x02\x84");
            if (i > 1) try iref.appendSlice(gpa, &id);
        }
        var size: [4]u8 = undefined;
        std.mem.writeInt(u16, size[0..2], side * 64, .big);
        std.mem.writeInt(u16, size[2..4], side * 64, .big);
        const config = try gpa.alloc(u8, 4 + more);
        @memset(config, 0);
        config[0..4].* = "\x81\x00\x0c\x00".*;
        const file = try testFile(gpa, &.{
            try testBox(gpa, "pitm", "\x00\x00\x00\x00" ++ "\x00\x01"),
            try testBox(gpa, "iloc", iloc.items),
            try testBox(gpa, "iinf", iinf.items),
            try testBox(gpa, "iref", try std.mem.concat(gpa, u8, &.{ "\x00\x00\x00\x00", try testBox(gpa, "dimg", iref.items) })),
            try testBox(gpa, "iprp", try std.mem.concat(gpa, u8, &.{
                try testBox(gpa, "ipco", try std.mem.concat(gpa, u8, &.{
                    try testBox(gpa, "ispe", "\x00\x00\x00\x00" ++ "\x00\x00" ++ .{ size[0], size[1] } ++ "\x00\x00" ++ .{ size[2], size[3] }),
                    try testBox(gpa, "ispe", "\x00\x00\x00\x00" ++ "\x00\x00\x00\x40" ++ "\x00\x00\x00\x40"),
                    try testBox(gpa, "av1C", config),
                    try testBox(gpa, "av1C", config),
                })),
                try testBox(gpa, "ipma", ipma.items),
            })),
            try testBox(gpa, "idat", "\x00\x00" ++ .{ @as(u8, @intCast(side - 1)), @as(u8, @intCast(side - 1)) } ++ size),
        });
        // The first round says how long the file is.
        if (!whole or len == file.len) return file;
        len = @intCast(file.len);
    }
}

test "the tiles of a grid have no more to read together than one picture may have" {
    // 1,024 tiles, and 4,096 of them, where each is all of the file, and where each
    // is compared with an `av1C` of 70,000 bytes.
    for ([_]struct { bool, usize }{ .{ true, 0 }, .{ false, 70_000 } }) |case| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const gpa = arena.allocator();
        const picture = try read(gpa, try testGrid(gpa, 32, case[0], case[1]));
        try testing.expectEqual(@as(usize, 1024), picture.color.tiles.len);
        try testing.expectEqual(@as(u32, 2048), picture.width);
        try testing.expectError(error.Corrupt, read(gpa, try testGrid(gpa, 64, case[0], case[1])));
    }
}
