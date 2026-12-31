//! The font files of this machine, for a character that neither the page's own fonts nor Crane's have (platform protocol 6.10 `fallbackFont`; CSS Fonts 4 5.2 step 7, "the user agent performs an
//! installed font fallback procedure"; GitHub #2048).
//!
//! A file is mapped into memory and never read as a whole: a font of ideographs is 20 MB, and a page has some hundreds of them. What is known of it - which characters it has, how heavy it is - is found
//! when the first character is asked for that nobody has, and stays for as long as the process: the machine's fonts are the same for every page. (One that is written over while it is mapped would be
//! another font under our hands; who installs one puts a new file in the place of the old one.)
//!
//! Where the system has a word on which of them it is (CoreText), an adapter asks that first (`Source.first`). Elsewhere, and for what the system has no font of that can be drawn here, the directories of fonts are gone through:
//! of all fonts that have the character the one that `Rank` puts first. Chrome 160 and Firefox 162 ask fontconfig on Linux for all of its fonts in its order, with tables of families by script; Safari
//! has no Linux of its own. The order here needs neither the library nor its configuration, which a small machine has not: the fonts that are made to go together with one another for all scripts first
//! (Noto, whose name says so: "no more tofu"), then by what each file says of itself.

const std = @import("std");
const glyphs = @import("glyphs");
const host = @import("host");
const platform = @import("platform");
const sorting = @import("sorting");

const Allocator = std.mem.Allocator;
const Facts = glyphs.facts.Facts;
const Request = platform.FallbackRequest;

/// A font of a file.
pub const Face = struct {
    data: []const u8,
    which: u32,
    key: u64,
    facts: Facts,
    /// How soon it is taken by its name (`tierOf`).
    tier: Tier = .usual,
    /// Its letters are of one width, and it is made for texts that are to be so: the first for those, and the last for others.
    is_for_fixed: bool = false,

    pub fn has(self: *const Face, character: u21) bool {
        return self.facts.characters.glyphOf(character) != 0;
    }

    /// As the protocol has it.
    pub fn answer(self: *const Face, character: u32) platform.FallbackFont {
        return .{
            .data = .from(self.data),
            .which = self.which,
            .key = self.key,
            .advance = self.facts.advanceOf(self.facts.characters.glyphOf(@intCast(character))),
            .ascent = self.facts.ascent,
            .descent = self.facts.descent,
            .line_gap = self.facts.line_gap,
            .weight = self.facts.weight,
            .leans = self.facts.leans,
        };
    }
};

/// The protocol's `localFontFile`, of Crane's own fonts: those that a page finds by the name of their family.
pub fn ownFile(allocator: Allocator, face_name: platform.Str) platform.FontError!?platform.Bytes {
    const face = glyphs.builtin.named(face_name.slice()) orelse return null;
    return .from(try glyphs.builtin.data(allocator, face));
}

/// Whether this is the PostScript name of `face`.
pub fn isNamed(face: *const Face, name: []const u8) bool {
    return glyphs.facts.isNamed(face.data, face.which, name);
}

const Tier = enum(u2) {
    /// Made for texts in all scripts, to go together.
    first,
    usual,
    /// For something else than a text: letters of one width, or of a hand, or of dots.
    last,
};

pub const Library = struct {
    /// What it has is kept for as long as it is there: a file that is mapped stays so.
    arena: std.heap.ArenaAllocator,
    mutex: std.Io.Mutex = .init,
    /// By their paths; none are in a file that nobody can use.
    // tombstones: one goes only where the memory for it ran out
    files: std.StringHashMapUnmanaged([]Face) = .empty,
    /// All of the directories, once they were gone through, in the order of their paths.
    all: ?[]const *const Face = null,
    /// What was answered, by `Asked`.
    answers: std.AutoHashMapUnmanaged(u32, ?*const Face) = .empty,

    pub fn init(allocator: Allocator) Library {
        return .{ .arena = .init(allocator) };
    }

    /// Unmaps all of it: for a test, whose fonts nobody has any more.
    pub fn deinit(self: *Library) void {
        var each = self.files.valueIterator();
        while (each.next()) |faces| if (faces.len != 0) unmap(faces.*[0].data);
        self.arena.deinit();
    }

    /// The fonts of the file at `path`; none where there is no file, or nobody can draw what is in it. For who has the lock: `find`, and what that asks (`Source.first`).
    pub fn opened(self: *Library, path: []const u8) Allocator.Error![]const Face {
        const arena = self.arena.allocator();
        const entry = try self.files.getOrPut(arena, path);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = &.{};
        errdefer _ = self.files.remove(path);
        entry.key_ptr.* = try arena.dupe(u8, path);
        // (It has a frame for every character that there is.)
        if (std.ascii.findIgnoreCase(path, "lastresort") != null) return &.{};
        const mapped = map(path) orelse return &.{};
        errdefer unmap(mapped.data);
        const count = glyphs.facts.countOf(mapped.data);
        var faces: std.ArrayList(Face) = try .initCapacity(arena, count);
        const name = std.fs.path.basename(path);
        const tier = tierOf(name);
        for (0..count) |which| if (Facts.of(mapped.data, @intCast(which))) |facts| faces.appendAssumeCapacity(.{
            .data = mapped.data,
            .which = @intCast(which),
            .key = mapped.key,
            .facts = facts,
            .tier = if (facts.is_fixed) .last else tier,
            .is_for_fixed = facts.is_fixed and !isOdd(name),
        });
        if (faces.items.len == 0) unmap(mapped.data) else entry.value_ptr.* = faces.items;
        return faces.items;
    }

    /// Where the machine's fonts are.
    pub const Source = struct {
        directories: []const []const u8,
        /// What the system says of it, which is asked before the directories are gone through (`Library.opened`); null where that has no usable font. One for another country is taken where the directories have none
        /// for the text's own.
        first: ?*const fn (library: *Library, asked: *const Asked) Allocator.Error!?*const Face = null,
    };

    /// The font for `request` among all that `source` has; null where none has the character.
    pub fn find(self: *Library, request: *const Request, source: *const Source) Allocator.Error!?*const Face {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const asked: Asked = .of(request);
        if (self.answers.get(asked.number())) |known| return known;
        var found = if (source.first) |first| try first(self, &asked) else null;
        // (An ideograph in a font for another country is not what the system has shown itself, whose own font for this one nobody else may be able to read: another one for the country goes before it.)
        if (found == null or asked.farFrom(found.?) != .home) if (try self.amongAll(&asked, source.directories)) |other| {
            if (found == null or @backingInt(asked.farFrom(other)) < @backingInt(asked.farFrom(found.?))) found = other;
        };
        try self.answers.put(self.arena.allocator(), asked.number(), found);
        return found;
    }

    fn amongAll(self: *Library, asked: *const Asked, directories: []const []const u8) Allocator.Error!?*const Face {
        if (self.all == null) self.all = try self.gather(directories);
        var best: ?*const Face = null;
        var least: Rank = undefined;
        for (self.all.?, 0..) |face, i| {
            if (!face.has(asked.character) or asked.in_colours and !face.facts.has_colours) continue;
            const rank: Rank = .of(face, asked, i);
            if (best == null or rank.isBefore(least)) {
                best = face;
                least = rank;
            }
        }
        return best;
    }

    fn gather(self: *Library, directories: []const []const u8) Allocator.Error![]const *const Face {
        const arena = self.arena.allocator();
        var scratch: std.heap.ArenaAllocator = .init(self.arena.child_allocator);
        defer scratch.deinit();
        var walk: Walk = .{ .arena = scratch.allocator() };
        for (directories) |directory| try walk.into(directory, 0);
        sorting.unstable([]const u8, walk.paths.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        var out: std.ArrayList(*const Face) = .empty;
        for (walk.paths.items) |path| for (try self.opened(path)) |*face| try out.append(arena, face);
        return out.items;
    }
};

/// The files of fonts below some directories.
const Walk = struct {
    arena: Allocator,
    paths: std.ArrayList([]const u8) = .empty,
    /// The directories that it was in: a link may lead back.
    seen: std.AutoHashMapUnmanaged(std.Io.File.INode, void) = .empty,

    const deepest = 8;
    const most = 50_000;

    fn into(self: *Walk, path: []const u8, depth: u8) Allocator.Error!void {
        const io = host.io();
        var directory = std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true }) catch return;
        defer directory.close(io);
        const stat = directory.stat(io) catch return;
        if ((try self.seen.getOrPut(self.arena, stat.inode)).found_existing) return;
        var it = directory.iterate();
        while (it.next(io) catch return) |entry| {
            if (self.paths.items.len == most) return;
            const own = try std.fs.path.join(self.arena, &.{ path, entry.name });
            if (isFont(entry.name)) {
                try self.paths.append(self.arena, own);
            } else switch (entry.kind) {
                .directory, .sym_link, .unknown => if (depth < deepest and entry.name[0] != '.') try self.into(own, depth + 1),
                else => {},
            }
        }
    }

    fn isFont(name: []const u8) bool {
        for ([_][]const u8{ ".ttf", ".otf", ".ttc", ".otc" }) |end| if (std.ascii.endsWithIgnoreCase(name, end)) return true;
        return false;
    }
};

/// What is asked, as far as the answer goes by it.
pub const Asked = struct {
    character: u21,
    is_bold: bool,
    has_serifs: bool,
    leans: bool,
    is_fixed: bool = false,
    written: Country,
    in_colours: bool = false,

    fn of(asked: *const Request) Asked {
        const character: u21 = @intCast(@min(asked.character, 0x10FFFF));
        return .{
            .character = character,
            .is_bold = asked.weight >= 600,
            .has_serifs = asked.has_serifs,
            .leans = asked.leans,
            .is_fixed = asked.is_fixed,
            .in_colours = asked.in_colours,
            .written = if (isIdeographic(character)) .of(asked.language.slice()) else .none,
        };
    }

    /// How far the shapes of `face` are from those of the text's country.
    pub fn farFrom(self: *const Asked, face: *const Face) Country.Far {
        return self.written.from(face.facts.written);
    }

    fn number(self: *const Asked) u32 {
        return @as(u32, self.character) | @as(u32, @intFromBool(self.is_bold)) << 21 | @as(u32, @intFromBool(self.has_serifs)) << 22 | @as(u32, @intFromBool(self.leans)) << 23 | @as(u32, @backingInt(self.written)) << 24 |
            @as(u32, @intFromBool(self.in_colours)) << 27 | @as(u32, @intFromBool(self.is_fixed)) << 28;
    }
};

/// Where an ideograph is written as the text has it: the same character has another shape in each (Unicode's Han unification).
pub const Country = enum(u3) {
    none,
    japan,
    china,
    korea,
    taiwan,
    hongkong,

    /// Of a language as BCP 47 has it: by its script where it says one, then by its region.
    pub fn of(language: []const u8) Country {
        var parts = std.mem.splitScalar(u8, language, '-');
        const first = parts.first();
        if (std.ascii.eqlIgnoreCase(first, "ja")) return .japan;
        if (std.ascii.eqlIgnoreCase(first, "ko")) return .korea;
        // Those of China's languages that have a name of their own.
        const is_chinese = for ([_][]const u8{ "zh", "yue", "wuu", "cmn", "hak", "nan", "gan", "hsn", "lzh" }) |one| {
            if (std.ascii.eqlIgnoreCase(first, one)) break true;
        } else false;
        if (!is_chinese) return .none;
        var found: Country = if (std.ascii.eqlIgnoreCase(first, "yue")) .hongkong else if (std.ascii.eqlIgnoreCase(first, "lzh")) .taiwan else .china;
        while (parts.next()) |part| {
            if (std.ascii.eqlIgnoreCase(part, "Hans")) return .china;
            if (std.ascii.eqlIgnoreCase(part, "Hant") and found == .china) found = .taiwan;
            if (std.ascii.eqlIgnoreCase(part, "TW")) found = .taiwan;
            for ([_][]const u8{ "HK", "MO" }) |region| if (std.ascii.eqlIgnoreCase(part, region)) {
                found = .hongkong;
            };
        }
        return found;
    }

    /// How far a font whose ideographs are of `written` is from this country.
    fn from(self: Country, written: Facts.Written) Far {
        const is_for_one = @popCount(@as(u5, @bitCast(written))) == 1;
        const is_in = switch (self) {
            .none => return .home,
            .japan => written.japan,
            .china => written.china,
            .korea => written.korea,
            .taiwan => written.taiwan,
            // (`OS/2` has no bit for Hong Kong. Its shapes are near those of Taiwan.)
            .hongkong => if (written.hongkong) return .home else written.taiwan,
        };
        if (!is_in) return .abroad;
        return if (!is_for_one) .several else if (self == .hongkong) .near else .home;
    }

    /// Made for this country alone, for the one that writes most like it, for it and others, and for others.
    pub const Far = enum(u2) { home, near, several, abroad };
};

/// Whether the shape of `character` goes by the country: Han, and the signs beside it.
pub fn isIdeographic(character: u21) bool {
    return switch (character) {
        0x2E80...0x303F, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFD => true,
        else => false,
    };
}

/// Which of two fonts that both have the character comes first: by the first of these in which they differ.
const Rank = struct {
    /// Of a text that is no emoji: a font for those comes behind all others.
    colours: u1,
    country: u2,
    tier: u2,
    feet: u1,
    slope: u1,
    weight: u16,
    place: usize,

    fn of(face: *const Face, asked: *const Asked, place: usize) Rank {
        const facts = &face.facts;
        const wanted: u16 = if (asked.is_bold) 700 else 400;
        return .{
            .colours = @intFromBool(facts.has_colours != asked.in_colours),
            .country = @backingInt(asked.farFrom(face)),
            .tier = if (asked.is_fixed and face.is_for_fixed) 0 else 1 + @as(u2, @backingInt(face.tier)),
            .feet = @intFromBool(facts.has_serifs != asked.has_serifs),
            .slope = @intFromBool(facts.leans != asked.leans),
            .weight = if (facts.weight > wanted) facts.weight - wanted else wanted - facts.weight,
            .place = place,
        };
    }

    fn isBefore(a: Rank, b: Rank) bool {
        inline for (@typeInfo(Rank).@"struct".field_names) |name| if (@field(a, name) != @field(b, name)) return @field(a, name) < @field(b, name);
        return false;
    }
};

fn tierOf(name: []const u8) Tier {
    if (std.ascii.findIgnoreCase(name, "mono") != null or isOdd(name)) return .last;
    for ([_][]const u8{ "noto", "sourcehan", "lohit" }) |first| if (std.ascii.startsWithIgnoreCase(name, first)) return .first;
    return .usual;
}

/// Not for a text as others have it: Kufi and Nastaliq are styles of Arabic's, Rashi one of Hebrew's; UKai is written with a brush, and Unifont is of dots.
fn isOdd(name: []const u8) bool {
    return for ([_][]const u8{ "kufi", "nastaliq", "rashi", "ukai", "unifont", "unjoined", "handwrit", "display", "purisa" }) |other| {
        if (std.ascii.findIgnoreCase(name, other) != null) break true;
    } else false;
}

const Mapped = struct { data: []align(std.heap.page_size_min) const u8, key: u64 };

fn map(path: []const u8) ?Mapped {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&buffer, "{s}", .{path}, 0) catch return null;
    const file = std.c.open(name, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, @as(c_uint, 0));
    if (file < 0) return null;
    defer _ = std.c.close(file);
    const stat = (std.Io.File{ .handle = file, .flags = .{ .nonblocking = false } }).stat(host.io()) catch return null;
    if (stat.kind != .file or stat.size < 12 or stat.size > 1 << 30) return null;
    const at = std.c.mmap(null, @intCast(stat.size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, file, 0);
    if (at == std.c.MAP_FAILED) return null;
    // Which file it is and of when, and none of its bytes: a list of a picture tells its fonts apart by this.
    var hash: std.hash.Wyhash = .init(0x666F6E7473);
    std.hash.autoHash(&hash, stat.inode);
    std.hash.autoHash(&hash, stat.size);
    std.hash.autoHash(&hash, stat.mtime.nanoseconds);
    hash.update(path);
    return .{ .data = @as([*]align(std.heap.page_size_min) const u8, @ptrCast(@alignCast(at)))[0..@intCast(stat.size)], .key = hash.final() & ~@as(u64, 1 << 63) | 1 << 62 };
}

fn unmap(data: []const u8) void {
    _ = std.c.munmap(@ptrCast(@alignCast(@constCast(data.ptr))), data.len);
}

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

test "of the fonts that have a character the one for its country is taken, then one for texts, then by feet, slope and weight" {
    const testing = std.testing;
    const facts = Facts.of(glyphs.sample, 0).?;
    var faces: [7]Face = undefined;
    for (&faces, 0..) |*face, i| face.* = .{ .data = "", .which = 0, .key = i, .facts = facts, .tier = .usual };
    faces[0].tier = .last;
    faces[1].facts.weight = 700;
    faces[2].facts.written = .{ .japan = true, .china = true };
    faces[3].facts.written = .{ .japan = true };
    faces[4].facts.written = .{ .taiwan = true };
    faces[4].facts.has_serifs = true;
    faces[5].facts.leans = true;
    faces[6].tier = .last;
    faces[6].is_for_fixed = true;
    const Case = struct { request: Request, wanted: usize };
    for ([_]Case{
        .{ .request = .{ .character = 'A' }, .wanted = 2 },
        .{ .request = .{ .character = 'A', .weight = 700 }, .wanted = 1 },
        .{ .request = .{ .character = 'A', .has_serifs = true }, .wanted = 4 },
        .{ .request = .{ .character = 'A', .leans = true }, .wanted = 5 },
        .{ .request = .{ .character = 'A', .leans = true, .is_fixed = true }, .wanted = 6 },
        .{ .request = .{ .character = 0x6F22, .language = .from("ja") }, .wanted = 3 },
        .{ .request = .{ .character = 0x6F22, .language = .from("zh-CN") }, .wanted = 2 },
        .{ .request = .{ .character = 0x6F22, .language = .from("zh-HK"), .weight = 700 }, .wanted = 4 },
        .{ .request = .{ .character = 0x6F22, .language = .from("yue") }, .wanted = 4 },
        // (Nobody has one for Korea.)
        .{ .request = .{ .character = 0x6F22, .language = .from("ko") }, .wanted = 2 },
    }) |case| {
        const asked: Asked = .of(&case.request);
        var best: usize = 0;
        for (1..faces.len) |i| if (Rank.of(&faces[i], &asked, i).isBefore(Rank.of(&faces[best], &asked, best))) {
            best = i;
        };
        errdefer std.debug.print("{x} in {s}\n", .{ case.request.character, case.request.language.slice() });
        try testing.expectEqual(case.wanted, best);
    }
    try testing.expectEqual(.first, tierOf("NotoSansThai-Regular.ttf"));
    try testing.expectEqual(.last, tierOf("NotoSansMono-Regular.ttf"));
    try testing.expectEqual(.usual, tierOf("Garuda.ttf"));
    try testing.expect(isOdd("unifont.otf") and !isOdd("DejaVuSansMono.ttf"));
}

test "the files below a directory are found once, mapped, and stay" {
    const testing = std.testing;
    const io = host.io();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.createDir(io, "deeper", .default_dir);
    try directory.dir.writeFile(io, .{ .sub_path = "deeper/one.ttf", .data = glyphs.sample });
    try directory.dir.writeFile(io, .{ .sub_path = "none.ttf", .data = "no font at all" });
    try directory.dir.writeFile(io, .{ .sub_path = "read me", .data = glyphs.sample });
    try directory.dir.symLink(io, "..", "deeper/back", .{ .is_directory = true });
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = buffer[0..try directory.dir.realPath(io, &buffer)];
    var library: Library = .init(testing.allocator);
    defer library.deinit();
    const source: Library.Source = .{ .directories = &.{ path, "/there/is/no/such/directory" } };
    const found = (try library.find(&.{ .character = 'A' }, &source)).?;
    try testing.expectEqual(1, library.all.?.len);
    try testing.expectEqualStrings(glyphs.sample, found.data);
    const answer = found.answer('A');
    try testing.expect(answer.advance > 0 and answer.key == found.key);
    try testing.expectEqual(null, try library.find(&.{ .character = 0x10FFFF }, &source));
    // It is not looked for again.
    try directory.dir.deleteTree(io, "deeper");
    try testing.expectEqual(found, (try library.find(&.{ .character = 'A' }, &source)).?);
}

test "an ideograph is of the font for its country, by the name of that where it says to be for several (GitHub #2048)" {
    const testing = std.testing;
    const io = host.io();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // As the faces of Noto Sans CJK have them: the first three say the same, Japan, China and Korea, and the other two Japan, Korea and Taiwan.
    const three = 1 << 17 | 1 << 18 | 1 << 19;
    const others = 1 << 17 | 1 << 19 | 1 << 20;
    const names = [_]struct { []const u8, u32 }{ .{ "Noto Sans CJK JP", three }, .{ "Noto Sans CJK KR Black", three }, .{ "Noto Sans CJK SC", three }, .{ "Noto Sans CJK TC", others }, .{ "Noto Sans CJK HK", others } };
    var files: [names.len][]const u8 = undefined;
    for (names, &files, 0..) |name, *file, i| {
        file.* = try glyphs.made_fonts.han(arena.allocator(), name[0], name[1]);
        try directory.dir.writeFile(io, .{ .sub_path = &.{ 'n', 'o', 't', 'o', 'a' + @as(u8, @intCast(i)), '.', 't', 't', 'f' }, .data = file.* });
    }
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const source: Library.Source = .{ .directories = &.{buffer[0..try directory.dir.realPath(io, &buffer)]} };
    var library: Library = .init(testing.allocator);
    defer library.deinit();
    for ([_]struct { []const u8, usize }{ .{ "ja", 0 }, .{ "ko", 1 }, .{ "ko-KR", 1 }, .{ "zh", 2 }, .{ "zh-Hans", 2 }, .{ "zh-CN", 2 }, .{ "zh-Hant", 3 }, .{ "zh-TW", 3 }, .{ "zh-HK", 4 }, .{ "zh-Hant-HK", 4 }, .{ "yue", 4 }, .{ "zh-Hans-HK", 2 }, .{ "", 0 } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const found = (try library.find(&.{ .character = 0x6F22, .language = .from(row[0]) }, &source)).?;
        try testing.expectEqualStrings(names[row[1]][0], for (files, names) |file, name| {
            if (std.mem.eql(u8, file, found.data)) break name[0];
        } else "none");
    }
    // The system names the one for Japan, whatever the language is, as macOS does where nobody but itself can draw its font for China.
    const System = struct {
        var japans: []const u8 = "";

        fn first(own: *Library, _: *const Asked) Allocator.Error!?*const Face {
            const faces = try own.opened(japans);
            return if (faces.len == 0) null else &faces[0];
        }
    };
    System.japans = try std.fs.path.join(arena.allocator(), &.{ source.directories[0], "notoa.ttf" });
    for ([_]struct { []const u8, []const []const u8, usize }{ .{ "zh-Hans", source.directories, 2 }, .{ "ja", source.directories, 0 }, .{ "", source.directories, 0 }, .{ "zh-Hans", &.{}, 0 } }) |row| {
        errdefer std.debug.print("{s}, the system's first\n", .{row[0]});
        var own: Library = .init(testing.allocator);
        defer own.deinit();
        const found = (try own.find(&.{ .character = 0x6F22, .language = .from(row[0]) }, &.{ .directories = row[1], .first = System.first })).?;
        try testing.expectEqualStrings(files[row[2]], found.data);
    }
}
