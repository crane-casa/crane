//! A CSS declaration block (CSSOM 6.6): the declarations of a style rule
//! or of an element's style attribute, and the CSSOM algorithms over them.
//!
//! A block normally holds longhands - a shorthand is expanded when it is set
//! (Cascade 5 section 3) and coalesced again when the block is serialized
//! ("serialize a CSS declaration block"). A declaration of a property Crane
//! does not support is kept as written, for read-back only (stated, design
//! section 6.2, ruling Q7): CSSOM returns it, the cascade never sees it.
//! A declaration with var(), env() or random-item() is a pending-substitution
//! value of each longhand it sets (Values 5 Appendix A, pending_values.zig);
//! a custom property declaration is a `.custom` entry (CSS Variables 1).
//!
//! Spec: https://drafts.csswg.org/cssom-1/#css-declaration-blocks
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssstyledeclaration-interface

const std = @import("std");
const invariant = @import("invariant");
const dropping = @import("dropping");
const hot = invariant.hot;
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const properties = @import("properties.zig");
const rules = @import("rules.zig");
const css_tokenizer = @import("tokenizer.zig");
const values = @import("style_values.zig");
const custom_properties = @import("custom_properties.zig");
const computed_style = @import("computed_style.zig");
const pending_values = @import("pending_values.zig");
const plain_values = @import("plain_values.zig");
const BlockText = @import("block_text.zig").BlockText;
const owned_room = @import("owned_room.zig");

const Longhand = properties.Longhand;
const Shorthand = properties.Shorthand;
const Property = properties.Property;
const Assigned = properties.Assigned;
const Assignment = properties.Assignment;

/// One CSS declaration of a supported longhand.
pub const Declaration = struct {
    longhand: Longhand,
    value: Assigned,
    important: bool,
};

/// A declaration of a property Crane does not support, as written.
pub const Unparsed = struct {
    /// Lowercased unless a custom property.
    name: []u8,
    value: []u8,
    important: bool,
};

/// A custom property declaration (CSS Variables 1 §2): its case-sensitive
/// name and its value, both shared by reference with the computed styles
/// they reach.
pub const Custom = struct {
    name: *custom_properties.Text,
    value: custom_properties.Specified,
    important: bool,
};

/// What a declaration may say that its document has to know, of all that its sheets and its elements' style attributes have: from the first one on that says
/// it, the document does work for it that no other has. Of most declarations none is true, and all are asked together (dom.style.sheet_says).
pub const Says = packed struct(u8) {
    /// It names a resource (dom.style.resource_loading `entryNamesResource`).
    loads: bool = false,
    /// It is of a transition-* or an animation-* (`Entry.animates`).
    animates: bool = false,
    /// It has a size remembered, or a fallback (`Entry.remembers`).
    remembers: bool = false,
    /// It is of a scroll-margin-* or a scroll-padding-*.
    scroll_sides: bool = false,
    /// It makes a scroll container snap (`Entry.snaps`).
    snaps: bool = false,
    _: u3 = 0,

    pub const all: Says = .{ .loads = true, .animates = true, .remembers = true, .scroll_sides = true, .snaps = true };

    pub fn isNone(self: Says) callconv(hot) bool {
        return @as(u8, @bitCast(self)) == 0;
    }

    pub fn with(self: Says, more: Says) callconv(hot) Says {
        return @bitCast(@as(u8, @bitCast(self)) | @as(u8, @bitCast(more)));
    }

    pub fn without(self: Says, less: Says) callconv(hot) Says {
        return @bitCast(@as(u8, @bitCast(self)) & ~@as(u8, @bitCast(less)));
    }

    /// What both say.
    pub fn of(self: Says, other: Says) callconv(hot) Says {
        return @bitCast(@as(u8, @bitCast(self)) & @as(u8, @bitCast(other)));
    }
};

pub const Entry = union(enum) {
    typed: Declaration,
    unparsed: Unparsed,
    custom: Custom,

    /// What it may say, by its longhand and by the kind of its value alone: all else it does not.
    pub fn maySay(self: *const Entry) callconv(hot) Says {
        return switch (self.*) {
            .typed => |*d| switch (d.value) {
                .value => |*value| longhands_say[@backingInt(d.longhand)].with(values_say[@backingInt(std.meta.activeTag(value.*))]),
                .css_wide => longhands_say[@backingInt(d.longhand)],
            },
            .unparsed, .custom => .all,
        };
    }

    pub fn name(self: *const Entry) []const u8 {
        return switch (self.*) {
            .typed => |d| d.longhand.name(),
            .unparsed => |u| u.name,
            .custom => |c| c.name.bytes,
        };
    }

    pub fn important(self: *const Entry) bool {
        return switch (self.*) {
            .typed => |d| d.important,
            .unparsed => |u| u.important,
            .custom => |c| c.important,
        };
    }

    /// A declaration of transition-* or animation-* (the shorthands included: a
    /// block stores a shorthand as its longhands).
    pub fn animates(self: *const Entry) bool {
        return switch (self.*) {
            .typed => |d| animation_longhands[@backingInt(d.longhand)],
            .unparsed => |u| namesAnimation(u.name),
            .custom => false,
        };
    }

    /// A declaration of a scroll-margin-* or a scroll-padding-*. A CSS-wide keyword sets none (`all: unset`): it takes the initial value or another rule's. But `inherit` takes the parent's, whose own `style`
    /// attribute may say one.
    pub fn setsScrollSide(self: *const Entry) bool {
        return self.* == .typed and (self.typed.value != .css_wide or self.typed.value.css_wide == .inherit) and longhands_say[@backingInt(self.typed.longhand)].scroll_sides;
    }

    /// A declaration of contain-intrinsic-* that says `auto`, by which an element remembers how large it was (CSS Sizing 4 5.2.1), or one of content-visibility that
    /// does, by which it is found at each update whether anybody sees it (CSS Contain 2 4), or one of position-try-fallbacks that says some, of which an update notes the
    /// one that a box is placed by (CSS Anchor Positioning 1 6.5.1.1); or one that may say it: it has a function in it that is replaced at computed-value time.
    pub fn remembers(self: *const Entry) bool {
        return switch (self.*) {
            .typed => |d| remembering_longhands[@backingInt(d.longhand)] and switch (d.value) {
                .value => |value| if (d.longhand == .position_try_fallbacks) !value.isKeyword(.none) else value == .text_values or value == .pending or (value == .keyword and value.keyword == .auto),
                .css_wide => false,
            },
            .unparsed => |u| namesRemembered(u.name),
            .custom => false,
        };
    }

    /// A declaration of scroll-snap-type that says more than `none`, or may: from then on a layout may scroll what it lays out (CSS Scroll Snap 1 4.1.3).
    pub fn snaps(self: *const Entry) bool {
        return switch (self.*) {
            .typed => |d| d.longhand == .scroll_snap_type and switch (d.value) {
                .value => |value| !value.isKeyword(.none),
                .css_wide => false,
            },
            .unparsed => |u| namesSnapping(u.name),
            .custom => false,
        };
    }
};

fn namesAnimation(name: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(name, "transition") or std.ascii.startsWithIgnoreCase(name, "animation");
}

/// What a declaration of each longhand may say, whatever its value.
const longhands_say: [Longhand.count]Says = blk: {
    @setEvalBranchQuota(200_000);
    var out: [Longhand.count]Says = undefined;
    for (&out, 0..) |*says, i| {
        const name = @as(Longhand, @fromBackingInt(@intCast(i))).name();
        says.* = .{ .animates = namesAnimation(name), .remembers = namesRemembered(name), .scroll_sides = std.mem.startsWith(u8, name, "scroll-margin-") or std.mem.startsWith(u8, name, "scroll-padding-"), .snaps = namesSnapping(name) };
    }
    break :blk out;
};

/// What a declaration with each kind of value may say, whatever its longhand: that it names a resource.
const values_say: [@typeInfo(values.Value).@"union".field_names.len]Says = blk: {
    var out: [@typeInfo(values.Value).@"union".field_names.len]Says = @splat(.{});
    // The kinds of `Value.resourceUrls`, and what is known when it is computed.
    for ([_]std.meta.Tag(values.Value){ .text, .content, .cursor, .paint, .motion_path, .filter, .layers, .image, .pending }) |kind| out[@backingInt(kind)] = .{ .loads = true };
    break :blk out;
};

fn namesRemembered(name: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(name, "contain-intrinsic-") or std.ascii.eqlIgnoreCase(name, "content-visibility") or
        std.ascii.eqlIgnoreCase(name, "position-try-fallbacks") or std.ascii.eqlIgnoreCase(name, "position-try");
}

fn namesSnapping(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "scroll-snap-type");
}

/// `namesRemembered` of each longhand.
const remembering_longhands: [Longhand.count]bool = blk: {
    @setEvalBranchQuota(100_000);
    var out: [Longhand.count]bool = undefined;
    for (&out, 0..) |*remembers, i| remembers.* = namesRemembered(@as(Longhand, @fromBackingInt(@intCast(i))).name());
    break :blk out;
};

/// The longhands of which only an update of the rendering, or a layout, finds what a declaration does (`DeclarationBlock.Kind.animated`).
const updated_longhands: [Longhand.count]bool = blk: {
    var out = animation_longhands;
    for (&out, remembering_longhands) |*updated, remembers| updated.* = updated.* or remembers;
    out[@backingInt(Longhand.scroll_snap_type)] = true;
    break :blk out;
};

/// `namesAnimation` of each longhand.
const animation_longhands: [Longhand.count]bool = blk: {
    @setEvalBranchQuota(100_000);
    var out: [Longhand.count]bool = undefined;
    for (&out, 0..) |*animates, i| animates.* = namesAnimation(@as(Longhand, @fromBackingInt(@intCast(i))).name());
    break :blk out;
};

pub const DeclarationBlock = struct {
    allocator: Allocator,
    kind: Kind = .{},
    /// CSSOM "declarations", in order. Grown through `makeRoom`, freed through
    /// `freeEntries`: the first one's place may be its owner's (`initIn`).
    entries: std.ArrayList(Entry) = .empty,
    /// The number of custom property declarations: the cascade looks for
    /// them only in a block that has some.
    custom_count: u32 = 0,
    /// `contentHash`, cached: 24 bits, little-endian, 0 when not computed
    /// (Blink's CSSPropertyValueSet `hash_`, computed lazily by GetHash).
    /// It sits in the 3 bytes of padding after `custom_count` and
    /// `context`, so a block stays 48 B and an ElementStyle does not grow
    /// (the size pin below). Every writer resets it (`content_writers`).
    content_hash: [3]u8 = .{ 0, 0, 0 },

    /// Every pub method that can change the entries the cascade reads; each
    /// resets the cached content hash (`contentChanged`), as each of
    /// Blink's CSSPropertyValueSet mutators calls InvalidateHashIfComputed
    /// (css_property_value_set.cc, chromium f1bd91298bf0: RemovePropertyAtIndex,
    /// SetProperty, SetLonghandProperty, Clear, RemovePropertiesInSet ...).
    /// A pub method taking `*DeclarationBlock` that is not listed here fails
    /// to compile (the check after this struct): review it, make it reset
    /// the hash, then list it. Code outside this file that writes `entries`
    /// directly (page descriptors, font faces, font requests, animation
    /// effect blocks) never writes an element's own block, the only blocks
    /// whose hash is read; Debug builds recompute every cached hash read.
    pub const content_writers = [_][]const u8{ "deinit", "clear", "appendDeclarations", "addWritten", "addTexts", "moveTo", "moveOut", "setProperty", "setSupportedProperty", "setPlain", "setPlainText", "setPlainSet", "setPlainCustom", "setValidatedProperty", "setValidatedCustom", "removeProperty", "removeSupportedProperty", "setCssText", "setPlainCssText" };

    pub const Kind = packed struct(u8) {
        /// Anchor Position 1 §6.4 limits position-try descriptors at every
        /// entry point, including later CSSOM mutation. Ordinary blocks keep
        /// their existing property and unsupported-descriptor behavior.
        context: Context = .style,
        /// `entries` is the room that the block's owner has beside it
        /// (`initIn`), no memory of `allocator`.
        in_place: bool = false,
        /// Some entry since the block was empty last animates (`Entry.animates`),
        /// or is of a contain-intrinsic-* and may have a size remembered
        /// (`Entry.remembers`), or of scroll-snap-type (`Entry.snaps`): asked at every
        /// write of an element's own block, few of which ever had one.
        animated: bool = false,
        /// Some entry since then is of a logical property (`margin-inline-start`): what
        /// a change of a declaration asks of all that stand behind it, a border's
        /// seventeen of each other, begins with this (`mappingConflictAfter`).
        logical: bool = false,
        /// A style rule's that nobody asked for yet: its declarations are in the text of its sheet still, and there are none here (dom.style.rules
        /// `Rule.block` reads them; GitHub #1080). Of such a one `animated` is the `updates` of `block_text.laterEnd`.
        unread: bool = false,
        _: u1 = 0,
    };

    pub const Context = enum(u3) {
        style,
        position_try,
        keyframe,
        /// CSS Mixins 1 §2.1.2 / §7.2: a CSSFunctionDeclarations run of an
        /// @function body - only the `result` descriptor and custom
        /// properties (local variables), never `!important` (Blink
        /// AtRuleDescriptorParser::ParseAtFunctionDescriptor;
        /// CSSFunctionDescriptors::IsPropertyValid). `result` is kept as a
        /// custom entry named "result" (`customName`).
        function,

        fn allows(self: Context, property: Property, important: bool) bool {
            if (self == .style) return true;
            if (self == .function) return false;
            if (important) return false;
            const longhands: []const Longhand = switch (property) {
                .longhand => |l| &.{l},
                .shorthand => |s| s.longhands(),
            };
            for (longhands) |l| {
                if (self == .keyframe) {
                    if (!keyframePropertyAllowed(l.name())) return false;
                } else if (!position_try_properties.has(l.name())) return false;
            }
            return true;
        }
    };

    // Animations 1 §3 and Animations 2 §4.10 permit timing-function and
    // composition inside keyframes, but none of the other animation controls.
    fn keyframePropertyAllowed(name: []const u8) bool {
        if (std.ascii.eqlIgnoreCase(name, "animation-timing-function") or
            std.ascii.eqlIgnoreCase(name, "animation-composition")) return true;
        return !std.ascii.eqlIgnoreCase(name, "animation") and !std.ascii.startsWithIgnoreCase(name, "animation-");
    }

    const position_try_properties = std.StaticStringMap(void).initComptime(.{
        .{ "top", {} },                .{ "right", {} },            .{ "bottom", {} },              .{ "left", {} },
        .{ "inset-block-start", {} },  .{ "inset-block-end", {} },  .{ "inset-inline-start", {} },  .{ "inset-inline-end", {} },
        .{ "margin-top", {} },         .{ "margin-right", {} },     .{ "margin-bottom", {} },       .{ "margin-left", {} },
        .{ "margin-block-start", {} }, .{ "margin-block-end", {} }, .{ "margin-inline-start", {} }, .{ "margin-inline-end", {} },
        .{ "width", {} },              .{ "min-width", {} },        .{ "max-width", {} },           .{ "height", {} },
        .{ "min-height", {} },         .{ "max-height", {} },       .{ "block-size", {} },          .{ "min-block-size", {} },
        .{ "max-block-size", {} },     .{ "inline-size", {} },      .{ "min-inline-size", {} },     .{ "max-inline-size", {} },
        .{ "align-self", {} },         .{ "justify-self", {} },     .{ "position-anchor", {} },     .{ "position-area", {} },
    });

    pub fn init(allocator: Allocator) DeclarationBlock {
        return .{ .allocator = allocator };
    }

    /// `init` for a block whose owner has places for its first declarations
    /// beside it, `room`, good for as long as the block: a script that sets one
    /// property of a new element's style takes no memory for a list of one
    /// (GitHub #766), nor does a rule that a script inserts (GitHub #1011). With
    /// one declaration more the list has memory of its own.
    pub fn initIn(allocator: Allocator, room: []Entry) DeclarationBlock {
        return .{ .allocator = allocator, .kind = .{ .in_place = true }, .entries = .initBuffer(room) };
    }

    pub fn deinit(self: *DeclarationBlock) void {
        self.clear();
        self.freeEntries();
    }

    /// Room for `more` declarations than there are.
    inline fn makeRoom(self: *DeclarationBlock, more: usize) Allocator.Error!void {
        if (self.entries.capacity - self.entries.items.len < more) try self.grow(more);
    }

    noinline fn grow(self: *DeclarationBlock, more: usize) Allocator.Error!void {
        const count = self.entries.items.len;
        if (!self.kind.in_place) return self.entries.ensureUnusedCapacity(self.allocator, more);
        // The second declaration of a style that script made: four fill a block of the heap (224 bytes of 256).
        var own: std.ArrayList(Entry) = .empty;
        try own.ensureTotalCapacityPrecise(self.allocator, @max(4, count + more));
        own.appendSliceAssumeCapacity(self.entries.items);
        self.entries = own;
        self.kind.in_place = false;
    }

    fn append(self: *DeclarationBlock, entry: Entry) Allocator.Error!void {
        if (self.entries.items.len == self.entries.capacity) try self.makeRoom(1);
        self.entries.appendAssumeCapacity(entry);
        switch (entry) {
            .typed => |d| {
                const l = @backingInt(d.longhand);
                if (updated_longhands[l]) self.kind.animated = true;
                if (logical_longhands[l]) self.kind.logical = true;
            },
            else => if (entry.animates() or entry.remembers() or entry.snaps()) {
                self.kind.animated = true;
            },
        }
    }

    /// `append` of a declaration of `l`, written where it stands.
    inline fn appendTyped(self: *DeclarationBlock, l: Longhand, value: Assigned, important: bool) Allocator.Error!void {
        try self.makeRoom(1);
        self.entries.addOneAssumeCapacity().* = .{ .typed = .{ .longhand = l, .value = value, .important = important } };
        if (updated_longhands[@backingInt(l)]) self.kind.animated = true;
        if (logical_longhands[@backingInt(l)]) self.kind.logical = true;
    }

    /// The list's memory, its entries freed or another's by now.
    fn freeEntries(self: *DeclarationBlock) void {
        if (!self.kind.in_place) self.entries.deinit(self.allocator);
        self.entries = .empty;
        self.kind.in_place = false;
    }

    /// Empty the declarations.
    pub fn clear(self: *DeclarationBlock) void {
        self.contentChanged();
        for (self.entries.items) |*e| self.freeEntry(e);
        dropping.all(&self.entries);
        self.kind.animated = false;
        self.kind.logical = false;
        invariant.assert(self.custom_count == 0, @src());
    }

    fn freeEntry(self: *DeclarationBlock, e: *Entry) void {
        switch (e.*) {
            .typed => |d| d.value.release(),
            .unparsed => |u| {
                self.allocator.free(u.name);
                self.allocator.free(u.value);
            },
            .custom => |c| {
                c.name.release();
                c.value.release();
                self.custom_count -= 1;
            },
        }
    }

    /// CSSOM "parse a CSS declaration block" from `text` (a style
    /// attribute's value, a cssText). `options.allocator` is the block's.
    pub fn parse(options: properties.ParseOptions, text: []const u8) Allocator.Error!DeclarationBlock {
        return parseInContext(options, text, .style);
    }

    pub fn parseInContext(options: properties.ParseOptions, text: []const u8, context: Context) Allocator.Error!DeclarationBlock {
        var block = DeclarationBlock.init(options.allocator);
        block.kind.context = context;
        errdefer block.deinit();
        try block.declare(options, text);
        return block;
    }

    /// The declarations of `text` into this block, which has none yet; and none
    /// with an error.
    fn declare(self: *DeclarationBlock, options: properties.ParseOptions, text: []const u8) Allocator.Error!void {
        invariant.assert(self.entries.items.len == 0, @src());
        self.contentChanged();
        errdefer self.clear();
        if (rules.PlainDeclarations.of(text)) |plain| if (try self.declarePlain(options, plain)) return;
        const parsed = try rules.parseDeclarationList(options.allocator, text);
        defer rules.freeDeclarationList(options.allocator, parsed);
        var seen: Seen = .empty;
        defer seen.deinit(self.allocator);
        for (parsed) |d| try self.addParsed(options, d.name, d.value, d.important, &seen);
    }

    /// `setCssText` of a text whose every value is read at one look
    /// (plain_values), `width: 50%; color: red`, as nearly every one is: with no
    /// list in memory for up to eight longhands, and nothing asked of the
    /// element's document, for such a text has no address and no number that
    /// quirks mode reads another way. False, and nothing is done, for any other
    /// text. An element's own block, which allows every property.
    pub fn setPlainCssText(self: *DeclarationBlock, text: []const u8) Allocator.Error!bool {
        invariant.assert(self.kind.context == .style, @src());
        const plain = rules.PlainDeclarations.withFunctions(text) orelse return false;
        var room = owned_room.unfilled([8]Entry);
        var parsed: DeclarationBlock = .initIn(self.allocator, &room);
        errdefer parsed.deinit();
        if (!try parsed.declareAtOneLook(plain)) {
            parsed.deinit();
            return false;
        }
        const count = parsed.entries.items.len;
        if (!parsed.kind.in_place) {
            self.clear();
            self.freeEntries();
            self.entries = parsed.entries;
        } else {
            // Room first: with an error the declarations are what they were.
            if (self.entries.capacity < count) {
                var own: std.ArrayList(Entry) = .empty;
                try own.ensureTotalCapacityPrecise(self.allocator, @max(4, count));
                self.clear();
                self.freeEntries();
                self.entries = own;
            } else self.clear();
            self.entries.appendSliceAssumeCapacity(parsed.entries.items);
        }
        self.kind.animated = parsed.kind.animated;
        self.kind.logical = parsed.kind.logical;
        self.contentChanged();
        return true;
    }

    /// The declarations of `plain` into this block, which has none yet, when every value is read at one look. False for any
    /// other text, with some of them there.
    fn declareAtOneLook(self: *DeclarationBlock, plain: rules.PlainDeclarations) Allocator.Error!bool {
        var declarations = plain;
        while (declarations.next()) |d| switch (properties.lookup(d.name) orelse return false) {
            .longhand => |l| try self.putParsed(l, .{ .value = try plain_values.readIn(self.allocator, l, d.value) orelse return false }, d.important),
            .shorthand => |s| {
                const set = try plain_values.readSet(self.allocator, s, d.value) orelse return false;
                defer set.release();
                try self.putSet(s, &set, d.important, null);
            },
        };
        if (builtin.mode == .debug and !(declaresAsTokens(self.allocator, plain) catch true))
            std.debug.panic("a text read at one look does not declare what its tokens do: {s}", .{plain.text});
        return true;
    }

    /// `putParsed` of each longhand of `s`, whose values `set` has.
    fn putSet(self: *DeclarationBlock, s: Shorthand, set: *const plain_values.Set, important: bool, seen: ?*Seen) Allocator.Error!void {
        for (s.longhands(), 0..) |l, i| {
            const value = set.valueAt(l, i);
            if (set.counted != 0) value.retain();
            try self.put(l, .{ .value = value }, important, seen);
        }
    }

    /// `declare` of a plain text, read declaration by declaration where it
    /// stands (GitHub #766). False, and nothing declared, when it declares
    /// something that is kept for read-back alone, whose text is the token
    /// stream's to write.
    fn declarePlain(self: *DeclarationBlock, options: properties.ParseOptions, plain: rules.PlainDeclarations) Allocator.Error!bool {
        if (builtin.mode == .debug and !(declaresAsTokens(options.allocator, plain) catch true))
            std.debug.panic("a plain text does not declare what its tokens do: {s}", .{plain.text});
        var seen: Seen = .empty;
        defer seen.deinit(self.allocator);
        var declarations = plain;
        while (declarations.next()) |d| {
            if (!std.mem.startsWith(u8, d.name, "--")) {
                if (properties.lookup(d.name)) |property| {
                    try self.addSupported(options, property, d.value, d.important, &seen);
                    continue;
                }
                if (isSpecDeclarationName(d.name)) {
                    self.clear();
                    return false;
                }
            }
            try self.addParsed(options, d.name, d.value, d.important, &seen);
        }
        return true;
    }

    /// Whether a plain text declares what its token stream does: the same
    /// names, values and importance, in the same order. In memory of its own
    /// where that is enough, so that what a page allocates for its styles is
    /// the same in every build and a test can count it.
    fn declaresAsTokens(general: Allocator, plain: rules.PlainDeclarations) Allocator.Error!bool {
        var room: [16 * 1024]u8 = undefined;
        var room_first: std.heap.BufferFirstAllocator = .init(&room, general);
        const allocator = room_first.allocator();
        const parsed = try rules.parseDeclarationList(allocator, plain.text);
        defer rules.freeDeclarationList(allocator, parsed);
        return declaresAll(plain, parsed);
    }

    /// Whether a plain text declares `parsed`, and nothing else.
    fn declaresAll(plain: rules.PlainDeclarations, parsed: []const rules.Declaration) bool {
        var declarations = plain;
        for (parsed) |want| {
            const got = declarations.next() orelse return false;
            if (!std.mem.eql(u8, got.name, want.name) or got.important != want.important or !sameTokens(got.value, want.value)) return false;
        }
        return declarations.next() == null;
    }

    /// Whether two values are the same tokens: the token stream's text has one
    /// space for each run of white space, and a comment between two tokens that
    /// stood side by side and would not when read again.
    fn sameTokens(a: []const u8, b: []const u8) bool {
        var x = css_tokenizer.Tokenizer.init(a);
        var y = css_tokenizer.Tokenizer.init(b);
        while (true) {
            const s = x.next();
            const t = y.next();
            if (s.token_type != t.token_type) return false;
            if (s.token_type == .eof) return true;
            if (s.token_type != .whitespace and !std.mem.eql(u8, s.value, t.value)) return false;
        }
    }

    /// A block from a rule's parsed declarations: each property's grammar
    /// applied, an invalid declaration dropped.
    pub fn fromDeclarations(options: properties.ParseOptions, parsed: []const rules.Declaration) Allocator.Error!DeclarationBlock {
        return fromDeclarationsInContext(options, parsed, .style);
    }

    pub fn fromDeclarationsInContext(options: properties.ParseOptions, parsed: []const rules.Declaration, context: Context) Allocator.Error!DeclarationBlock {
        var block = DeclarationBlock.init(options.allocator);
        block.kind.context = context;
        errdefer block.deinit();
        var seen: Seen = .empty;
        defer seen.deinit(block.allocator);
        for (parsed) |d| try block.addParsed(options, d.name, d.value, d.important, &seen);
        return block;
    }

    /// CSS Syntax 3 section 5.5.5: continue a declaration run after a
    /// discarded rule, preserving importance and specified order without
    /// reparsing the declarations already in this block.
    pub fn appendDeclarations(self: *DeclarationBlock, options: properties.ParseOptions, parsed: []const rules.Declaration) Allocator.Error!void {
        self.contentChanged();
        // (To look at what is there takes longer than one declaration does.)
        if (parsed.len == 1) return self.addParsed(options, parsed[0].name, parsed[0].value, parsed[0].important, null);
        var seen: Seen = .empty;
        defer seen.deinit(self.allocator);
        seen.readAgain(self);
        for (parsed) |d| try self.addParsed(options, d.name, d.value, d.important, &seen);
    }

    /// One parsed declaration into the block. A later declaration of a
    /// longhand replaces an earlier one, and moves to the end - unless the
    /// earlier is important and the later is not, which the cascade's
    /// order would make lose anyway (Blink's parsed declaration sets do the
    /// same).
    fn addParsed(self: *DeclarationBlock, options: properties.ParseOptions, name: []const u8, value_text: []const u8, important: bool, seen: ?*Seen) Allocator.Error!void {
        self.contentChanged();
        if (self.customName(name)) |key| return self.addCustom(options, key, value_text, important, seen);
        // CSS Mixins 1 §2.1.2: "Unknown descriptors are invalid and ignored".
        if (self.kind.context == .function) return;
        const property = properties.lookup(name) orelse {
            if (self.kind.context == .position_try) return;
            if (self.kind.context == .keyframe and (important or !keyframePropertyAllowed(name))) return;
            // CSSOM "parse a CSS declaration block" drops what the CSS specs
            // ignore - an unknown property's declaration, as Chrome, Firefox
            // and Safari do (css/cssom/style-set-cssText.html). Crane keeps
            // one for read-back only when a CSS spec defines the name: a
            // departure from the spec (docs/deviations.md), narrowed by
            // rulings conf2-2 and conf2-3.
            if (!isSpecDeclarationName(name)) return;
            try self.setUnparsed(name, value_text, important);
            return;
        };
        return self.addSupported(options, property, value_text, important, seen);
    }

    /// `addParsed` of a declaration that stands in a sheet's text as `written`
    /// (block_text.zig): its name in any case, its value as the page wrote it. The
    /// readers of values take either text; what is kept for read-back alone is kept
    /// as its tokens are written.
    ///
    /// `seen`, where the caller has it, says what the block has, and is kept so (`Seen`).
    pub fn addWritten(self: *DeclarationBlock, options: properties.ParseOptions, written: BlockText.Declaration, seen: ?*Seen) Allocator.Error!void {
        const name = written.name;
        if (std.mem.startsWith(u8, name, "--") or self.kind.context == .function) return self.addParsed(options, name, written.value, written.important, seen);
        if (properties.lookup(name)) |property| {
            self.contentChanged();
            return self.addSupported(options, property, written.value, written.important, seen);
        }
        // (A name longer than any of theirs is none.)
        if (!isSpecDeclarationName(name)) return;
        var lowered: [spec_name_length]u8 = undefined;
        const text = try rules.serializeComponentValues(options.allocator, written.value);
        defer options.allocator.free(text);
        return self.addParsed(options, std.ascii.lowerString(&lowered, name), text, written.important, seen);
    }

    /// The declarations that stand in `inside` from where it is, up to the first thing that is none: what that is. (`addWritten` of each, and one whose value
    /// is one word, number or colour - `top: 1px; margin: 0` -, as most are, goes from the text to its place.) `seen` as there.
    pub fn addTexts(self: *DeclarationBlock, options: properties.ParseOptions, inside: *BlockText, seen: *Seen) Allocator.Error!enum { end, rule, at_rule, unknown } {
        self.contentChanged();
        while (true) {
            const begun = switch (inside.begin()) {
                .declaration => |begun| begun,
                .end => return .end,
                .rule => return .rule,
                .at_rule => return .at_rule,
                .unknown => return .unknown,
            };
            const written: BlockText.Declaration = if (inside.oneWord(begun.value)) |word| one: {
                if (self.kind.context == .style) if (properties.lookup(begun.name)) |property| switch (property) {
                    .longhand => |l| if (plain_values.readHere(l, word)) |value| {
                        try self.put(l, .{ .value = value }, false, seen);
                        continue;
                    },
                    .shorthand => |s| if (try plain_values.readSet(self.allocator, s, word)) |set| {
                        defer set.release();
                        try self.putSet(s, &set, false, seen);
                        continue;
                    },
                };
                break :one .{ .name = begun.name, .value = word, .important = false };
            } else switch (inside.finish(begun.name, begun.value)) {
                .declaration => |written| written,
                .rule => return .rule,
                .unknown => return .unknown,
                .end, .at_rule => invariant.fail(@src(), "a declaration's value is no block's end"),
            };
            try self.addWritten(options, written, seen);
        }
    }

    /// This block with its declarations in `room`, which is as long as they are many and good for as long as the block is (`initIn`). This one has
    /// none then, and its memory for the next.
    pub fn moveTo(self: *DeclarationBlock, room: []Entry) DeclarationBlock {
        invariant.assert(room.len == self.entries.items.len, @src());
        @memcpy(room, self.entries.items);
        var moved = self.*;
        moved.entries = .initBuffer(room);
        moved.entries.items.len = room.len;
        moved.kind.in_place = true;
        moved.contentChanged();
        // (They are the other's: nothing is written over them.)
        self.entries.items.len = 0;
        self.custom_count = 0;
        self.kind.animated = false;
        self.kind.logical = false;
        self.contentChanged();
        return moved;
    }

    /// `moveTo` memory of their own, for as many as they are.
    pub fn moveOut(self: *DeclarationBlock) Allocator.Error!DeclarationBlock {
        const room = try self.allocator.alloc(Entry, self.entries.items.len);
        var moved = self.moveTo(room);
        moved.kind.in_place = false;
        moved.contentChanged();
        return moved;
    }

    /// `addParsed` of a supported property's declaration, the block's content
    /// said to change.
    fn addSupported(self: *DeclarationBlock, options: properties.ParseOptions, property: properties.Property, value_text: []const u8, important: bool, seen: ?*Seen) Allocator.Error!void {
        if (self.kind.context != .style and !self.kind.context.allows(property, important)) return;
        // A longhand's is one declaration, with no list of them.
        if (property == .longhand) {
            const l = property.longhand;
            // One word, one number or one colour, as nearly every value is, goes from the text to its place.
            if (!options.leavesToGrammar(value_text)) if (plain_values.readHere(l, value_text)) |value| return self.put(l, .{ .value = value }, important, seen);
            const value = try properties.parseLonghandBeyond(options, l, value_text) orelse return;
            return self.put(l, value, important, seen);
        }
        if (try plain_values.readSet(self.allocator, property.shorthand, value_text)) |set| {
            defer set.release();
            return self.putSet(property.shorthand, &set, important, seen);
        }
        var assignments: std.ArrayList(Assignment) = .empty;
        defer assignments.deinit(self.allocator);
        if (!try properties.parseDeclaration(options, property, value_text, &assignments)) return;
        var consumed: usize = 0;
        defer for (assignments.items[consumed..]) |a| a.value.release();
        for (assignments.items) |a| {
            consumed += 1;
            try self.put(a.longhand, a.value, important, seen);
        }
    }

    /// `putParsed`, in the caller's own code where the longhand is new to the block: it comes behind the others, and is compared with none.
    inline fn put(self: *DeclarationBlock, l: Longhand, value: Assigned, important: bool, seen: ?*Seen) Allocator.Error!void {
        if (seen) |s| if (!s.longhands.isSet(@backingInt(l))) {
            s.longhands.set(@backingInt(l));
            if (builtin.mode == .debug) invariant.assert(self.indexOf(l) == null, @src());
            errdefer value.release();
            return self.appendTyped(l, value, important);
        };
        return self.putParsed(l, value, important);
    }

    /// `addParsed` of a longhand's parsed value, consumed.
    fn putParsed(self: *DeclarationBlock, l: Longhand, value: Assigned, important: bool) Allocator.Error!void {
        errdefer value.release();
        if (self.indexOf(l)) |i| {
            if (self.entries.items[i].important() and !important) return value.release();
            var old = self.entries.orderedRemove(i);
            self.freeEntry(&old);
        }
        try self.appendTyped(l, value, important);
    }

    /// What a block that is being read has, or had: a declaration that is new to it needs no look through the others. A `border` has seventeen longhands, and a
    /// page's theme has custom properties by the hundred, 1,520 in one block (GitHub #2025). Blink and WebKit read a block with a set of either beside it
    /// (`FilterProperties`, css_parser_impl.cc; `filterProperties`, CSSParser.cpp), and Gecko keeps them with the block (`PropertyDeclarationIdSet`,
    /// declaration_block.rs).
    pub const Seen = struct {
        longhands: Longhands,
        /// The names of the block's custom properties, each its declaration's own, once there are `many`. In the block's allocator.
        // tombstones: no name is taken out; a block that loses one is read again, which clears it.
        names: Names = .empty,

        const Longhands = std.StaticBitSet(Longhand.count);
        const Names = std.HashMapUnmanaged(*const custom_properties.Text, void, ByText, 80);

        /// Fewer are looked at one by one.
        const many = 16;

        pub const empty: Seen = .{ .longhands = .empty };

        pub fn deinit(self: *Seen, allocator: Allocator) void {
            self.names.deinit(allocator);
        }

        /// For another block, which has nothing yet.
        pub fn clear(self: *Seen) void {
            self.longhands = .empty;
            dropping.all(&self.names);
        }

        /// For `block` as it stands.
        pub fn readAgain(self: *Seen, block: *const DeclarationBlock) void {
            self.clear();
            for (block.entries.items) |*entry| if (entry.* == .typed) self.longhands.set(@backingInt(entry.typed.longhand));
        }

        /// Whether `names` says which custom properties `block` has.
        fn knowsNames(self: *Seen, block: *const DeclarationBlock) Allocator.Error!bool {
            if (block.custom_count < many) return false;
            if (self.names.count() == 0) {
                try self.names.ensureTotalCapacity(block.allocator, block.custom_count);
                for (block.entries.items) |*entry| if (entry.* == .custom) self.names.putAssumeCapacityNoClobber(entry.custom.name, {});
            }
            if (builtin.mode == .debug) invariant.assert(self.names.count() == block.custom_count, @src());
            return true;
        }

        const ByText = struct {
            pub fn hash(_: ByText, name: *const custom_properties.Text) u64 {
                return spread(name.hash);
            }
            pub fn eql(_: ByText, a: *const custom_properties.Text, b: *const custom_properties.Text) bool {
                return a == b;
            }
        };

        /// A name that is no declaration's, by its bytes.
        const ByBytes = struct {
            name_hash: u32,

            pub fn hash(self: ByBytes, _: []const u8) u64 {
                return spread(self.name_hash);
            }
            pub fn eql(self: ByBytes, name: []const u8, entry: *const custom_properties.Text) bool {
                return entry.hash == self.name_hash and std.mem.eql(u8, entry.bytes, name);
            }
        };

        /// (The table takes its place from the low bits and its mark from the high ones.)
        fn spread(hash: u32) u64 {
            return @as(u64, hash) *% 0x9e37_79b9_7f4a_7c15;
        }
    };

    fn setUnparsed(self: *DeclarationBlock, name: []const u8, value_text: []const u8, important: bool) Allocator.Error!void {
        self.contentChanged();
        if (rules.declarationValueHasBadToken(value_text)) return;
        const custom = std.mem.startsWith(u8, name, "--");
        const name_copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(name_copy);
        if (!custom) _ = std.ascii.lowerString(name_copy, name_copy);
        const value_copy = try self.allocator.dupe(u8, std.mem.trim(u8, value_text, " \t\n\r\x0c"));
        errdefer self.allocator.free(value_copy);
        if (self.indexOfName(name_copy)) |i| {
            var old = self.entries.orderedRemove(i);
            self.freeEntry(&old);
        }
        try self.append(.{ .unparsed = .{ .name = name_copy, .value = value_copy, .important = important } });
    }

    /// A parsed custom property declaration (CSS Variables 1 §2). Invalid
    /// values and the reserved name `--` are dropped. Like a longhand, a
    /// later declaration replaces an earlier one and moves to the end -
    /// unless the earlier is important and the later is not (Blink's parsed
    /// declaration sets; css-variables variable-definition.html "!important
    /// 2"). Not in @position-try (Anchor Position 1 §6.4 lists its
    /// properties); in @keyframes only without !important. `seen` as `addWritten`'s.
    fn addCustom(self: *DeclarationBlock, options: properties.ParseOptions, name: []const u8, value_text: []const u8, important: bool, seen: ?*Seen) Allocator.Error!void {
        self.contentChanged();
        if (!self.customAllowed(name)) return;
        switch (self.kind.context) {
            .style => {},
            .position_try => return,
            // CSS Mixins 1: "!important invalidates declarations in function
            // bodies" (at-function-cssom.html; Blink ConsumeUnparsedValue
            // with allow_important_annotation=false rejects the
            // declaration, which so replaces no earlier one).
            .keyframe, .function => if (important) return,
        }
        const names: ?*Seen.Names = if (seen) |s| if (try s.knowsNames(self)) &s.names else null else null;
        const by_bytes: Seen.ByBytes = .{ .name_hash = if (names != null) custom_properties.nameHash(name) else 0 };
        const place = if (names != null and !names.?.containsAdapted(name, by_bytes)) null else self.indexOfCustom(name);
        if (place) |i| if (self.entries.items[i].custom.important and !important) return;
        const value = try custom_properties.parse(options, value_text) orelse return;
        errdefer value.release();
        const name_text = try custom_properties.Text.create(self.allocator, name);
        errdefer name_text.release();
        try self.makeRoom(1);
        if (names) |n| try n.ensureUnusedCapacity(self.allocator, 1);
        if (place) |i| {
            if (names) |n| _ = n.removeAdapted(name, by_bytes);
            var old = self.entries.orderedRemove(i);
            self.freeEntry(&old);
        }
        self.entries.appendAssumeCapacity(.{ .custom = .{ .name = name_text, .value = value, .important = important } });
        self.custom_count += 1;
        if (names) |n| n.putAssumeCapacityNoClobber(name_text, {});
    }

    /// setProperty() of a custom property (CSSOM 6.6.1 steps 5-9): the value
    /// parsed; "set a CSS declaration" replaces it in place, whatever its
    /// importance. True when the block changed.
    fn setCustom(self: *DeclarationBlock, options: properties.ParseOptions, name: []const u8, value_text: []const u8, important: bool) Allocator.Error!bool {
        if (!self.customAllowed(name)) return false;
        switch (self.kind.context) {
            .style => {},
            .position_try => return false,
            .keyframe, .function => if (important) return false,
        }
        return self.putCustom(name, try custom_properties.parse(options, value_text) orelse return false, important);
    }

    /// `setProperty` of the custom property `name`, with no importance, to a
    /// value that is one plain token, `only` of `value_text`
    /// (tokenizer.onlyToken). An element's own block.
    pub fn setPlainCustom(self: *DeclarationBlock, name: []const u8, value_text: []const u8, only: css_tokenizer.Only) Allocator.Error!bool {
        invariant.assert(self.kind.context == .style, @src());
        if (!self.customAllowed(name)) return false;
        return self.putCustom(name, try custom_properties.ofOneToken(self.allocator, value_text, only), false);
    }

    /// `setCustom` of the parsed `value`, consumed.
    fn putCustom(self: *DeclarationBlock, name: []const u8, value: custom_properties.Specified, important: bool) Allocator.Error!bool {
        if (self.indexOfCustom(name)) |i| {
            const existing = &self.entries.items[i].custom;
            if (existing.important == important and existing.value.eql(value)) {
                value.release();
                return false;
            }
            self.contentChanged();
            existing.value.release();
            existing.value = value;
            existing.important = important;
            return true;
        }
        errdefer value.release();
        const name_text = try custom_properties.Text.create(self.allocator, name);
        errdefer name_text.release();
        try self.append(.{ .custom = .{ .name = name_text, .value = value, .important = important } });
        self.contentChanged();
        self.custom_count += 1;
        return true;
    }

    fn indexOfCustom(self: *const DeclarationBlock, name: []const u8) ?usize {
        if (self.custom_count == 0) return null;
        // From the end: a name that is declared twice is so in one place, the second time for browsers that know the newer value.
        var i = self.entries.items.len;
        while (i != 0) {
            i -= 1;
            const entry = &self.entries.items[i];
            if (entry.* == .custom and std.mem.eql(u8, entry.custom.name.bytes, name)) return i;
        }
        return null;
    }

    /// The name of the custom entry `name` is in this block: a custom
    /// property's own (case-sensitive), or in a function body (CSS Mixins 1
    /// §2.2) the `result` descriptor's, matched ASCII case-insensitively as
    /// descriptor names are. Null for every other name.
    fn customName(self: *const DeclarationBlock, name: []const u8) ?[]const u8 {
        if (std.mem.startsWith(u8, name, "--")) return name;
        if (self.kind.context == .function and std.ascii.eqlIgnoreCase(name, "result")) return "result";
        return null;
    }

    /// Whether `name` (a `customName` result) can be declared here.
    fn customAllowed(self: *const DeclarationBlock, name: []const u8) bool {
        if (self.kind.context == .function and std.mem.eql(u8, name, "result")) return true;
        return custom_properties.isName(name);
    }

    /// The custom property declaration named `name` (case-sensitively).
    pub fn getCustom(self: *const DeclarationBlock, name: []const u8) ?*const Custom {
        const i = self.indexOfCustom(name) orelse return null;
        return &self.entries.items[i].custom;
    }

    pub fn indexOf(self: *const DeclarationBlock, l: Longhand) ?usize {
        for (self.entries.items, 0..) |e, i| switch (e) {
            .typed => |d| if (d.longhand == l) return i,
            .unparsed, .custom => {},
        };
        return null;
    }

    fn indexOfName(self: *const DeclarationBlock, name: []const u8) ?usize {
        for (self.entries.items, 0..) |e, i| switch (e) {
            .typed, .custom => {},
            .unparsed => |u| if (std.mem.eql(u8, u.name, name)) return i,
        };
        return null;
    }

    pub fn get(self: *const DeclarationBlock, l: Longhand) ?*const Declaration {
        const i = self.indexOf(l) orelse return null;
        return &self.entries.items[i].typed;
    }

    /// The number of declarations (CSSOM `length`).
    pub fn length(self: *const DeclarationBlock) usize {
        return self.entries.items.len;
    }

    /// The property name of the declaration at `index` (CSSOM `item()`).
    pub fn item(self: *const DeclarationBlock, index: usize) ?[]const u8 {
        if (index >= self.entries.items.len) return null;
        return self.entries.items[index].name();
    }

    // ------------------------------------------------------------------------
    // CSSOM 6.6.1 algorithms
    // ------------------------------------------------------------------------

    /// getPropertyValue(property), appended to `out`.
    pub fn getPropertyValue(self: *const DeclarationBlock, property_name: []const u8, out: *std.ArrayList(u8)) Allocator.Error!void {
        // 3. A custom property's declaration, by a case-sensitive match
        //    (CSS Variables 1 §4: custom property declarations have the
        //    case-sensitive flag set).
        if (self.customName(property_name)) |key| {
            if (self.getCustom(key)) |c| try c.value.serialize(out, self.allocator);
            return;
        }
        // 1. "If property is not a custom property, follow these substeps:
        //    Let property be property converted to ASCII lowercase."
        const property = properties.lookup(property_name) orelse {
            const i = self.indexOfNameInsensitive(property_name) orelse return;
            try out.appendSlice(self.allocator, self.entries.items[i].unparsed.value);
            return;
        };
        return self.supportedValue(property, out);
    }

    /// `getPropertyValue` of a supported property that its caller knows, from
    /// step 1.2.
    pub fn supportedValue(self: *const DeclarationBlock, property: properties.Property, out: *std.ArrayList(u8)) Allocator.Error!void {
        switch (property) {
            .shorthand => |s| return self.shorthandValue(s, out),
            // 3. "If property is a case-sensitive match for a property name
            //    of a CSS declaration in the declarations, then return the
            //    result of invoking serialize a CSS value of that
            //    declaration." 4. "Return the empty string."
            .longhand => |l| if (self.get(l)) |d| try properties.serializeAssigned(l, d.value, out, self.allocator),
        }
    }

    /// 2. "If property is a shorthand property, then follow these substeps":
    /// each longhand's declaration, or ""; one importance, or "". A function of
    /// its own for the size of its frame, which a longhand's read has no use for.
    fn shorthandValue(self: *const DeclarationBlock, s: properties.Shorthand, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (s == .all) return self.shorthandValueIn(properties.max_assignments, s, out);
        return self.shorthandValueIn(properties.max_non_all_assignments, s, out);
    }

    /// `shorthandValue` with room for `room` longhands. A safe build fills the
    /// room before anything is put in it, which for `all` is 20 KiB: most of what
    /// a read of `margin` cost (GitHub #918).
    noinline fn shorthandValueIn(self: *const DeclarationBlock, comptime room: usize, s: properties.Shorthand, out: *std.ArrayList(u8)) Allocator.Error!void {
        var vs: [room]Assigned = undefined;
        var important: ?bool = null;
        for (s.longhands(), 0..) |l, i| {
            const d = self.get(l) orelse return;
            if (important) |imp| if (imp != d.important) return;
            important = d.important;
            vs[i] = d.value;
        }
        // CSSOM getPropertyValue 1.2.2–1.2.3 / Q200: an entirely
        // pending system-font variant has empty getter readback.
        // Q9 (codex-cssfam): an independently overridden member
        // reaches the existing serializer; cssText is unchanged.
        if (s == .font_variant) {
            const all_system = for (vs[0..s.longhands().len]) |value| {
                if (value != .value or value.value != .font_system) break false;
            } else true;
            if (all_system) return;
        }
        const start = out.items.len;
        if (!try properties.serializeShorthand(s, vs[0..s.longhands().len], .specified, out, self.allocator)) dropping.from(&out, start);
    }

    fn indexOfNameInsensitive(self: *const DeclarationBlock, name: []const u8) ?usize {
        const custom = std.mem.startsWith(u8, name, "--");
        for (self.entries.items, 0..) |e, i| switch (e) {
            .typed, .custom => {},
            .unparsed => |u| {
                if (custom and std.mem.eql(u8, u.name, name)) return i;
                if (!custom and std.ascii.eqlIgnoreCase(u.name, name)) return i;
            },
        };
        return null;
    }

    /// getPropertyPriority(property): whether it is "important".
    pub fn getPropertyPriority(self: *const DeclarationBlock, property_name: []const u8) bool {
        if (self.customName(property_name)) |key| return if (self.getCustom(key)) |c| c.important else false;
        const property = properties.lookup(property_name) orelse {
            const i = self.indexOfNameInsensitive(property_name) orelse return false;
            return self.entries.items[i].important();
        };
        switch (property) {
            .shorthand => |s| {
                for (s.longhands()) |l| {
                    const d = self.get(l) orelse return false;
                    if (!d.important) return false;
                }
                return true;
            },
            .longhand => |l| return if (self.get(l)) |d| d.important else false,
        }
    }

    /// setProperty(property, value, priority), from its step 2 (the
    /// readonly check is the caller's). True when the declarations changed
    /// - the caller then runs "update style attribute for".
    pub fn setProperty(self: *DeclarationBlock, options: properties.ParseOptions, property_name: []const u8, value_text: []const u8, priority: []const u8) Allocator.Error!bool {
        // 3. "If value is the empty string, invoke removeProperty() with
        //    property as argument and return."
        if (value_text.len == 0) {
            var scratch: std.ArrayList(u8) = .empty;
            defer scratch.deinit(self.allocator);
            return self.removeProperty(property_name, &scratch);
        }
        // 4. "If priority is not the empty string and is not an ASCII
        //    case-insensitive match for the string "important", then return."
        if (priority.len != 0 and !std.ascii.eqlIgnoreCase(priority, "important")) return false;
        const important = priority.len != 0;
        // 1. A custom property keeps its case; 5-9 below, for its grammar.
        if (self.customName(property_name)) |key| return self.setCustom(options, key, value_text, important);
        // 2. "If property is not a case-sensitive match for a supported CSS
        //    property, then return." (Parsing keeps an unsupported
        //    declaration for read-back; setProperty, as the spec says, does
        //    not - ruling Q7.)
        const property = properties.lookup(property_name) orelse return false;
        return self.setSupportedProperty(options, property, value_text, important);
    }

    /// `setProperty` of the supported property `property` from its step 5, for
    /// a caller that knows it (the CSS property attributes): `value_text` is
    /// not empty.
    pub fn setSupportedProperty(self: *DeclarationBlock, options: properties.ParseOptions, property: Property, value_text: []const u8, important: bool) Allocator.Error!bool {
        // CSS Mixins 1 §7.2: a function body's descriptors are `result` and
        // custom properties alone (Blink CSSFunctionDescriptors::IsPropertyValid).
        if (self.kind.context == .function) return false;
        if (!self.kind.context.allows(property, important)) return false;
        // 5. "Let component value list be the result of parsing value for
        //    property property. If component value list is null, then return."
        // CSSOM "parse a CSS value": value is the whole input, so its open
        // functions and blocks close at EOF (CSS Syntax 3).
        var eof_options = options;
        eof_options.closes_at_eof = true;
        // 6-9 for a longhand: one declaration, with no list of them.
        if (property == .longhand) {
            const value = try properties.parseLonghandDeclaration(eof_options, property.longhand, value_text) orelse return false;
            return self.setDeclaration(property.longhand, value, important);
        }
        if (!options.leavesToGrammar(value_text)) if (try plain_values.readSet(self.allocator, property.shorthand, value_text)) |set| {
            defer set.release();
            return self.setPlainSet(property.shorthand, &set, important);
        };
        var assignments: std.ArrayList(Assignment) = .empty;
        defer assignments.deinit(self.allocator);
        if (!try properties.parseDeclaration(eof_options, property, value_text, &assignments)) return false;
        var consumed: usize = 0;
        defer for (assignments.items[consumed..]) |a| a.value.release();
        // 6-9: "set the CSS declaration" each longhand.
        var updated = false;
        for (assignments.items) |a| {
            // setDeclaration consumes this reference on success AND error.
            consumed += 1;
            if (try self.setDeclaration(a.longhand, a.value, important)) updated = true;
        }
        return updated;
    }

    /// `setSupportedProperty` of the longhand `l`, whose value was read at one
    /// look (`plain_values.read`): from its step 6. An element's own block,
    /// which allows every property.
    pub fn setPlain(self: *DeclarationBlock, l: Longhand, value: values.Value) Allocator.Error!bool {
        invariant.assert(self.kind.context == .style, @src());
        return self.setDeclaration(l, .{ .value = value }, false);
    }

    /// `setSupportedProperty` of the longhand `l` to `value_text`, with no importance,
    /// when that is read at one look (plain_values `read`, `readBlock`), written over the value
    /// that is there where that can be: whether it changed the block. Null, and nothing
    /// is done, for a text that the grammar is to read. An element's own block.
    pub fn setPlainText(self: *DeclarationBlock, l: Longhand, value_text: []const u8) Allocator.Error!?bool {
        invariant.assert(self.kind.context == .style, @src());
        const found = self.indexOf(l);
        // One word, one number or one colour, as nearly every value is.
        if (plain_values.readHere(l, value_text)) |value| return try self.setFound(found, l, .{ .value = value }, false);
        const was: ?values.Value = if (found) |i| was: {
            // One that is to stand behind another from here on is a new one there.
            if (self.mappingConflictAfter(l, i)) break :was null;
            const declaration = &self.entries.items[i].typed;
            break :was if (!declaration.important and declaration.value == .value) declaration.value.value else null;
        } else null;
        switch (try plain_values.readBlock(self.allocator, l, value_text, was) orelse return null) {
            .new => |value| return try self.setFound(found, l, .{ .value = value }, false),
            .same => return false,
            // Its place in the block is what it was.
            .written => {
                self.contentChanged();
                return true;
            },
        }
    }

    /// `setSupportedProperty` of the shorthand `s`, which this block allows, and
    /// whose longhands' values were read at one look (`plain_values.readSet`): from
    /// its step 6. The set stays the caller's.
    pub fn setPlainSet(self: *DeclarationBlock, s: Shorthand, set: *const plain_values.Set, important: bool) Allocator.Error!bool {
        const longhands = s.longhands();
        if (self.indexOf(longhands[0]) == null) try self.makeRoom(longhands.len);
        var changed = false;
        // Written before, they stand one after another.
        var next: usize = 0;
        for (longhands, 0..) |l, i| {
            const entries = self.entries.items;
            const found = if (next < entries.len and entries[next] == .typed and entries[next].typed.longhand == l) next else self.indexOf(l);
            const value = set.valueAt(l, i);
            if (set.counted != 0) value.retain();
            if (try self.setFound(found, l, .{ .value = value }, important)) changed = true;
            next = if (found) |index| index + 1 else 0;
        }
        return changed;
    }

    /// Typed OM §3: install a complete already-validated native value.
    /// Borrowed assignments are retained before any old declaration can die.
    /// The existing CSSOM mutation algorithm preserves position and observes
    /// logical-group ordering; all allocation precedes the first mutation.
    pub fn setValidatedProperty(self: *DeclarationBlock, property: Property, assignments: []const Assignment) (Allocator.Error || error{Invalid})!bool {
        if (!self.kind.context.allows(property, false)) return error.Invalid;
        const longhands: []const Longhand = switch (property) {
            .longhand => |l| &.{l},
            .shorthand => |s| s.longhands(),
        };
        if (assignments.len != longhands.len or assignments.len > properties.max_assignments) return error.Invalid;
        if (longhands.len > properties.max_non_all_assignments) return self.setValidatedIn(properties.max_assignments, longhands, assignments);
        return self.setValidatedIn(properties.max_non_all_assignments, longhands, assignments);
    }

    /// `setValidatedProperty` with room for `room` longhands (`shorthandValueIn`).
    noinline fn setValidatedIn(self: *DeclarationBlock, comptime room: usize, longhands: []const Longhand, assignments: []const Assignment) (Allocator.Error || error{Invalid})!bool {
        var copy: [room]Assignment = undefined;
        for (longhands, 0..) |l, i| {
            var found = false;
            for (assignments) |assignment| if (assignment.longhand == l) {
                if (found) return error.Invalid;
                copy[i] = assignment;
                found = true;
            };
            if (!found) return error.Invalid;
        }
        try self.makeRoom(assignments.len);
        for (copy[0..assignments.len]) |assignment| assignment.value.retain();
        var changed = false;
        for (copy[0..assignments.len]) |assignment| {
            // Capacity was reserved for every append, including replacements
            // moved by a logical mapping conflict. No failure remains here.
            if (self.setDeclaration(assignment.longhand, assignment.value, false) catch |err| invariant.unexpected(err, @src())) changed = true;
        }
        return changed;
    }

    /// Typed OM's custom-property form; a borrowed, parsed Specified value.
    /// Q57 keeps CSS declaration tokenization separate from string names.
    pub fn setValidatedCustom(self: *DeclarationBlock, name: []const u8, value: custom_properties.Specified) (Allocator.Error || error{Invalid})!bool {
        if (!custom_properties.isName(name) or self.kind.context == .position_try) return error.Invalid;
        if (self.indexOfCustom(name)) |i| {
            const existing = &self.entries.items[i].custom;
            if (!existing.important and existing.value.eql(value)) return false;
            self.contentChanged();
            value.retain();
            existing.value.release();
            existing.value = value;
            existing.important = false;
            return true;
        }
        const name_text = try custom_properties.Text.create(self.allocator, name);
        errdefer name_text.release();
        try self.makeRoom(1);
        self.contentChanged();
        value.retain();
        self.entries.appendAssumeCapacity(.{ .custom = .{ .name = name_text, .value = value, .important = false } });
        self.custom_count += 1;
        return true;
    }

    /// CSSOM "set a CSS declaration": the value consumed (released when not
    /// kept). True when the block changed.
    fn setDeclaration(self: *DeclarationBlock, l: Longhand, value: Assigned, important: bool) Allocator.Error!bool {
        return self.setFound(self.indexOf(l), l, value, important);
    }

    /// `setDeclaration` of `l`, whose declaration is at `found`, null for none.
    inline fn setFound(self: *DeclarationBlock, found: ?usize, l: Longhand, value: Assigned, important: bool) Allocator.Error!bool {
        // CSSOM "set a CSS declaration" steps 1-2.
        if (found) |i| {
            // "If property is in a logical property group and there is a
            // declaration after it in declarations whose property is in the
            // same group but uses a different mapping logic, needs append is
            // true" - remove it and append.
            const needs_append = self.mappingConflictAfter(l, i);
            const existing = &self.entries.items[i].typed;
            if (!needs_append) {
                if (existing.important == important and assignedEql(&existing.value, &value)) {
                    value.release();
                    return false;
                }
                self.contentChanged();
                existing.value.release();
                existing.value = value;
                existing.important = important;
                return true;
            }
            self.contentChanged();
            var old = self.entries.orderedRemove(i);
            self.freeEntry(&old);
        }
        errdefer value.release();
        try self.appendTyped(l, value, important);
        self.contentChanged();
        return true;
    }

    inline fn mappingConflictAfter(self: *const DeclarationBlock, l: Longhand, index: usize) bool {
        // Every mapping is the same, `l`'s among them, while no entry is of a logical one.
        return self.kind.logical and self.conflictAfter(l, index);
    }

    noinline fn conflictAfter(self: *const DeclarationBlock, l: Longhand, index: usize) bool {
        const after = self.entries.items[index + 1 ..];
        if (after.len == 0) return false;
        const group = logical_groups[@backingInt(l)] orelse return false;
        const logical = l.logical() != null;
        for (after) |e| switch (e) {
            .typed => |d| {
                const g = logical_groups[@backingInt(d.longhand)] orelse continue;
                if (g == group and (d.longhand.logical() != null) != logical) return true;
            },
            .unparsed, .custom => {},
        };
        return false;
    }

    /// removeProperty(property), from step 2: the old value appended to
    /// `out`. True when a declaration was removed.
    pub fn removeProperty(self: *DeclarationBlock, property_name: []const u8, out: *std.ArrayList(u8)) Allocator.Error!bool {
        // 3. "Let value be the return value of invoking getPropertyValue()
        //    with property as argument."
        const start = out.items.len;
        try self.getPropertyValue(property_name, out);
        // 4-5. Remove the longhands (or the property).
        var removed = false;
        if (self.customName(property_name)) |key| {
            if (self.indexOfCustom(key)) |i| {
                self.contentChanged();
                var old = self.entries.orderedRemove(i);
                self.freeEntry(&old);
                removed = true;
            }
            return removed;
        }
        const property = properties.lookup(property_name) orelse {
            if (self.indexOfNameInsensitive(property_name)) |i| {
                self.contentChanged();
                var old = self.entries.orderedRemove(i);
                self.freeEntry(&old);
                removed = true;
            }
            return removed;
        };
        // A shorthand whose value is a pending substitution returns "" -
        // integrator probe 1026a: Chrome and Safari return "" for
        // removeProperty('border') after `border: var(--x)`; Firefox
        // returns "var(--x)", CSSOM's step 3. No newer spec: golden rule 2,
        // the majority. The value read above and the longhands removed
        // below are as CSSOM says.
        if (property == .shorthand and self.holdsPendingShorthand(property.shorthand)) dropping.from(&out, start);
        return self.removeSupportedProperty(property);
    }

    /// `removeProperty` of a supported property, for a caller that returns no
    /// old value: a CSS property attribute set to "".
    pub fn removeSupportedProperty(self: *DeclarationBlock, property: Property) bool {
        const longhands: []const Longhand = switch (property) {
            .shorthand => |s| s.longhands(),
            .longhand => |l| &.{l},
        };
        var removed = false;
        for (longhands) |l| {
            if (self.indexOf(l)) |i| {
                self.contentChanged();
                var old = self.entries.orderedRemove(i);
                self.freeEntry(&old);
                removed = true;
            }
        }
        return removed;
    }

    /// Whether a longhand of `s` holds the pending-substitution value of
    /// a declaration of `s` itself (`border: var(--x)`).
    fn holdsPendingShorthand(self: *const DeclarationBlock, s: properties.Shorthand) bool {
        for (s.longhands()) |l| {
            const i = self.indexOf(l) orelse continue;
            const d = self.entries.items[i].typed;
            if (d.value != .value or d.value.value != .pending) continue;
            const owner = d.value.value.pending.property orelse continue;
            if (owner == .shorthand and owner.shorthand == s) return true;
        }
        return false;
    }

    /// The cssText setter's steps after the readonly check: "Empty the
    /// declarations. Parse the given value and, if the return value is not
    /// the empty list, insert the items in the list into the declarations,
    /// in specified order."
    pub fn setCssText(self: *DeclarationBlock, options: properties.ParseOptions, text: []const u8) Allocator.Error!void {
        // One with nothing in it has nothing to lose, and may have the place
        // of its first declaration beside it (`initIn`).
        if (self.entries.items.len == 0) return self.declare(options, text);
        var parsed = try parseInContext(options, text, self.kind.context);
        // clear() resets the content hash.
        self.clear();
        self.freeEntries();
        self.entries = parsed.entries;
        self.custom_count = parsed.custom_count;
        self.kind.animated = parsed.kind.animated;
        self.kind.logical = parsed.kind.logical;
        parsed.entries = .empty;
        parsed.custom_count = 0;
    }

    /// CSSOM "serialize a CSS declaration block" (the cssText getter),
    /// appended to `out`.
    pub fn serialize(self: *const DeclarationBlock, out: *std.ArrayList(u8)) Allocator.Error!void {
        return self.serializeBy(.each_once, out);
    }

    /// `serialize` with nothing remembered from one declaration to the next, as the standard says the steps: what a test holds `serialize` against.
    pub fn serializeStepByStep(self: *const DeclarationBlock, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (!builtin.is_test) @compileError("serializeStepByStep is for tests");
        return self.serializeBy(.again, out);
    }

    fn serializeBy(self: *const DeclarationBlock, comptime shorthands: enum { each_once, again }, out: *std.ArrayList(u8)) Allocator.Error!void {
        const allocator = self.allocator;
        const count = self.entries.items.len;
        // "Let already serialized be an empty array."
        var few: [32]bool = undefined;
        const done = if (count <= few.len) few[0..count] else try allocator.alloc(bool, count);
        defer if (count > few.len) allocator.free(done);
        @memset(done, false);
        // A shorthand that cannot be written for one of its longhands cannot be for the next: the declarations are the same, and what is serialized stays so. And
        // a block of many, which `all` and one more property make, says where each longhand is once: each of several hundred asked for `all` again, and that
        // for the place of each of them from the first declaration on (GitHub #2630).
        var refused: std.EnumSet(Shorthand) = .empty;
        var room: Places = undefined;
        const places: ?*const Places = if (shorthands == .each_once and count > few.len) self.placesIn(&room) else null;
        var first = true;
        for (self.entries.items, 0..) |*e, index| {
            if (done[index]) continue;
            switch (e.*) {
                .unparsed => |u| {
                    const value = try beginDeclaration(.raw, out, allocator, &first, u.name);
                    try out.appendSlice(allocator, u.value);
                    try endDeclaration(out, allocator, value, u.important);
                    done[index] = true;
                },
                .custom => |c| {
                    // CSSOM block serialization step4.4 / identifier serialization;
                    // Variables1 §4.1 preserves name code points, including case.
                    // variable-names.html requires cssText to round-trip escaped
                    // names; indexed/name getters keep the decoded name unchanged.
                    const value = try beginDeclaration(.identifier, out, allocator, &first, c.name.bytes);
                    try c.value.serialize(out, allocator);
                    try endDeclaration(out, allocator, value, c.important);
                    done[index] = true;
                },
                .typed => |d| {
                    // "If property maps to one or more shorthand properties,
                    // let shorthands be an array of those shorthand
                    // properties, in preferred order."
                    // Q16: this alias alone keeps its declaring name in
                    // pending cssText, while item() stays canonical.
                    if (d.longhand == .perspective and d.value == .value and d.value.value == .pending) {
                        if (d.value.value.pending.property) |declared| {
                            if (declared == .shorthand and declared.shorthand == ._webkit_perspective and
                                try self.serializeAsShorthand(._webkit_perspective, places, done, out, &first)) continue;
                        }
                    }
                    var wrote_shorthand = false;
                    for (shorthands_of[@backingInt(d.longhand)]) |s| {
                        // `all` needs every one of its longhands in the
                        // block: a shorter block skips its long scan.
                        if (s == .all and count < all_longhand_count) continue;
                        if (shorthands == .each_once and refused.contains(s)) continue;
                        if (try self.serializeAsShorthand(s, places, done, out, &first)) {
                            wrote_shorthand = true;
                            break;
                        }
                        refused.insert(s);
                    }
                    if (wrote_shorthand) continue;
                    const value = try beginDeclaration(.raw, out, allocator, &first, d.longhand.name());
                    try properties.serializeAssigned(d.longhand, d.value, out, allocator);
                    try endDeclaration(out, allocator, value, d.important);
                    done[index] = true;
                },
            }
        }
    }

    /// The shorthand steps of "serialize a CSS declaration block": every
    /// longhand of `s` present and not yet serialized, with one importance
    /// and either all or none CSS-wide keywords; then "shorthand: value".
    fn serializeAsShorthand(self: *const DeclarationBlock, s: Shorthand, places: ?*const Places, done: []bool, out: *std.ArrayList(u8), first: *bool) Allocator.Error!bool {
        // Most blocks miss a longhand of it, and need none of the room.
        for (s.longhands()) |l| if (self.placeBy(places, l) == null) return false;
        if (s == .all) return self.writeAsShorthand(properties.max_assignments, s, places, done, out, first);
        return self.writeAsShorthand(properties.max_non_all_assignments, s, places, done, out, first);
    }

    /// Where each longhand is among a block's declarations, or `nowhere`.
    const Places = [Longhand.count]u32;
    const nowhere = std.math.maxInt(u32);

    fn placesIn(self: *const DeclarationBlock, room: *Places) *const Places {
        @memset(room, nowhere);
        var i = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.entries.items[i]) {
                .typed => |*d| room[@backingInt(d.longhand)] = @intCast(i),
                .unparsed, .custom => {},
            }
        }
        return room;
    }

    /// `indexOf`, by `places` where they were written down.
    fn placeBy(self: *const DeclarationBlock, places: ?*const Places, l: Longhand) callconv(hot) ?usize {
        const known = places orelse return self.indexOf(l);
        const at = known[@backingInt(l)];
        return if (at == nowhere) null else at;
    }

    /// `serializeAsShorthand` with room for `room` longhands (`shorthandValueIn`).
    noinline fn writeAsShorthand(self: *const DeclarationBlock, comptime room: usize, s: Shorthand, places: ?*const Places, done: []bool, out: *std.ArrayList(u8), first: *bool) Allocator.Error!bool {
        const ls = s.longhands();
        var vs: [room]Assigned = undefined;
        var indices: [room]usize = undefined;
        var important: ?bool = null;
        for (ls, 0..) |l, k| {
            const i = self.placeBy(places, l) orelse return false;
            if (done[i]) return false;
            const d = self.entries.items[i].typed;
            if (important) |imp| if (imp != d.important) return false;
            important = d.important;
            vs[k] = d.value;
            indices[k] = i;
        }
        // Written after its name, and taken back when it is none.
        const start = out.items.len;
        const was_first = first.*;
        const value = try beginDeclaration(.raw, out, self.allocator, first, s.name());
        if (!try properties.serializeShorthand(s, vs[0..ls.len], .specified, out, self.allocator) or out.items.len == value) {
            dropping.from(&out, start);
            first.* = was_first;
            return false;
        }
        try endDeclaration(out, self.allocator, value, important.?);
        for (indices[0..ls.len]) |i| done[i] = true;
        return true;
    }

    /// The declarations the cascade reads: the typed ones.
    pub fn typed(self: *const DeclarationBlock) TypedIterator {
        invariant.assert(!self.kind.unread, @src());
        return .{ .entries = self.entries.items };
    }

    /// The custom property declarations, in order.
    pub fn customs(self: *const DeclarationBlock) CustomIterator {
        invariant.assert(!self.kind.unread, @src());
        return .{ .entries = if (self.custom_count == 0) &.{} else self.entries.items };
    }

    // ------------------------------------------------------------------------
    // Content identity: the matched-properties cache keys and compares an
    // element's own blocks (its style attribute's, its presentational
    // hints') by content, as Blink does its inline style (lane style1 b5;
    // tmp/redesign/style-memory-design.md 3.6).
    // ------------------------------------------------------------------------

    /// The entries changed: the cached content hash is stale.
    fn contentChanged(self: *DeclarationBlock) void {
        self.content_hash = .{ 0, 0, 0 };
    }

    /// A 24-bit hash of what the cascade reads in this block, computed on
    /// first use and cached until a writer changes the entries (Blink
    /// CSSPropertyValueSet::GetHash / ComputeHash: each property's id,
    /// importance and CSSValue::Hash). Equal content - `interchangeable`
    /// blocks - hashes equal in the common case; a collision or an unequal
    /// hash costs the matched-properties cache a compare or a miss, never a
    /// value, because it compares content. Never 0. Takes a const block:
    /// the cache is not part of its value (Blink's `mutable hash_`).
    pub fn contentHash(self: *const DeclarationBlock) u32 {
        const cached = std.mem.readInt(u24, &self.content_hash, .little);
        if (cached != 0) {
            // Debug builds: a writer that changed the entries without
            // resetting the hash is a bug (content_writers).
            if (comptime builtin.mode == .debug) {
                if (self.computeContentHash()) |fresh| if (fresh != cached)
                    std.debug.panic("declaration block content hash stale: cached {x}, now {x}", .{ cached, fresh });
            }
            return cached;
        }
        const fresh = self.computeContentHash() orelse return @truncate(@intFromPtr(self) | 1);
        std.mem.writeInt(u24, &@constCast(self).content_hash, fresh, .little);
        return fresh;
    }

    /// Null when out of memory (serializing a value): not cached then.
    fn computeContentHash(self: *const DeclarationBlock) ?u24 {
        // Serializing a value allocates; the hash is computed once per change.
        const scratch = self.allocator;
        var h = std.hash.Wyhash.init(0x6f776e);
        hashScalar(&h, @backingInt(self.kind.context));
        for (self.entries.items) |*e| switch (e.*) {
            // Kept for read-back only: the cascade never reads it.
            .unparsed => {},
            .typed => |d| {
                hashScalar(&h, @backingInt(d.longhand));
                hashScalar(&h, @intFromBool(d.important));
                switch (d.value) {
                    .css_wide => |k| hashScalar(&h, @backingInt(k)),
                    .value => |v| hashValue(&h, d.longhand, v, scratch) catch return null,
                }
            },
            .custom => |c| {
                h.update(c.name.bytes);
                hashScalar(&h, @as(u64, @intFromBool(c.important)) | 2);
                switch (c.value) {
                    .css_wide => |k| hashScalar(&h, @backingInt(k)),
                    .text => |t| h.update(t.bytes),
                    .pending => |p| h.update(p.text),
                }
            },
        };
        const full = h.final();
        const folded: u24 = @truncate(full ^ (full >> 24) ^ (full >> 48));
        return if (folded == 0) 1 else folded;
    }

    /// Whether the cascade computes the same from `a` as from `b` in every
    /// place - element-attached or not - so a style computed with one may
    /// stand for one computed with the other (Blink CachedMatchedProperties::
    /// CorrespondsTo: CSSPropertyValueSet::Equals, value and importance per
    /// property). Compared: the context; the entries the cascade reads, in
    /// order (an unsupported declaration kept for read-back is not one):
    /// a typed declaration's longhand, importance and value, a custom one's
    /// name, importance and value.
    ///
    /// A value: `identical`, else computed_style.interchangeable's rule
    /// (Value.eql AND Value.resourcesEql: each url()'s resolved URL, flags
    /// and source - base URL, referrer, referrer policy, origin-clean). What
    /// that rule cannot see in a DECLARED value (audit, lane style1 b5):
    /// a pending-substitution value (var(), env(), attr(), random-item())
    /// keeps its url()s and their base unresolved - Pending.eql compares its
    /// text and property only and resourceUrls() is empty for it - so its
    /// provenance is compared field by field (`samePending`): its source
    /// (the base its substituted url()s resolve against, the referrer and
    /// its policy, origin-clean), the quirks and SVG-presentation modes it
    /// re-parses in, its captured url()s, its namespace map (attr()), its
    /// resolver flag. A custom property's text (Text.eql: bytes and taint)
    /// resolves nothing itself. Every other declared payload is a computed
    /// one's type, audited by b4 (computed_style.interchangeable).
    pub fn interchangeable(a: *const DeclarationBlock, b: *const DeclarationBlock) bool {
        if (a == b) return true;
        if (a.kind.context != b.kind.context) return false;
        var i: usize = 0;
        var j: usize = 0;
        while (true) {
            while (i < a.entries.items.len and a.entries.items[i] == .unparsed) i += 1;
            while (j < b.entries.items.len and b.entries.items[j] == .unparsed) j += 1;
            if (i == a.entries.items.len or j == b.entries.items.len) return i == a.entries.items.len and j == b.entries.items.len;
            const x = &a.entries.items[i];
            const y = &b.entries.items[j];
            switch (x.*) {
                .typed => |d| {
                    if (y.* != .typed) return false;
                    const e = y.typed;
                    if (d.longhand != e.longhand or d.important != e.important or !sameAssigned(d.value, e.value)) return false;
                },
                .custom => |c| {
                    if (y.* != .custom) return false;
                    const k = y.custom;
                    if (c.important != k.important or !std.mem.eql(u8, c.name.bytes, k.name.bytes) or !sameSpecified(c.value, k.value)) return false;
                },
                .unparsed => invariant.fail(@src(), "unparsed entries were skipped above"),
            }
            i += 1;
            j += 1;
        }
    }

    /// A copy of the entries the cascade reads, sharing their values (each
    /// retained): what a matched-properties cache entry keeps of an
    /// element's own block, so the owner's later writes to its block leave
    /// the entry as it was. `allocator` owns the copy (deinit releases it).
    pub fn snapshot(self: *const DeclarationBlock, allocator: Allocator) Allocator.Error!DeclarationBlock {
        var copy = DeclarationBlock.init(allocator);
        copy.kind = .{ .context = self.kind.context, .animated = self.kind.animated, .logical = self.kind.logical };
        copy.content_hash = self.content_hash;
        try copy.entries.ensureTotalCapacity(allocator, self.entries.items.len);
        for (self.entries.items) |e| switch (e) {
            .unparsed => {},
            .typed => |d| {
                d.value.retain();
                copy.entries.appendAssumeCapacity(e);
            },
            .custom => |c| {
                c.name.retain();
                c.value.retain();
                copy.entries.appendAssumeCapacity(e);
                copy.custom_count += 1;
            },
        };
        return copy;
    }

    pub const CustomIterator = struct {
        entries: []const Entry,
        index: usize = 0,

        pub fn next(self: *CustomIterator) ?*const Custom {
            while (self.index < self.entries.len) {
                const e = &self.entries[self.index];
                self.index += 1;
                switch (e.*) {
                    .custom => |*c| return c,
                    .typed, .unparsed => {},
                }
            }
            return null;
        }
    };

    pub const TypedIterator = struct {
        entries: []const Entry,
        index: usize = 0,

        pub fn next(self: *TypedIterator) ?*const Declaration {
            while (self.index < self.entries.len) {
                const e = &self.entries[self.index];
                self.index += 1;
                switch (e.*) {
                    .typed => |*d| return d,
                    .unparsed, .custom => {},
                }
            }
            return null;
        }
    };
};

/// "Serialize a CSS declaration", "property: value[ !important];", joined to
/// the one before by a space: up to its value, which the caller appends to
/// `out`, in place, and `endDeclaration` ends. Where the value starts.
fn beginDeclaration(comptime name_encoding: enum { raw, identifier }, out: *std.ArrayList(u8), allocator: Allocator, first: *bool, name: []const u8) Allocator.Error!usize {
    // The longest of most: a name, a short value, " !important;".
    try out.ensureUnusedCapacity(allocator, name.len + 32);
    if (!first.*) out.appendAssumeCapacity(' ');
    first.* = false;
    if (name_encoding == .identifier) {
        try @import("serialize.zig").appendIdentifier(out, allocator, name);
        try out.appendSlice(allocator, ": ");
    } else {
        out.appendSliceAssumeCapacity(name);
        out.appendSliceAssumeCapacity(": ");
    }
    return out.items.len;
}

fn endDeclaration(out: *std.ArrayList(u8), allocator: Allocator, value: usize, important: bool) Allocator.Error!void {
    // CSSOM "serialize a CSS declaration", step 4: omit whitespace-only values.
    if (std.mem.trim(u8, out.items[value..], " \t\n\r\x0c").len == 0) dropping.from(&out, value);
    if (important) try out.appendSlice(allocator, " !important");
    try out.append(allocator, ';');
}

/// The names the CSS specifications define for declarations - properties
/// and at-rule descriptors (a @font-face rule's block keeps `src` and
/// `font-display` for read-back) - webref's CSS data, vendored and dated in
/// spec_declaration_names.txt, one a line in the order of their bytes behind
/// the lines that begin with "#". A declaration Crane does not support must
/// name one to be kept for read-back.
///
/// It is read as it is: a table of it took the compiler three seconds for each
/// program, and fifteen kilobytes of every process (GitHub #2611).
const spec_declaration_names = @embedFile("spec_declaration_names.txt");

/// None of them is longer.
const spec_name_length = 64;

/// Whether `name`, ASCII case-insensitively, is a property or descriptor
/// some CSS specification defines (`spec_declaration_names`).
fn isSpecDeclarationName(name: []const u8) bool {
    var buffer: [spec_name_length]u8 = undefined;
    if (name.len == 0 or name.len > buffer.len or name[0] == '#') return false;
    const wanted = std.ascii.lowerString(&buffer, name);
    // Where the lines begin that it may be among. ("#" is before every name.)
    var from: usize = 0;
    var to: usize = spec_declaration_names.len;
    while (from < to) {
        const middle = from + (to - from) / 2;
        const line = if (std.mem.lastIndexOfScalar(u8, spec_declaration_names[from..middle], '\n')) |before| from + before + 1 else from;
        const end = std.mem.indexOfScalarPos(u8, spec_declaration_names, middle, '\n') orelse spec_declaration_names.len;
        switch (std.mem.order(u8, spec_declaration_names[line..end], wanted)) {
            .eq => return true,
            .lt => from = end + 1,
            .gt => to = line,
        }
    }
    return false;
}

const all_longhand_count = Shorthand.all.longhands().len;

/// CSSOM "preferred order" steps 1, 3-5: more longhands first, then
/// unprefixed names, -webkit- names, other prefixed names, and name order.
/// `all` is one of them, first by its count: a block holding every longhand
/// of it with one CSS-wide keyword writes `all: <keyword>` (Chrome 157,
/// Firefox 160 and Safari 27.2, wpt.fyi 2358bd4835:
/// css/cssom/cssstyledeclaration-csstext-all-shorthand.html).
const preferred_shorthands = blk: {
    @setEvalBranchQuota(100_000);
    // Zig 0.17: @typeInfo is struct-of-arrays; rebuild the old field list.
    const fields = zig017_fields: {
        const zig017_info = @typeInfo(Shorthand).@"enum";
        var zig017_out: [zig017_info.field_names.len]struct { name: [:0]const u8, value: comptime_int } = undefined;
        for (zig017_info.field_names, zig017_info.field_values, 0..) |zig017_n, zig017_v, zig017_i| zig017_out[zig017_i] = .{ .name = zig017_n, .value = zig017_v };
        break :zig017_fields zig017_out;
    };
    var out: [fields.len]Shorthand = undefined;
    var n: usize = 0;
    for (fields) |f| {
        const s: Shorthand = @fromBackingInt(@intCast(f.value));
        // Legacy one-member aliases are emitted with their canonical longhand.
        // color-adjust (Color Adjustment 1 §3.1) is one too: cssText keeps
        // print-color-adjust, as Firefox and Safari serialize it.
        if (s == ._webkit_text_orientation or s == ._webkit_transform or s == ._webkit_perspective or s == .color_adjust or s.isLegacyShorthand()) continue;
        out[n] = s;
        n += 1;
    }
    // Insertion sort, comptime.
    for (1..n) |i| {
        var j = i;
        while (j > 0) : (j -= 1) {
            const a = out[j - 1];
            const b = out[j];
            const before = order: {
                const a_count = a.longhands().len;
                const b_count = b.longhands().len;
                if (a_count != b_count) break :order a_count > b_count;
                const a_name = a.name();
                const b_name = b.name();
                const a_prefix: u2 = if (std.mem.startsWith(u8, a_name, "-webkit-")) 1 else if (std.mem.startsWith(u8, a_name, "-")) 2 else 0;
                const b_prefix: u2 = if (std.mem.startsWith(u8, b_name, "-webkit-")) 1 else if (std.mem.startsWith(u8, b_name, "-")) 2 else 0;
                break :order a_prefix < b_prefix or (a_prefix == b_prefix and std.mem.lessThan(u8, a_name, b_name));
            };
            if (before) break;
            out[j - 1] = b;
            out[j] = a;
        }
    }
    break :blk out[0..n].*;
};

/// The `preferred_shorthands` that have each longhand, in that order: what is
/// asked of every declaration a block's serialization writes.
const shorthands_of: [Longhand.count][]const Shorthand = blk: {
    @setEvalBranchQuota(100_000);
    var lists: [Longhand.count][]const Shorthand = @splat(&.{});
    for (preferred_shorthands) |s| for (s.longhands()) |l| {
        lists[@backingInt(l)] = lists[@backingInt(l)] ++ .{s};
    };
    break :blk lists;
};

/// Each longhand's logical property group, asked at every change of a
/// declaration that is there.
const logical_groups: [Longhand.count]?properties.Logical.Group = blk: {
    @setEvalBranchQuota(100_000);
    var groups: [Longhand.count]?properties.Logical.Group = undefined;
    for (&groups, 0..) |*group, i| group.* = logicalGroup(@fromBackingInt(@intCast(i)));
    break :blk groups;
};

/// Whether each longhand is one of a flow-relative mapping (`DeclarationBlock.Kind.logical`).
const logical_longhands: [Longhand.count]bool = blk: {
    @setEvalBranchQuota(100_000);
    var out: [Longhand.count]bool = undefined;
    for (&out, 0..) |*logical, i| logical.* = @as(Longhand, @fromBackingInt(@intCast(i))).logical() != null;
    break :blk out;
};

fn logicalGroup(comptime l: Longhand) ?properties.Logical.Group {
    if (l.logical()) |lg| return lg.group;
    switch (l) {
        .width, .height => return .size,
        .min_width, .min_height => return .min_size,
        .max_width, .max_height => return .max_size,
        .overflow_x, .overflow_y => return .overflow,
        .overscroll_behavior_x, .overscroll_behavior_y => return .overscroll,
        .contain_intrinsic_width, .contain_intrinsic_height => return .contain_intrinsic,
        .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape => return .corner_shape,
        .border_top_left_radius, .border_top_right_radius, .border_bottom_right_radius, .border_bottom_left_radius => return .border_radius,
        else => {},
    }
    const sides = [_]PhysicalSides{
        .{ .group = .margin, .ls = .{ .margin_top, .margin_right, .margin_bottom, .margin_left } },
        .{ .group = .padding, .ls = .{ .padding_top, .padding_right, .padding_bottom, .padding_left } },
        .{ .group = .inset, .ls = .{ .top, .right, .bottom, .left } },
        .{ .group = .border_width, .ls = .{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width } },
        .{ .group = .border_style, .ls = .{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style } },
        .{ .group = .border_color, .ls = .{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color } },
        .{ .group = .scroll_margin, .ls = .{ .scroll_margin_top, .scroll_margin_right, .scroll_margin_bottom, .scroll_margin_left } },
        .{ .group = .scroll_padding, .ls = .{ .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom, .scroll_padding_left } },
    };
    for (sides) |g| for (g.ls) |x| if (x == l) return g.group;
    return null;
}

const PhysicalSides = struct { group: properties.Logical.Group, ls: [4]Longhand };

comptime {
    // content_writers is the reviewed list of every pub method that takes
    // a mutable block (DeclarationBlock.content_hash).
    @setEvalBranchQuota(20_000);
    for (@typeInfo(DeclarationBlock).@"struct".decl_names) |name| {
        const info = @typeInfo(@TypeOf(@field(DeclarationBlock, name)));
        if (info != .@"fn" or info.@"fn".param_types.len == 0) continue;
        if (info.@"fn".param_types[0] != *DeclarationBlock) continue;
        const listed = for (DeclarationBlock.content_writers) |w| {
            if (std.mem.eql(u8, w, name)) break true;
        } else false;
        if (!listed) @compileError("DeclarationBlock." ++ name ++ " takes a mutable block: make it reset the content hash (contentChanged) and list it in content_writers");
    }
}

fn hashScalar(h: *std.hash.Wyhash, x: u64) void {
    h.update(std.mem.asBytes(&x));
}

/// A declared value into the content hash: a payload that holds no
/// reference by its bits (so `identical` values hash equal), a
/// pending-substitution value by its text and property (Pending.eql's
/// fields), any other by its CSSOM serialization, so equal values parsed
/// apart share a key (Blink's CSSValue::Hash hashes what it can by content
/// and the rest by pointer).
fn hashValue(h: *std.hash.Wyhash, l: Longhand, v: values.Value, scratch: Allocator) Allocator.Error!void {
    hashScalar(h, @backingInt(std.meta.activeTag(v)));
    switch (v) {
        .pending => |p| {
            h.update(p.text);
            if (p.property) |property| switch (property) {
                .longhand => |x| hashScalar(h, @backingInt(x)),
                .shorthand => |x| hashScalar(h, @as(u64, @backingInt(x)) | 1 << 32),
            };
        },
        inline else => |payload| {
            if (comptime !computed_style.mayHoldReference(@TypeOf(payload))) {
                hashPlain(@TypeOf(payload), h, payload);
            } else {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(scratch);
                try properties.serializeAssigned(l, .{ .value = v }, &out, scratch);
                h.update(out.items);
            }
        },
    }
}

/// The bits of a payload that holds no reference, as computed_style.identical
/// compares them.
fn hashPlain(comptime T: type, h: *std.hash.Wyhash, x: T) void {
    switch (@typeInfo(T)) {
        .float => hashScalar(h, @as(u64, @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(x)))),
        .bool => hashScalar(h, @intFromBool(x)),
        .int => hashInt(T, h, x),
        .@"enum" => |e| hashInt(e.tag_type, h, @backingInt(x)),
        .void => {},
        .optional => |o| if (x) |y| {
            hashScalar(h, 1);
            hashPlain(o.child, h, y);
        } else hashScalar(h, 0),
        .array => |a| for (x) |y| hashPlain(a.child, h, y),
        .@"struct" => |s| if (s.layout == .@"packed") {
            hashPlain(s.backing_integer.?, h, @bitCast(x));
        } else inline for (s.field_names, s.field_types) |f_name, f_type| hashPlain(f_type, h, @field(x, f_name)),
        .@"union" => switch (x) {
            inline else => |y, tag| {
                hashScalar(h, @backingInt(tag));
                hashPlain(@TypeOf(y), h, y);
            },
        },
        else => @compileError("no plain hash for " ++ @typeName(T)),
    }
}

fn hashInt(comptime T: type, h: *std.hash.Wyhash, x: T) void {
    if (comptime @bitSizeOf(T) <= 64) {
        hashScalar(h, @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(x)));
    } else h.update(std.mem.asBytes(&x));
}

fn sameAssigned(a: Assigned, b: Assigned) bool {
    return switch (a) {
        .css_wide => |k| b == .css_wide and b.css_wide == k,
        .value => |v| b == .value and sameValue(v, b.value),
    };
}

fn sameValue(a: values.Value, b: values.Value) bool {
    if (computed_style.identical(a, b)) return true;
    if (a == .pending) return b == .pending and samePending(a.pending, b.pending);
    return computed_style.interchangeable(values.Value, a, b);
}

fn sameSpecified(a: custom_properties.Specified, b: custom_properties.Specified) bool {
    return switch (a) {
        .css_wide => |k| b == .css_wide and b.css_wide == k,
        .text => |t| b == .text and t.eql(b.text),
        .pending => |p| b == .pending and samePending(p, b.pending),
    };
}

/// Two pending-substitution values the cascade substitutes alike: equal
/// (text and property) and of the same provenance, field by field (the
/// audit at DeclarationBlock.interchangeable).
fn samePending(a: *const pending_values.Pending, b: *const pending_values.Pending) bool {
    if (a == b) return true;
    if (!a.eql(b)) return false;
    if (a.quirks != b.quirks or a.svg_presentation != b.svg_presentation or a.had_resolver != b.had_resolver) return false;
    if ((a.namespaces == null) != (b.namespaces == null)) return false;
    if (a.namespaces) |n| if (n != b.namespaces.?) return false;
    // A UA declaration's -internal-auto-base(): never an element's own.
    if (a.auto_base != null or b.auto_base != null) return false;
    if (a.urls.len != b.urls.len) return false;
    for (a.urls, b.urls) |x, y| {
        if (!std.mem.eql(u8, x.raw, y.raw) or (x.resolved == null) != (y.resolved == null)) return false;
        if (x.resolved) |r| if (!std.mem.eql(u8, r, y.resolved.?)) return false;
    }
    const s = a.source orelse return b.source == null;
    const t = b.source orelse return false;
    if (s == t) return true;
    if (s.origin_clean != t.origin_clean or !std.mem.eql(u8, s.base_url, t.base_url) or
        !std.mem.eql(u8, s.referrer_policy, t.referrer_policy)) return false;
    if ((s.referrer == null) != (t.referrer == null)) return false;
    if (s.referrer) |r| if (!std.mem.eql(u8, r, t.referrer.?)) return false;
    return true;
}

inline fn assignedEql(a: *const Assigned, b: *const Assigned) bool {
    if (a.* != .value or b.* != .value) return a.* == .css_wide and b.* == .css_wide and a.css_wide == b.css_wide;
    // Nearly every one that is written is a word, a length or a number.
    return switch (a.value) {
        .keyword => |k| b.value == .keyword and k == b.value.keyword,
        .length => |l| b.value == .length and l.value == b.value.length.value and l.unit == b.value.length.unit,
        .number => |n| b.value == .number and n == b.value.number,
        else => a.value.eql(b.value) and (a.value.holdsNothing() or a.value.resourcesEql(b.value)),
    };
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn testOptions() properties.ParseOptions {
    return .{ .allocator = testing.allocator };
}

fn expectCssText(block: *const DeclarationBlock, expected: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try block.serialize(&out);
    try testing.expectEqualStrings(expected, out.items);
}

fn expectValue(block: *const DeclarationBlock, property: []const u8, expected: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try block.getPropertyValue(property, &out);
    try testing.expectEqualStrings(expected, out.items);
}

test "a value is written over where it stands, unless somebody else has it or it has another form" {
    for ([_]struct { Longhand, []const u8, [3][]const u8, []const u8 }{
        .{ .transform, "transform", .{ "translate(1px, 2px) scale(2)", "translate(3px, 50%) scale(1.5)", "translate(0px, 0px) scale(1)" }, "rotate(1deg)" },
        .{ .translate, "translate", .{ "1px 2px", "3px", "0px 4px 5px" }, "none" },
        .{ .rotate, "rotate", .{ "1deg", "2.5deg", "-3deg" }, "none" },
        .{ .scale, "scale", .{ "1.5", "2 3", "4" }, "none" },
        .{ .left, "left", .{ "calc(100% - 10px)", "calc(50% + 2.5px)", "calc(0% + 1px)" }, "calc(100% - 1em)" },
        .{ .width, "width", .{ "calc(4px)", "calc(5px)", "calc(0px)" }, "4px" },
        .{ .font_family, "font-family", .{ "Helvetica Neue, Arial, sans-serif", "Arial, \"A.B\"", "serif" }, "A Family Whose Name Needs More Room, Arial, Georgia, serif" },
        .{ .box_shadow, "box-shadow", .{ "rgb(1, 2, 3) 1px 2px", "red 1px 2px 3px 4px inset", "0px 0px" }, "none" },
        .{ .text_shadow, "text-shadow", .{ "red 1px 2px", "blue 1px 2px 3px", "0px 0px" }, "none" },
    }) |row| {
        const l, const name, const texts, const other = row;
        errdefer std.debug.print("{s}\n", .{name});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        const allocator = counting.allocator();
        var block = DeclarationBlock.init(allocator);
        defer block.deinit();
        try testing.expectEqual(true, try block.setPlainText(l, texts[0]));
        const before = counting.allocations;
        try testing.expectEqual(true, try block.setPlainText(l, texts[1]));
        // The value it has is no change.
        try testing.expectEqual(false, try block.setPlainText(l, texts[1]));
        try testing.expectEqual(before, counting.allocations);
        try expectValue(&block, name, texts[1]);
        // Another block has it too, as a cache of matched declarations does.
        var other_block = try block.snapshot(allocator);
        defer other_block.deinit();
        const shared = counting.allocations;
        try testing.expectEqual(true, try block.setPlainText(l, texts[2]));
        try testing.expectEqual(shared + 1, counting.allocations);
        try expectValue(&block, name, texts[2]);
        try expectValue(&other_block, name, texts[1]);
        const alone = counting.allocations;
        try testing.expectEqual(true, try other_block.setPlainText(l, texts[0]));
        try testing.expectEqual(alone, counting.allocations);
        // One of another form, and one with importance, are let go.
        try testing.expectEqual(true, try block.setPlainText(l, other));
        try expectValue(&block, name, other);
        try testing.expect(try block.setProperty(.{ .allocator = allocator }, name, texts[0], "important"));
        try testing.expectEqual(true, try block.setPlainText(l, texts[0]));
        try testing.expect(!block.getPropertyPriority(name));
        try expectValue(&block, name, texts[0]);
    }
}

test "a block says that a declaration of it animates, or is of a logical property, until it is empty again" {
    for ([_]struct { []const u8, bool, bool }{
        .{ "color: red; left: calc(1px + 1em)", false, false },
        .{ "transition: opacity 1s", true, false },
        .{ "color: red; animation-name: a", true, false },
        .{ "transition-duration: 1s", true, false },
        .{ "all: initial", true, true },
        .{ "contain-intrinsic-size: auto 1px", true, false },
        .{ "contain-intrinsic-width: var(--a)", true, false },
        .{ "--transition: 1s", false, false },
        .{ "margin-inline: 1px", false, true },
        .{ "margin-left: 1px; block-size: 2px", false, true },
        .{ "margin: 1px; width: 2px", false, false },
        .{ "", false, false },
    }) |row| for ([_][]const u8{ "", "color: red", "transition: none; inset-inline: 0" }) |before| {
        errdefer std.debug.print("{s} after {s}\n", .{ row[0], before });
        var block = DeclarationBlock.init(testing.allocator);
        defer block.deinit();
        try block.setCssText(testOptions(), before);
        try block.setCssText(testOptions(), row[0]);
        var copy = try block.snapshot(testing.allocator);
        defer copy.deinit();
        for ([_]*const DeclarationBlock{ &block, &copy }) |each| {
            try testing.expectEqual(row[1], each.kind.animated);
            try testing.expectEqual(row[2], each.kind.logical);
            for (each.entries.items) |*entry| if (entry.animates()) try testing.expect(each.kind.animated);
        }
        _ = try block.setProperty(testOptions(), "transition-property", "left", "");
        _ = try block.setProperty(testOptions(), "margin-inline-start", "5px", "");
        try testing.expect(block.kind.animated and block.kind.logical);
        block.clear();
        try testing.expect(!block.kind.animated and !block.kind.logical);
    };
}

test "a change of a declaration that a logical one follows is put behind it" {
    var block = DeclarationBlock.init(testing.allocator);
    defer block.deinit();
    const Change = struct { []const u8, []const u8, []const u8 };
    for ([_]Change{
        .{ "margin-left", "1px", "margin-left: 1px;" },
        .{ "margin-left", "2px", "margin-left: 2px;" },
        .{ "margin-inline-start", "3px", "margin-left: 2px; margin-inline-start: 3px;" },
        .{ "margin-left", "4px", "margin-inline-start: 3px; margin-left: 4px;" },
        .{ "margin-left", "5px", "margin-inline-start: 3px; margin-left: 5px;" },
        .{ "margin-inline-start", "6px", "margin-left: 5px; margin-inline-start: 6px;" },
        // Of another group: it stays where it is.
        .{ "padding-left", "1px", "margin-left: 5px; margin-inline-start: 6px; padding-left: 1px;" },
        .{ "margin-inline-start", "7px", "margin-left: 5px; margin-inline-start: 7px; padding-left: 1px;" },
        // One that would be written over where it stands moves too.
        .{ "margin-left", "calc(1px + 1em)", "margin-inline-start: 7px; padding-left: 1px; margin-left: calc(1em + 1px);" },
        .{ "margin-left", "calc(2px + 1em)", "margin-inline-start: 7px; padding-left: 1px; margin-left: calc(1em + 2px);" },
        .{ "margin-inline-start", "calc(3px + 1em)", "padding-left: 1px; margin-left: calc(1em + 2px); margin-inline-start: calc(1em + 3px);" },
        .{ "margin-left", "calc(2px + 1em)", "padding-left: 1px; margin-inline-start: calc(1em + 3px); margin-left: calc(1em + 2px);" },
    }) |change| {
        errdefer std.debug.print("{s}: {s}\n", .{ change[0], change[1] });
        const l = properties.lookup(change[0]).?.longhand;
        try testing.expectEqual(true, try block.setPlainText(l, change[1]));
        try expectCssText(&block, change[2]);
    }
}

test "parse: invalid declarations dropped, duplicates keep the last, important wins" {
    var block = try DeclarationBlock.parse(testOptions(), "color: red; width: -1px; color: blue; margin-left: 2px !important; margin-left: 3px");
    defer block.deinit();
    try expectCssText(&block, "color: blue; margin-left: 2px !important;");
    try testing.expect(block.getPropertyPriority("margin-left"));
    try testing.expectEqual(@as(usize, 2), block.length());
    try testing.expectEqualStrings("color", block.item(0).?);
}

test "shorthands expand into longhands and serialize back" {
    var block = try DeclarationBlock.parse(testOptions(), "margin: 1px 2px; border-top: 1px solid red");
    defer block.deinit();
    try testing.expectEqual(@as(usize, 7), block.length());
    try expectValue(&block, "margin", "1px 2px");
    try expectValue(&block, "margin-right", "2px");
    try expectValue(&block, "border-top", "1px solid red");
    try expectCssText(&block, "margin: 1px 2px; border-top: 1px solid red;");
}

test "a shorthand with mixed importance or a missing longhand reads as empty" {
    var block = try DeclarationBlock.parse(testOptions(), "margin: 1px; margin-top: 2px !important; padding-left: 1px");
    defer block.deinit();
    try expectValue(&block, "margin", "");
    try expectValue(&block, "padding", "");
    try expectCssText(&block, "margin-right: 1px; margin-bottom: 1px; margin-left: 1px; margin-top: 2px !important; padding-left: 1px;");
}

test "unsupported properties a CSS spec defines are kept for read-back only; any other unknown name is dropped" {
    // animation-trigger: in webref's CSS data, not in Crane's table.
    // css/cssom/style-set-cssText.html: "invalid: rule" is dropped, as in
    // Chrome, Firefox and Safari.
    var block = try DeclarationBlock.parse(testOptions(), "Animation-Trigger: --t; not-a-property: spin 1s; invalid: rule; --x: { a }; color: red");
    defer block.deinit();
    try expectValue(&block, "animation-trigger", "--t");
    try expectValue(&block, "ANIMATION-TRIGGER", "--t");
    try expectValue(&block, "not-a-property", "");
    try expectValue(&block, "invalid", "");
    var it = block.typed();
    try testing.expectEqual(Longhand.color, it.next().?.longhand);
    try testing.expect(it.next() == null);
}

test "the vendored CSS spec declaration names: webref's 920 property and descriptor names, ASCII lowercase" {
    var count: usize = 0;
    var before: []const u8 = "#";
    var lines = std.mem.tokenizeScalar(u8, spec_declaration_names, '\n');
    while (lines.next()) |name| : (before = name) {
        if (name[0] == '#') {
            try testing.expect(before[0] == '#');
            try testing.expect(!isSpecDeclarationName(name));
            continue;
        }
        count += 1;
        for (name) |c| try testing.expect(c == '-' or std.ascii.isLower(c) or std.ascii.isDigit(c));
        // Each is found, and nothing beside it.
        try testing.expect(std.mem.lessThan(u8, before, name) and name.len <= spec_name_length);
        try testing.expect(isSpecDeclarationName(name));
        var buffer: [spec_name_length + 1]u8 = undefined;
        try testing.expect(!isSpecDeclarationName(try std.fmt.bufPrint(&buffer, "{s}0", .{name})));
        const shorter = name[0 .. name.len - 1];
        try testing.expectEqual(std.mem.indexOf(u8, spec_declaration_names, try std.fmt.bufPrint(&buffer, "\n{s}\n", .{shorter})) != null, isSpecDeclarationName(shorter));
    }
    try testing.expectEqual(@as(usize, 920), count);
    for ([_][]const u8{ "", "#", "0", "a", "~", "-", "zzz", "\n", "color\nz" }) |name| try testing.expect(!isSpecDeclarationName(name));
    try testing.expect(isSpecDeclarationName("color"));
    try testing.expect(isSpecDeclarationName("SCROLL-TIMELINE-NAME"));
    try testing.expect(isSpecDeclarationName("-webkit-box-flex"));
    try testing.expect(isSpecDeclarationName("src"));
    try testing.expect(isSpecDeclarationName("font-display"));
    try testing.expect(!isSpecDeclarationName("invalid"));
    try testing.expect(!isSpecDeclarationName("not-a-property"));
    try testing.expect(!isSpecDeclarationName("-var4"));
}

test "setProperty and removeProperty (CSSOM 6.6.1)" {
    var block = DeclarationBlock.init(testing.allocator);
    defer block.deinit();
    try testing.expect(try block.setProperty(testOptions(), "color", "red", ""));
    try testing.expect(!try block.setProperty(testOptions(), "color", "red", ""));
    try testing.expect(!try block.setProperty(testOptions(), "color", "nope", ""));
    try testing.expect(!try block.setProperty(testOptions(), "color", "blue", "bogus"));
    try testing.expect(!try block.setProperty(testOptions(), "not-a-property", "spin 1s", ""));
    try testing.expect(try block.setProperty(testOptions(), "Margin", "1px", "IMPORTANT"));
    try expectCssText(&block, "color: red; margin: 1px !important;");
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(testing.allocator);
    try testing.expect(try block.removeProperty("margin", &old));
    try testing.expectEqualStrings("1px", old.items);
    try testing.expect(try block.setProperty(testOptions(), "color", "", ""));
    try testing.expectEqual(@as(usize, 0), block.length());
}

test "setProperty in a logical property group appends when the mapping logic differs" {
    var block = try DeclarationBlock.parse(testOptions(), "margin-left: 1px; margin-inline-start: 2px");
    defer block.deinit();
    _ = try block.setProperty(testOptions(), "margin-left", "3px", "");
    try testing.expectEqualStrings("margin-left", block.item(1).?);
    _ = try block.setProperty(testOptions(), "margin-left", "4px", "");
    try testing.expectEqualStrings("margin-left", block.item(1).?);
}

test "setCssText replaces every declaration" {
    var block = try DeclarationBlock.parse(testOptions(), "color: red");
    defer block.deinit();
    try block.setCssText(testOptions(), "white-space: pre; display: none");
    try expectCssText(&block, "white-space: pre; display: none;");
    try expectValue(&block, "white-space-collapse", "preserve");
}

test "CSS-wide keywords serialize, and a shorthand of one keyword is that keyword" {
    var block = try DeclarationBlock.parse(testOptions(), "padding: inherit; color: initial");
    defer block.deinit();
    try expectCssText(&block, "padding: inherit; color: initial;");
}

test "page-break repair preserves every preferred shorthand in its original order" {
    const expected = [_][]const u8{
        // `all` first: the most longhands (lane maj5).
        "all",
        "font",
        "border",
        "mask",
        "animation",
        "background",
        "rule-inset",
        "font-variant",
        "border-block",
        "border-inline",
        "grid",
        "rule",
        "border-image",
        "mask-border",
        "offset",
        "transition",
        "block-step",
        "border-color",
        "border-radius",
        "border-style",
        "border-width",
        "column-rule-inset",
        "columns",
        "corner-shape",
        "font-synthesis",
        "grid-area",
        "inset",
        "margin",
        "padding",
        "row-rule-inset",
        "rule-inset-cap",
        "rule-inset-end",
        "rule-inset-junction",
        "rule-inset-start",
        "scroll-margin",
        "scroll-padding",
        "text-decoration",
        "border-block-end",
        "border-block-start",
        "border-bottom",
        "border-inline-end",
        "border-inline-start",
        "border-left",
        "border-right",
        "border-top",
        "column-rule",
        "flex",
        "grid-template",
        "line-clamp",
        "list-style",
        "marker",
        "outline",
        "row-rule",
        "vertical-align",
        "view-timeline",
        "-webkit-line-clamp",
        "animation-range",
        "background-position",
        "border-block-color",
        "border-block-style",
        "border-block-width",
        "border-inline-color",
        "border-inline-style",
        "border-inline-width",
        "column-rule-inset-cap",
        "column-rule-inset-end",
        "column-rule-inset-junction",
        "column-rule-inset-start",
        "contain-intrinsic-size",
        "container",
        "corner-block-end-shape",
        "corner-block-start-shape",
        "corner-bottom-shape",
        "corner-inline-end-shape",
        "corner-inline-start-shape",
        "corner-left-shape",
        "corner-right-shape",
        "corner-top-shape",
        "flex-flow",
        "gap",
        "grid-column",
        "grid-row",
        "inset-block",
        "inset-inline",
        "margin-block",
        "margin-inline",
        "overflow",
        "overscroll-behavior",
        "padding-block",
        "padding-inline",
        "place-content",
        "place-items",
        "place-self",
        "position-try",
        "row-rule-inset-cap",
        "row-rule-inset-end",
        "row-rule-inset-junction",
        "row-rule-inset-start",
        "rule-break",
        "rule-color",
        "rule-style",
        "rule-visibility-items",
        "rule-width",
        "scroll-margin-block",
        "scroll-margin-inline",
        "scroll-padding-block",
        "scroll-padding-inline",
        "scroll-timeline",
        "text-box",
        "text-emphasis",
        "text-spacing",
        "text-wrap",
        "white-space",
        "-webkit-text-stroke",
    };
    try std.testing.expectEqual(expected.len, preferred_shorthands.len);
    for (expected, preferred_shorthands) |name, shorthand|
        try std.testing.expectEqualStrings(name, shorthand.name());
}

// ---------------------------------------------------------------------------
// Lane style1 b5: content identity (contentHash, interchangeable, snapshot).
// ---------------------------------------------------------------------------

test "a block with the place of its first declaration in its owner keeps every declaration and frees what is its own" {
    const Owner = struct { first: [1]Entry = undefined, block: DeclarationBlock = undefined };
    for (0..5) |more| {
        var owner: Owner = .{};
        owner.block = .initIn(testing.allocator, &owner.first);
        const block = &owner.block;
        defer block.deinit();
        try testing.expectEqual(@as(usize, 0), block.length());
        try testing.expect(try block.setProperty(testOptions(), "color", "red", ""));
        try testing.expect(block.kind.in_place and block.entries.items.ptr == &owner.first);
        // Changed, removed and set again where it stands.
        try testing.expect(try block.setProperty(testOptions(), "color", "blue", ""));
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(testing.allocator);
        try testing.expect(try block.removeProperty("color", &old));
        try testing.expectEqualStrings("blue", old.items);
        try testing.expect(try block.setProperty(testOptions(), "background-image", "url(a), url(b)", ""));
        try testing.expect(block.kind.in_place);
        const names = [_][]const u8{ "left", "--x", "unknown-name", "margin", "top" };
        for (names[0..more]) |name| _ = try block.setProperty(testOptions(), name, "1px", "");
        try testing.expectEqual(more == 0, block.kind.in_place);
        try expectValue(block, "background-image", "url(\"a\"), url(\"b\")");
        // A copy has a list of its own.
        var copy = try block.snapshot(testing.allocator);
        defer copy.deinit();
        try testing.expect(!copy.kind.in_place);
        try testing.expect(copy.interchangeable(block));
        if (more == 4) try block.setCssText(testOptions(), "opacity: 0.5");
        if (more == 4) try expectCssText(block, "opacity: 0.5;");
    }
}

test "a block's content hash costs no memory: DeclarationBlock and an optional one keep their sizes" {
    // The fields before the hash (main 11e1c6a8b86): an ElementStyle keeps a
    // ?DeclarationBlock by value, so a bigger block is a bigger element.
    const Before = struct {
        allocator: Allocator,
        context: enum(u8) { _ },
        entries: std.ArrayList(Entry),
        custom_count: u32,
    };
    try testing.expectEqual(@sizeOf(Before), @sizeOf(DeclarationBlock));
    try testing.expectEqual(@sizeOf(?Before), @sizeOf(?DeclarationBlock));
}

fn contentHashOf(text: []const u8) !u32 {
    var block = try DeclarationBlock.parse(testOptions(), text);
    defer block.deinit();
    return block.contentHash();
}

test "equal content hashes equal whatever the spelling; importance, values and names hash apart" {
    try testing.expectEqual(try contentHashOf("margin-top: 3px"), try contentHashOf("margin-top:3px;"));
    try testing.expectEqual(try contentHashOf("opacity: 0.6;"), try contentHashOf("opacity:0.6"));
    try testing.expectEqual(try contentHashOf("color: blue; --a: 1px"), try contentHashOf("color:blue;--a:1px"));
    // Unsupported declarations are kept for read-back only.
    try testing.expectEqual(try contentHashOf("margin-top: 3px"), try contentHashOf("margin-top: 3px; -crane-unknown: 1"));
    // A value with a reference (a transform list) hashes its serialization.
    try testing.expectEqual(try contentHashOf("transform: translateY(4px)"), try contentHashOf("transform:translateY(4px)"));
    try testing.expect(try contentHashOf("transform: translateY(4px)") != try contentHashOf("transform: translateY(5px)"));
    try testing.expect(try contentHashOf("margin-top: 3px") != try contentHashOf("margin-top: 3px !important"));
    try testing.expect(try contentHashOf("margin-top: 3px") != try contentHashOf("margin-top: 4px"));
    try testing.expect(try contentHashOf("margin-top: 3px") != try contentHashOf("margin-bottom: 3px"));
    try testing.expect(try contentHashOf("--a: 1px") != try contentHashOf("--b: 1px"));
    try testing.expect(try contentHashOf("width: var(--a)") != try contentHashOf("width: var(--b)"));
}

/// The hash `block` caches now, 0 when none.
fn cachedHash(block: *const DeclarationBlock) u24 {
    return std.mem.readInt(u24, &block.content_hash, .little);
}

test "every writer resets the cached content hash, and the next hash is the new content's" {
    const Write = enum { set, set_custom, set_validated, set_validated_custom, remove, css_text, append, clear };
    for (std.enums.values(Write)) |write| {
        var block = try DeclarationBlock.parse(testOptions(), "margin-top: 3px; --a: 1px");
        defer block.deinit();
        const before = block.contentHash();
        try testing.expect(cachedHash(&block) != 0);
        switch (write) {
            .set => try testing.expect(try block.setProperty(testOptions(), "margin-top", "4px", "")),
            .set_custom => try testing.expect(try block.setProperty(testOptions(), "--a", "2px", "")),
            .set_validated => {
                var assignments: std.ArrayList(Assignment) = .empty;
                defer assignments.deinit(testing.allocator);
                try testing.expect(try properties.parseDeclaration(testOptions(), .{ .longhand = .margin_top }, "5px", &assignments));
                defer for (assignments.items) |a| a.value.release();
                try testing.expect(try block.setValidatedProperty(.{ .longhand = .margin_top }, assignments.items));
            },
            .set_validated_custom => {
                const value = (try custom_properties.parse(testOptions(), "9px")).?;
                defer value.release();
                try testing.expect(try block.setValidatedCustom("--a", value));
            },
            .remove => {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(testing.allocator);
                try testing.expect(try block.removeProperty("margin-top", &out));
            },
            .css_text => try block.setCssText(testOptions(), "margin-top: 3px; --a: 1px; color: red"),
            .append => {
                const parsed = try rules.parseDeclarationList(testing.allocator, "color: red");
                defer rules.freeDeclarationList(testing.allocator, parsed);
                try block.appendDeclarations(testOptions(), parsed);
            },
            .clear => block.clear(),
        }
        try testing.expectEqual(@as(u24, 0), cachedHash(&block));
        const after = block.contentHash();
        try testing.expect(after != before);
        // The same content parsed afresh hashes the same.
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        try block.serialize(&out);
        try testing.expectEqual(after, try contentHashOf(out.items));
    }
}

test "a write that changes nothing keeps the cached hash" {
    var block = try DeclarationBlock.parse(testOptions(), "margin-top: 3px");
    defer block.deinit();
    const before = block.contentHash();
    try testing.expect(!try block.setProperty(testOptions(), "margin-top", "3px", ""));
    try testing.expectEqual(before, cachedHash(&block));
}

const TestUrlResolver = struct {
    prefix: []const u8,
    fn resolve(context: *const anyopaque, allocator: Allocator, raw: []const u8) ?[]u8 {
        const self: *const TestUrlResolver = @ptrCast(@alignCast(context));
        return std.mem.concat(allocator, u8, &.{ self.prefix, raw }) catch null;
    }
};

/// `text` parsed as a style attribute under `base` with referrer policy
/// `policy`, url()s resolved by prefixing the base.
fn blockUnder(text: []const u8, base: []const u8, policy: []const u8) !DeclarationBlock {
    const resolver: TestUrlResolver = .{ .prefix = base };
    const source = try values.ResourceSource.create(testing.allocator, .{ .base_url = base, .referrer_policy = policy });
    defer source.unref();
    return DeclarationBlock.parse(.{ .allocator = testing.allocator, .resource_source = source, .url_resolver = .{ .context = &resolver, .resolve = TestUrlResolver.resolve } }, text);
}

test "blocks are interchangeable only with the same declarations, importance, values and resource provenance" {
    const Pair = struct { a: []const u8, b: []const u8, base_b: []const u8 = "https://one.test/", policy_b: []const u8 = "", same: bool };
    const pairs = [_]Pair{
        .{ .a = "margin-top: 3px", .b = "margin-top:3px", .same = true },
        .{ .a = "margin-top: 3px", .b = "margin-top: 3px; -crane-unknown: 2", .same = true },
        .{ .a = "background-image: url(./a.png)", .b = "background-image: url(./a.png)", .same = true },
        .{ .a = "margin-top: 3px", .b = "margin-top: 3px !important", .same = false },
        .{ .a = "margin-top: 3px", .b = "margin-top: 4px", .same = false },
        .{ .a = "margin-top: 3px", .b = "margin-bottom: 3px", .same = false },
        .{ .a = "margin-top: 3px; color: red", .b = "color: red; margin-top: 3px", .same = false },
        .{ .a = "--a: 1px", .b = "--b: 1px", .same = false },
        .{ .a = "--a: 1px", .b = "--a: 2px", .same = false },
        .{ .a = "--a: 1px", .b = "--a: 1px !important", .same = false },
        // CSS Values 4 4.5.1: the same url() under another base or another
        // referrer policy is another request.
        .{ .a = "background-image: url(./a.png)", .b = "background-image: url(./a.png)", .base_b = "https://two.test/", .same = false },
        .{ .a = "background-image: url(./a.png)", .b = "background-image: url(./a.png)", .policy_b = "no-referrer", .same = false },
        // A pending-substitution value resolves its url()s at substitution,
        // against its own source (CSS Variables 1 2.1).
        .{ .a = "background-image: var(--u)", .b = "background-image: var(--u)", .same = true },
        .{ .a = "background-image: var(--u)", .b = "background-image: var(--u)", .base_b = "https://two.test/", .same = false },
        .{ .a = "background-image: var(--u)", .b = "background-image: var(--u)", .policy_b = "no-referrer", .same = false },
    };
    for (pairs) |pair| {
        var a = try blockUnder(pair.a, "https://one.test/", "");
        defer a.deinit();
        var b = try blockUnder(pair.b, pair.base_b, pair.policy_b);
        defer b.deinit();
        if (a.interchangeable(&b) != pair.same or b.interchangeable(&a) != pair.same) {
            std.debug.print("\ninterchangeable({s}, {s} under {s} {s}) is not {}\n", .{ pair.a, pair.b, pair.base_b, pair.policy_b, pair.same });
            return error.TestUnexpectedResult;
        }
        if (pair.same) try testing.expectEqual(a.contentHash(), b.contentHash());
    }
}

test "a snapshot keeps the content it was taken with when its block is rewritten in place" {
    var block = try DeclarationBlock.parse(testOptions(), "margin-top: 3px; --a: 1px; -crane-unknown: 2");
    defer block.deinit();
    var copy = try block.snapshot(testing.allocator);
    defer copy.deinit();
    try testing.expect(copy.interchangeable(&block));
    try testing.expectEqual(block.contentHash(), copy.contentHash());
    try testing.expect(try block.setProperty(testOptions(), "margin-top", "7px", ""));
    try testing.expect(try block.setProperty(testOptions(), "--a", "2px", ""));
    try testing.expect(!copy.interchangeable(&block));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try copy.serialize(&out);
    try testing.expectEqualStrings("margin-top: 3px; --a: 1px;", out.items);
    block.clear();
    try testing.expectEqual(@as(usize, 2), copy.entries.items.len);
}

test "a plain declaration list is read where it stands, and declares what its tokens do" {
    const allocator = std.testing.allocator;
    const rows = [_]struct { []const u8, []const u8 }{
        .{ "color: red", "color: red;" },
        .{ " COLOR :\tRed ;; margin-left:2px!important ; bogus; width:", "color: red; margin-left: 2px !important;" },
        .{ "top: 1px !important; top: 2px; left: 3px ! IMPORTANT", "top: 1px !important; left: 3px !important;" },
        .{ "--Own:  a  B ; --e:;--f: x!important", "--Own: a  B; --e: ; --f: x !important;" },
        .{ "font: 12px/1.5 serif; 1px: 2; #a: b; .c: d; -webkit-column-count: 2", "font: 12px / 1.5 serif; column-count: 2;" },
        .{ "color: unimportant; color: blue important; left: !important", "" },
        // Kept for read-back, by the token stream.
        .{ "src: a  b; top: 1px", "src: a b; top: 1px;" },
    };
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try std.testing.expect(rules.PlainDeclarations.of(row[0]) != null);
        var block = try DeclarationBlock.parse(.{ .allocator = allocator }, row[0]);
        defer block.deinit();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(allocator);
        try block.serialize(&text);
        try std.testing.expectEqualStrings(row[1], text.items);
    }
    for ([_][]const u8{ "color: rgb(0,0,0)", "content: 'a;b'", "color/**/: red", "c\\olor: red", "a{color: red}", "background: url(a;b)", "@media", "--x: [a", "content: \u{e9}" }) |text|
        try std.testing.expectEqual(@as(?rules.PlainDeclarations, null), rules.PlainDeclarations.of(text));
    // Any text of these.
    const pieces = [_][]const u8{ "color", "Margin", "--x", "--", "-", "red", "10px", "1", ".5", "+", "/", "%", "#", "#a", ",", ":", ":", ":", ";", ";", ";", "!", "important", "IMPORTANT", " ", " ", "\n", "\t", "_", "a.b", "-1", "u+41" };
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();
    for (0..4_000) |_| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(allocator);
        for (0..random.uintLessThan(usize, 14)) |_| try text.appendSlice(allocator, pieces[random.uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("`{s}`\n", .{text.items});
        try std.testing.expect(try DeclarationBlock.declaresAsTokens(allocator, rules.PlainDeclarations.of(text.items).?));
    }
}
