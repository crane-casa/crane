//! What a style asks a font's features for (CSS Fonts 4 7.2, `font-variant` and `font-feature-settings`): digits that are all as wide, small capitals, a "0" with a stroke, each a glyph in the place
//! of another one (`GSUB`, lookup types 1 and 3; OpenType 1.9.1). Several letters that are one glyph are ligatures.zig's, whose features may be asked for too.
//!
//! What a font does by what stands around a letter (types 5, 6 and 8) and one glyph that becomes several (2) are left out.
//!
//! The file is a stranger's, and letters.zig says how it is read: each number within its table or not at all.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const bytes = @import("bytes.zig");
const sfnt = @import("sfnt.zig");
const lookups = @import("lookups.zig");

const Allocator = std.mem.Allocator;
const Feature = platform.FontFeature;
const tag = bytes.tag;
const u16At = bytes.u16At;
const from = bytes.from;

/// (A style has one or two.)
pub const most_features = 64;
const most_lookups = 256;

/// What a text has without asking (CSS Fonts 4 7.1), unless a style says no. (The features that place marks have forms of letters in a font or two as well, and all three browsers take those.)
const by_themselves = [_]Feature{
    .{ .tag = tag("ccmp"), .value = 1 }, .{ .tag = tag("locl"), .value = 1 }, .{ .tag = tag("rlig"), .value = 1 }, .{ .tag = tag("rclt"), .value = 1 },
    .{ .tag = tag("liga"), .value = 1 }, .{ .tag = tag("clig"), .value = 1 }, .{ .tag = tag("calt"), .value = 1 }, .{ .tag = tag("kern"), .value = 1 },
    .{ .tag = tag("mark"), .value = 1 }, .{ .tag = tag("mkmk"), .value = 1 },
};

/// By glyph the one that is in its place; null where that is each itself. `asked`: the last one of a name counts.
pub fn read(arena: Allocator, gpa: Allocator, face: sfnt.Face, num_glyphs: u16, asked: []const Feature) error{OutOfMemory}!?[]const u16 {
    if (num_glyphs == 0) return null;
    var both: [by_themselves.len + most_features]Feature = undefined;
    @memcpy(both[0..by_themselves.len], &by_themselves);
    const count = @min(asked.len, most_features);
    @memcpy(both[by_themselves.len..][0..count], asked[0..count]);
    const features = both[0 .. by_themselves.len + count];
    const table = face.find(tag("GSUB")) orelse return null;
    const all = try arena.alloc(u16, num_glyphs);
    for (all, 0..) |*glyph, i| glyph.* = @intCast(i);
    const any = apply(gpa, table, all, features) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Corrupt => return null,
    };
    return if (any) all else null;
}

/// Whether the font has something for each feature of `asked` that is one of small capitals, and any was asked for.
pub fn hasSmallCapitals(gpa: Allocator, face: sfnt.Face, asked: []const Feature) error{OutOfMemory}!bool {
    const table = face.find(tag("GSUB")) orelse return false;
    var own: std.ArrayList(u16) = .empty;
    defer own.deinit(gpa);
    var any = false;
    for (asked) |feature| {
        const is_one = for ([_]u32{ tag("smcp"), tag("c2sc"), tag("pcap"), tag("c2pc"), tag("unic") }) |name| {
            if (feature.tag == name) break feature.value != 0;
        } else false;
        if (!is_one) continue;
        own.clearRetainingCapacity();
        lookups.ofFeature(gpa, table, tag("latn"), platform.FontFeature.languageIn(asked), feature.tag, &own) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => return false,
        };
        if (own.items.len == 0) return false;
        any = true;
    }
    return any;
}

/// Those that a font has forms of letters for by their language, Latin's first.
const scripts = [_]u32{ tag("latn"), tag("cyrl"), tag("grek") };

const Asked = struct { lookup: u16, value: u32 };

fn apply(gpa: Allocator, table: []const u8, all: []u16, features: []const Feature) (bytes.Error || error{OutOfMemory})!bool {
    if (try u16At(table, 0) != 1) return false;
    var asked: std.ArrayList(Asked) = .empty;
    defer asked.deinit(gpa);
    var own: std.ArrayList(u16) = .empty;
    defer own.deinit(gpa);
    const language = platform.FontFeature.languageIn(features);
    for (features, 0..) |feature, i| {
        const is_last = for (features[i + 1 ..]) |later| {
            if (later.tag == feature.tag) break false;
        } else true;
        if (!is_last or feature.value == 0) continue;
        own.clearRetainingCapacity();
        // (A letter of Cyrillic has the form that Serbian has for it, which Latin's rules know nothing of.)
        const among: []const u32 = if (language != 0 and feature.tag == tag("locl")) &scripts else scripts[0..1];
        for (among) |script| try lookups.ofFeature(gpa, table, script, language, feature.tag, &own);
        for (own.items) |number| {
            const known = for (asked.items) |one| {
                if (one.lookup == number) break true;
            } else false;
            if (!known and asked.items.len < most_lookups) try asked.append(gpa, .{ .lookup = number, .value = feature.value });
        }
    }
    // (They are applied by their numbers, whichever feature each is of.)
    sorting.stable(Asked, asked.items, {}, struct {
        fn before(_: void, a: Asked, b: Asked) bool {
            return a.lookup < b.lookup;
        }
    }.before);
    const next = try gpa.alloc(u16, all.len);
    defer gpa.free(next);
    var any = false;
    for (asked.items) |one| {
        for (next, 0..) |*glyph, i| glyph.* = @intCast(i);
        const done = try gpa.alloc(bool, all.len);
        defer gpa.free(done);
        @memset(done, false);
        var subtables: lookups.Subtables = try .of(table, one.lookup, 7);
        while (try subtables.next()) |subtable| {
            if (subtable.kind != 1 and subtable.kind != 3) continue;
            const format = try u16At(subtable.data, 0);
            var covered: lookups.Runs = try .ofCoverage(subtable.data);
            while (try covered.next()) |run| {
                if (run.last < run.first) continue;
                for (run.first..@as(usize, run.last) + 1) |glyph| {
                    if (glyph >= all.len or done[glyph]) continue;
                    const place = @as(usize, run.value) + (glyph - run.first);
                    const other = (if (subtable.kind == 1) try single(subtable.data, format, @intCast(glyph), place) else try alternate(subtable.data, place, one.value)) orelse continue;
                    if (other >= all.len) continue;
                    done[glyph] = true;
                    next[glyph] = other;
                    any = true;
                }
            }
        }
        for (all) |*glyph| glyph.* = next[glyph.*];
    }
    return any;
}

fn single(data: []const u8, format: u16, glyph: u16, place: usize) bytes.Error!?u16 {
    if (format == 1) return glyph +% try u16At(data, 4);
    if (format != 2 or place >= try u16At(data, 4)) return null;
    return try u16At(data, 6 + 2 * place);
}

/// `value`: the first one is 1 (CSS Fonts 4 6.12).
fn alternate(data: []const u8, place: usize, value: u32) bytes.Error!?u16 {
    if (place >= try u16At(data, 4)) return null;
    const set = try from(data, try u16At(data, 6 + 2 * place));
    if (value == 0 or value > try u16At(set, 0)) return null;
    return try u16At(set, 2 * @as(usize, value));
}
