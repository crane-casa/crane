//! What a style sheet's text means, made once for all the sheets of a document that have it.
//!
//! A page of components has a style element in the shadow tree of each, nearly always with the same text; one whose shadow trees come from the
//! server has it in the markup of every instance. Each element has a sheet of its own - its owner, its media, its title, whether it is disabled,
//! and an object for script - and each one's text was read, its rules made and indexed, and all of that kept: 860,000 instructions and 47 KB for
//! thirty rules, for each component of a page.
//!
//! So a sheet is found by its text, and one of a text that another has reads that one's rules and their index (`TextSheet`), which are nobody's
//! alone. Nobody can tell: they are what the sheet's own would be, as long as script changes none.
//!
//! - Script asks a sheet for its rules (`SheetRecord.rulesWith`): it makes them of the text, for itself. The objects of a rule are one sheet's, and
//!   what a script does with them is done to it alone. As long as it changes nothing the sheet goes on with the index that it has, so the look
//!   costs no style; with the first change it leaves (`SheetRecord.leaveSame`). A sheet that is alone with the rules takes them instead.
//! - The last few texts that no sheet has any more stay as they were read (`TextSheets.ended`): a page that changes its theme, or opens and closes a
//!   component, takes a style element out and puts it, or one like it, in again.
//! - A text is not shared where one of its rules is more than what it says: an @import fetches, an @font-face makes a font of the document, and
//!   of the rest only what is known to be the text alone may stand in it (`mayShare`).
//! - Once DevTools asks for a document's sheets, or for the rules of an element, each has its own (`StyleEngine.sheetsStandAlone`): it says of a rule
//!   which sheet it is in.
//!
//! Blink keeps the contents of its inline sheets by their text (StyleEngine::CreateSheet, core/css/style_engine.cc), a sheet that is about to be
//! changed copies them (CSSStyleSheet::WillMutateRules), and a linked sheet's are kept with the resource (CSSStyleSheetResource). WebKit does it
//! for style elements in shadow trees (Style::InlineStyleSheetOwner, style/InlineStyleSheetOwner.cpp), Gecko for inline sheets and linked ones
//! (css::Loader::LoadInlineStyle, SharedStyleSheetCache), whose sheets share their inner part until one is changed.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const infra = @import("infra");
const inspector_probes = @import("../inspector_probes.zig");
const SheetRecord = @import("sheet.zig").SheetRecord;
const ActiveUses = @import("sheet.zig").ActiveUses;

/// What one text means, for the sheets that have it.
pub const TextSheet = struct {
    allocator: Allocator,
    /// The sheets that read it.
    holders: u32 = 0,
    /// Where it is found; null once the document's style engine is gone.
    places: ?*TextSheets,
    key: Key,
    /// The rules and their index, as those of a sheet that no element owns and no script sees. OWNED.
    read: *SheetRecord,
    /// The text again, of which a sheet makes rules of its own: from the second one that has it on. OWNED.
    text: ?[]u8,
    /// What the text said of itself (`says`).
    said: std.enums.EnumFieldStruct(Question, ?bool, @as(?bool, null)) = .{},
    /// Where one of its sheets is active, or several.
    active: ActiveUses = .{},

    /// What is asked of every sheet of a document, by `SheetRecord`'s own names.
    pub const Question = enum { mayLoad, mayAnimate, mayRemember, maySetScrollSides };

    /// `record`'s own, which had its text alone and has no holder left: it is what is `read` from here.
    fn of(record: *SheetRecord) Allocator.Error!*TextSheet {
        // (Each object of a sheet's holds it.)
        invariant.assert(record.views.items.len == 0 and record.list == null, @src());
        const self = try record.allocator.create(TextSheet);
        record.detach();
        self.* = .{ .allocator = record.allocator, .places = record.found_in, .key = record.text_key, .read = record, .text = null };
        record.refs = 1;
        record.found_in = null;
        return self;
    }

    /// Of what `first` was read to, or will be, whose text is `text`: it reads this one from here, as its first holder.
    fn take(first: *SheetRecord, text: []const u8) Allocator.Error!*TextSheet {
        const a = first.allocator;
        const its = try a.dupe(u8, text);
        errdefer a.free(its);
        const self = try a.create(TextSheet);
        errdefer a.destroy(self);
        const read = try SheetRecord.create(a, "", .{
            .location = first.location,
            .base_url = first.base_url,
            .referrer_policy = first.referrer_policy,
            .encoding = first.encoding,
            .origin_clean = first.origin_clean,
            .mode = first.mode,
        });
        read.text_length = first.text_length;
        self.* = .{ .allocator = a, .places = first.found_in, .key = first.text_key, .read = read, .text = its };
        first.giveRules(read);
        first.found_in = null;
        first.same = self.hold();
        return self;
    }

    pub fn hold(self: *TextSheet) *TextSheet {
        self.holders += 1;
        return self;
    }

    /// One of its sheets has it no longer. With the last one it goes, or waits for another for a while.
    pub fn release(self: *TextSheet) void {
        self.holders -= 1;
        if (self.holders != 0) return;
        if (self.places) |places| places.keep(self) else self.end();
    }

    fn end(self: *TextSheet) void {
        const a = self.allocator;
        self.read.unref();
        if (self.text) |text| a.free(text);
        a.destroy(self);
    }

    /// `record`, whose rules script asks for, has them for itself: what is here, when nobody else reads it, and else the text to make them of.
    pub fn giveTo(self: *TextSheet, record: *SheetRecord) Allocator.Error!void {
        invariant.assert(record.same == self and record.rules == null, @src());
        if (self.holders != 1) {
            const own = try self.allocator.dupe(u8, self.text.?);
            if (record.text) |old| self.allocator.free(old);
            record.text = own;
            return;
        }
        self.read.giveRules(record);
        // (DevTools shows a sheet's text as it came: `SheetRecord.rulesWith`.)
        if (record.text == null and inspector_probes.titlesObserved()) if (self.text) |text| {
            record.text = text;
            self.text = null;
        };
        record.text_length = self.read.text_length;
        record.same = null;
        // It is still what its text says, and found by it.
        if (self.places) |places| places.replace(self.key, record);
        self.end();
    }

    /// The answer of each sheet that has it. The rules, once read, keep theirs, and of the text it is asked once.
    pub fn says(self: *TextSheet, comptime question: Question) bool {
        const ask = @field(SheetRecord, @tagName(question));
        if (self.read.rules != null) return ask(self.read);
        const said = &@field(self.said, @tagName(question));
        if (said.* == null) said.* = ask(self.read);
        return said.*.?;
    }
};

/// A keyed hash of the text and of all else that a sheet's rules are read with, under a secret of the document's: two texts of one name would have
/// each other's rules, and a page shows texts that others wrote - the `<style>` of a message, of a comment - beside its own.
pub const Key = u128;

fn keyOf(secret: *const [Hash.key_length]u8, text: []const u8, options: SheetRecord.Options) Key {
    var with: Hash = .init(secret);
    // (What says how long each part is comes first: no two sheets are one row of bytes.)
    with.update(std.mem.asBytes(&[_]usize{
        options.base_url.len,
        if (options.location) |location| location.len + 1 else 0,
        if (options.encoding) |encoding| @intFromPtr(encoding) else 0,
        @as(usize, @backingInt(options.referrer_policy)) << 2 | @as(usize, @intFromBool(options.origin_clean)) << 1 | @intFromBool(options.mode.quirks),
    }));
    with.update(options.base_url);
    if (options.location) |location| with.update(location);
    with.update(text);
    return with.finalInt();
}

const Hash = std.crypto.auth.siphash.SipHash128(1, 3);

/// The shortest text that is looked for: reading a shorter one costs less than finding it.
const least = 24;

/// Whether the rules of a sheet of `text` are all that there is to it.
pub fn mayShare(text: []const u8) bool {
    if (text.len < least) return false;
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, '@')) |found| {
        at = found + 1;
        // (A name with an escape in it is none of these, and what stands in a string or in a comment is taken for a rule.)
        for (alone) |name| {
            if (!std.ascii.startsWithIgnoreCase(text[at..], name)) continue;
            const behind = at + name.len;
            if (behind == text.len or !(std.ascii.isAlphanumeric(text[behind]) or text[behind] == '-' or text[behind] == '_' or text[behind] == '\\' or text[behind] >= 0x80)) break;
        } else return false;
    }
    return true;
}

/// The at-rules that are what their text says, whichever sheet of the document they stand in.
const alone = [_][]const u8{ "media", "supports", "keyframes", "-webkit-keyframes", "container", "layer", "starting-style", "scope" };

/// The sheets of a document by their texts: a field of its style engine's rare state.
pub const TextSheets = struct {
    map: Map = .empty,
    guard: infra.tombstones.TombstoneGuard = .{},
    /// Of the names (`keyOf`), from the first one on.
    secret: ?[Hash.key_length]u8 = null,
    /// The texts whose last sheet went, and none came since, the last one last.
    ended: [most_ended]?*TextSheet = @splat(null),

    const most_ended = 4;
    /// The longest text that stays so. (Of a longer one the rules are read as they are asked for, `sheet_text.Later`.)
    const longest_ended = 4096;

    const Map = std.HashMapUnmanaged(Key, Place, struct {
        pub fn hash(_: @This(), key: Key) u64 {
            return @truncate(key);
        }
        pub fn eql(_: @This(), a: Key, b: Key) bool {
            return a == b;
        }
    }, 80);

    /// Who has the text.
    const Place = union(enum) {
        /// One sheet alone, as it was read. It says when it is not (`SheetRecord.leaveSame`).
        one: *SheetRecord,
        /// Several, or one that was not alone.
        many: *TextSheet,
    };

    /// A new sheet of `text` (`SheetRecord.create`), which has what another of the document's is read to.
    pub fn sheet(self: *TextSheets, allocator: Allocator, text: []const u8, options: SheetRecord.Options) Allocator.Error!*SheetRecord {
        if (self.secret == null) {
            self.secret = @as([Hash.key_length]u8, undefined);
            @import("platform").fillRandom(&self.secret.?);
        }
        const key = keyOf(&self.secret.?, text, options);
        self.guard.beforeInsert(&self.map);
        const place = try self.map.getOrPut(allocator, key);
        if (place.found_existing) {
            const same = switch (place.value_ptr.*) {
                .many => |same| same: {
                    if (same.text == null) same.text = try same.allocator.dupe(u8, text);
                    if (same.holders == 0) self.takeBack(same);
                    break :same same;
                },
                .one => |first| same: {
                    // One whose rules script looks into keeps them, and is found no more.
                    if (first.hasRuleObjects()) break :same null;
                    const same = try TextSheet.take(first, text);
                    place.value_ptr.* = .{ .many = same };
                    break :same same;
                },
            };
            if (same) |shared| {
                _ = shared.hold();
                errdefer shared.release();
                const record = try SheetRecord.create(allocator, "", options);
                record.same = shared;
                return record;
            }
            place.value_ptr.one.found_in = null;
        }
        const record = SheetRecord.create(allocator, text, options) catch |err| {
            self.forget(key);
            return err;
        };
        record.text_key = key;
        record.text_length = @intCast(@min(text.len, std.math.maxInt(u32)));
        record.found_in = self;
        place.value_ptr.* = .{ .one = record };
        return record;
    }

    /// `record`, which has its text alone, ends: whether what it was read to stays, and the record with it, for the next one that has the text.
    pub fn keepRead(self: *TextSheets, record: *SheetRecord) bool {
        // (What nobody asked for is not read.)
        if (record.rules == null or record.text_length > longest_ended) return false;
        const same = TextSheet.of(record) catch return false;
        self.map.getPtr(same.key).?.* = .{ .many = same };
        self.keep(same);
        return true;
    }

    /// No sheet has `same` any more. The one that has waited longest makes room.
    fn keep(self: *TextSheets, same: *TextSheet) void {
        if (same.read.rules == null or same.read.text_length > longest_ended) return self.drop(same);
        if (self.ended[0]) |first| self.drop(first);
        std.mem.copyForwards(?*TextSheet, self.ended[0 .. most_ended - 1], self.ended[1..]);
        self.ended[most_ended - 1] = same;
    }

    fn drop(self: *TextSheets, same: *TextSheet) void {
        self.forget(same.key);
        same.end();
    }

    /// `same` is some sheet's again.
    fn takeBack(self: *TextSheets, same: *TextSheet) void {
        const at = std.mem.indexOfScalar(?*TextSheet, &self.ended, same) orelse invariant.fail(@src(), "a text that no sheet has is not among those that wait");
        std.mem.copyBackwards(?*TextSheet, self.ended[1 .. at + 1], self.ended[0..at]);
        self.ended[0] = null;
    }

    /// Nobody has the text of `key` as it was read.
    pub fn forget(self: *TextSheets, key: Key) void {
        if (self.map.remove(key)) self.guard.noteRemoval(&self.map);
    }

    /// `record` has it, alone.
    fn replace(self: *TextSheets, key: Key, record: *SheetRecord) void {
        self.map.getPtr(key).?.* = .{ .one = record };
        record.text_key = key;
        record.found_in = self;
    }

    /// The document's style engine goes: its sheets live on, and are found no more.
    pub fn deinit(self: *TextSheets, allocator: Allocator) void {
        var places = self.map.valueIterator();
        while (places.next()) |place| switch (place.*) {
            .one => |record| record.found_in = null,
            .many => |same| same.places = null,
        };
        for (self.ended) |same| if (same) |its| its.end();
        self.map.deinit(allocator);
        self.* = .{};
    }
};

test "a text with an at-rule that is more than its text is not shared" {
    for ([_][]const u8{ "@media print { a { top: 0 } }", "a { content: \"x\" } @SUPPORTS (top: 0) { b { top: 0 } }", "a{}@keyframes x{from{top:0}} b { left: 0 }", "a { top: 0; left: 0; right: 0 }", "@layer a, b; a { top: 0 } @layer{}" }) |text|
        try std.testing.expect(mayShare(text));
    for ([_][]const u8{ "@import url(a.css); a { top: 0 }", "a { top: 0 } @font-face { src: url(a) }", "@property --a { syntax: '*'; inherits: false }", "@med\\69 a print { a { top: 0 } }", "@media\\20 print { a { top: 0 } }", "a { content: \"@\"; top: 0; left: 0 }", "@layerx { a { top: 0; left: 0 } }", "a { top: 0 }" }) |text|
        try std.testing.expect(!mayShare(text));
}
