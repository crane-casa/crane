//! What matchMedia() makes of a text, made once for the MediaQueryLists of one text (lane bind621, GitHub #621).
//!
//! A page asks for one query again and again: a component that reads `matchMedia('(min-width: 600px)').matches` whenever it renders
//! makes a MediaQueryList each time, of the same text. Parsing the text and writing the list out again (`media`) was two thirds of
//! such a call, 17,000 instructions of 26,000. So the parsed list is one object, counted: each MediaQueryList of the text has a
//! count on it, and the document's style engine one on each of the last few. Nothing a MediaQueryList is asked changes it: it is
//! evaluated against the document's media environment at each read.
//!
//! Blink, WebKit and Gecko parse at every call (css/media_query_matcher.cc MediaQueryMatcher::MatchMedia, css/MediaQueryMatcher.cpp
//! MediaQueryMatcher::matchMedia, layout/style/MediaQueryList.cpp MediaQueryList::MediaQueryList).
//!
//! On the agent's thread only, as the document and its MediaQueryLists are.

const std = @import("std");
const css = @import("css");

/// A media query list, parsed, with its serialization.
pub const Parsed = struct {
    allocator: std.mem.Allocator,
    /// Who has a count on it: MediaQueryLists, and a `MediaTexts`.
    holders: u32 = 1,
    list: css.media_queries.MediaQueryList,
    /// The text it was parsed of. OWNED.
    source: []const u8,
    /// CSSOM 4.2 "serialize a media query list": what `media` answers. OWNED.
    media: []const u8,

    /// CSSOM 4.2 "parse a media query list" for `source`, with one count, the caller's.
    pub fn make(allocator: std.mem.Allocator, source: []const u8) error{OutOfMemory}!*Parsed {
        var list = try css.media_queries.MediaQueryList.parse(allocator, source);
        errdefer list.deinit();
        var media: std.Io.Writer.Allocating = .init(allocator);
        defer media.deinit();
        list.serialize(&media.writer) catch return error.OutOfMemory;
        const written = try media.toOwnedSlice();
        errdefer allocator.free(written);
        const text = try allocator.dupe(u8, source);
        errdefer allocator.free(text);
        const made = try allocator.create(Parsed);
        made.* = .{ .allocator = allocator, .list = list, .source = text, .media = written };
        return made;
    }

    /// One count more, the caller's.
    pub fn hold(self: *Parsed) *Parsed {
        self.holders += 1;
        return self;
    }

    /// One count less: the last one frees it.
    pub fn release(self: *Parsed) void {
        self.holders -= 1;
        if (self.holders != 0) return;
        const allocator = self.allocator;
        self.list.deinit();
        allocator.free(self.source);
        allocator.free(self.media);
        allocator.destroy(self);
    }
};

/// A longer text is not kept: it would stay for as long as the document.
const longest_kept = 1024;

/// The texts a document was asked for last, each with a count on what it was parsed to.
pub const MediaTexts = struct {
    /// Filled from the first; then each new text takes the place of the one that came before all the others.
    places: [most]?*Parsed = @splat(null),
    /// The place of the next new text.
    next: u8 = 0,

    /// As many as a page asks for in turn: a layout's breakpoints, the colour scheme, the pointer, less motion.
    const most = 8;

    /// What `source` is parsed to, with a count of the caller's.
    pub fn parsed(self: *MediaTexts, allocator: std.mem.Allocator, source: []const u8) error{OutOfMemory}!*Parsed {
        for (self.places) |place| {
            const kept = place orelse break;
            if (std.mem.eql(u8, kept.source, source)) return kept.hold();
        }
        const made = try Parsed.make(allocator, source);
        if (source.len > longest_kept) return made;
        const place = &self.places[self.next];
        if (place.*) |old| old.release();
        place.* = made.hold();
        self.next = (self.next + 1) % most;
        return made;
    }

    pub fn deinit(self: *MediaTexts) void {
        for (self.places) |place| (place orelse break).release();
        self.* = .{};
    }
};

test "a text is parsed once while it is one of the last asked for, and what it was parsed to lives as long as one holds it" {
    const testing = std.testing;
    var texts: MediaTexts = .{};
    defer texts.deinit();
    const first = try texts.parsed(testing.allocator, "SCREEN  and (min-width:1px)");
    defer first.release();
    try testing.expectEqualStrings("screen and (min-width: 1px)", first.media);
    const again = try texts.parsed(testing.allocator, "SCREEN  and (min-width:1px)");
    defer again.release();
    try testing.expectEqual(first, again);
    try testing.expectEqual(@as(u32, 3), first.holders);
    // Another way to write it is another text.
    const other = try texts.parsed(testing.allocator, "screen and (min-width: 1px)");
    defer other.release();
    try testing.expect(other != first);
    try testing.expectEqualStrings(first.media, other.media);
    // As many new ones as there are places: the first gives its place up, and stands by the counts it has.
    var buffer: [64]u8 = undefined;
    for (0..MediaTexts.most) |i| (try texts.parsed(testing.allocator, try std.fmt.bufPrint(&buffer, "(min-width: {d}px)", .{i}))).release();
    try testing.expectEqual(@as(u32, 2), first.holders);
    try testing.expectEqualStrings("screen and (min-width: 1px)", first.media);
    const anew = try texts.parsed(testing.allocator, first.source);
    defer anew.release();
    try testing.expect(anew != first);
}

test "a long text is parsed and not kept" {
    const testing = std.testing;
    var texts: MediaTexts = .{};
    defer texts.deinit();
    const long: [longest_kept + 1]u8 = @splat('a');
    const one = try texts.parsed(testing.allocator, &long);
    defer one.release();
    const two = try texts.parsed(testing.allocator, &long);
    defer two.release();
    try testing.expect(one != two);
    try testing.expectEqual(@as(u32, 1), one.holders);
}

test "a text there is no memory to parse leaves the ones that are kept" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var texts: MediaTexts = .{};
            defer texts.deinit();
            (try texts.parsed(allocator, "print, (orientation: landscape)")).release();
            (try texts.parsed(allocator, "print, (orientation: landscape)")).release();
            (try texts.parsed(allocator, "not all")).release();
        }
    }.run, .{});
}
