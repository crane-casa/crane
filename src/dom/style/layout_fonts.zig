//! A page's own fonts as its layout measures a text with them (protocol `LayoutFonts`; GitHub #514): for a style the faces that its list of families names and
//! that are there, in the order in which a character looks for one that has it (CSS Fonts 4 5.3, "cluster matching").
//!
//! A family that a rule of the page declares hides an installed one of its name, whether its font is there or not (5.1, and 5.2 step 3: "matching a platform
//! font with the same name must not occur in this case"). So the name of such a one does not go to the layout, and its faces do once they are loaded. Until
//! then a text is as wide as in the next font of the list, which is what the browsers show it in after the block period, and leave its place for before.
//!
//! What a style gets is the same record, by its address, as every style with the same fonts, until one of them comes or goes: so a layout knows a text whose fonts
//! have changed by comparing two addresses, and `moved` tells it of those texts alone that have others now.
//!
//! The browsers: Blink's FontFallbackList and CSSSegmentedFontFace, Gecko's gfxFontGroup and gfxUserFontFamily, WebKit's FontCascadeFonts and CSSFontSelector.
//! There is none here of a font for each run of a text.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const refcount = @import("../refcount.zig");
const element_style = @import("element_style.zig");
const font_features = @import("font_features.zig");
const font_loading = @import("font_loading.zig");
const hooks = @import("hooks.zig");
const NodeBase = @import("../node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const LayoutFonts = platform.LayoutFonts;
const LayoutStyle = platform.LayoutStyle;
const LoadedFont = font_loading.LoadedFont;
const Set = font_loading.Set;
const StyleEngine = @import("engine.zig").StyleEngine;

/// What the styles that were asked for got, by `keyOf`.
pub const Known = struct {
    entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    /// How many there may be before those go that no layout has.
    room: u32 = few,
    /// One went that some layout may have: of a text without a font of the page's, which hides an installed one of its list.
    lost: bool = false,

    const Entry = struct {
        /// Of the set's fonts, when it was made (`Set.fonts_version`), and when it was another one last.
        version: u64,
        changed: u64,
        fonts: ?*Record,
        /// The families of the list as the layout takes them, without the installed ones that a rule declares.
        names: [name_room]u8,
        names_len: u8,
        /// There is such a one.
        hides: bool = false,
        /// One of the faces has other letters for another size (the axis `opsz`): each size has an entry of its own, and this is of the size that asked first.
        sized: bool = false,
        /// Since when that is so (`Set.fonts_version`): the texts had this entry before, and what their size's own says of its last change is from the time before that.
        sized_since: u64 = 0,

        /// The same faces in the same places, so the same widths.
        fn isAs(self: *const Entry, other: *const Entry) bool {
            if ((self.fonts == null) != (other.fonts == null) or self.hides != other.hides or self.sized != other.sized) return false;
            if (!std.mem.eql(u8, self.names[0..self.names_len], other.names[0..other.names_len])) return false;
            return if (self.fonts) |fonts| fonts.sameAs(other.fonts.?) else true;
        }

        /// A text in it is measured by the installed fonts of its list, as on a page that has none of its own.
        fn isPlain(self: *const Entry) bool {
            return self.fonts == null and !self.hides;
        }

        fn isHeld(self: *const Entry) bool {
            return if (self.fonts) |fonts| fonts.refs > 1 else false;
        }
    };

    pub fn deinit(self: *Known, allocator: Allocator) void {
        var entries = self.entries.valueIterator();
        while (entries.next()) |entry| if (entry.fonts) |fonts| fonts.release();
        self.entries.deinit(allocator);
    }

    /// Nobody is asked what a style has from here on, so nothing is known of it when it is asked for again.
    fn forget(self: *Known, allocator: Allocator) void {
        if (self.entries.count() == 0) return;
        self.deinit(allocator);
        self.entries = .empty;
        self.room = few;
    }

    /// Lets go of what no layout has: a page has some dozen lists of fonts, and one that makes them without end keeps none of the old. (What a layout has stays,
    /// since it knows its fonts by their address.)
    fn thin(self: *Known, allocator: Allocator) Allocator.Error!void {
        var kept: std.AutoHashMapUnmanaged(u64, Entry) = .empty;
        var held: u32 = 0;
        var values = self.entries.valueIterator();
        while (values.next()) |entry| held += @intFromBool(entry.isHeld());
        try kept.ensureTotalCapacity(allocator, @max(held, few));
        var entries = self.entries.iterator();
        while (entries.next()) |entry| if (entry.value_ptr.isHeld()) {
            kept.putAssumeCapacity(entry.key_ptr.*, entry.value_ptr.*);
        } else if (entry.value_ptr.fonts) |fonts| fonts.release() else if (entry.value_ptr.hides) {
            self.lost = true;
        };
        self.entries.deinit(allocator);
        self.entries = kept;
        self.room = @max(few, 2 * held);
    }

    const few = 512;
};

const name_room = @typeInfo(@FieldType(LayoutStyle, "font_family")).array.len;

/// A `LayoutFonts`, held by the set as long as it is what a style gets, and by each layout that keeps such a style.
const Record = struct {
    fonts: LayoutFonts,
    refs: usize = 1,
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    /// Whose advances the faces are.
    loaded: []const *LoadedFont = &.{},
    /// `LayoutFonts.narrow`.
    narrow: [3]?*Record = @splat(null),

    const functions: LayoutFonts.Functions = .{ .retain = retainFonts, .release = releaseFonts };

    fn make(allocator: Allocator) Allocator.Error!*Record {
        const self = try allocator.create(Record);
        self.* = .{ .fonts = .{ .faces = &.{}, .functions = &functions, .allocator = allocator }, .allocator = allocator, .arena = .init(allocator) };
        return self;
    }

    fn release(self: *Record) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        if (self.fonts.free_made) |free| free(self.fonts.made.?);
        for (self.loaded) |font| font.release();
        for (self.narrow) |one| if (one) |its| its.release();
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    fn retainFonts(fonts: *LayoutFonts) void {
        const self: *Record = @fieldParentPtr("fonts", fonts);
        self.refs += 1;
    }

    fn releaseFonts(fonts: *LayoutFonts) void {
        const self: *Record = @fieldParentPtr("fonts", fonts);
        self.release();
    }

    /// The same faces, so the same widths: `other` goes, and what a layout knows stays.
    fn sameAs(self: *const Record, other: *const Record) bool {
        if (self.fonts.faces.len != other.fonts.faces.len) return false;
        for (self.fonts.faces, other.fonts.faces) |*a, *b| if (!a.eql(b)) return false;
        return true;
    }
};

/// What `fill` reads of a style: the layout hears of a change of each (layout_source.zig `layout_longhands`).
pub const longhands = [_]css.properties.Longhand{
    .font_family,            .font_size,             .font_style,             .font_weight,       .font_width,              .font_variation_settings, .font_optical_sizing,
    .font_variant_ligatures, .font_feature_settings, .letter_spacing,         .font_variant_caps, .font_variant_alternates, .font_variant_numeric,    .font_variant_east_asian,
    .font_variant_position,  .font_kerning,          .font_language_override,
};

/// The fonts of the document that `node` is in or is.
pub fn setOf(node: *NodeBase) ?*Set {
    const document_base = if (node.node_type == NodeBase.DOCUMENT_NODE) node else node.getNodeDocument() orelse return null;
    return ofStyles(hooks.engineOf(document_base.registeredInstance() orelse return null) orelse return null);
}

/// The same of the document whose styles `own` makes.
pub fn ofStyles(own: *StyleEngine) ?*Set {
    var engine = own;
    // (What is printed in the margins of a page has its fonts.)
    if (engine.rare) |rare| if (rare.paper) |paper| if (paper.is_printed) {
        engine = hooks.engineOf(paper.page) orelse return null;
    };
    return (engine.resourceState() orelse return null).fontSet();
}

/// The fonts of `style`, which `node`, an element, a text or a document, has, for the layout into `out`, whose families are those that no rule of the page declares.
/// `language` is asked for that of its text where some font has rules of their own for one.
/// (Without memory for them the texts are as wide as in the next font of the list.)
pub fn fill(node: *NodeBase, style: *const ComputedStyle, language: *const fn (node: *NodeBase) []const u8, out: *LayoutStyle) void {
    const set = setOf(node) orelse return;
    return fillFrom(set, style, if (set.knowsLanguages()) language(node) else "", out);
}

/// The fonts of `style` among those of `set`: a document's, or a worker's.
pub fn fillFrom(set: *Set, style: *const ComputedStyle, language: []const u8, out: *LayoutStyle) void {
    // (Most pages have no font of their own. A layout is told of the next one by what its texts have, and they have none now, whatever one like it had before.)
    if (set.members.items.len == 0) return set.layout_fonts.forget(set.allocator);
    const view = css.font_request.fromComputed(style) orelse return;
    const named = for (view.families) |family| {
        if (family == .named) break true;
    } else false;
    if (!named) return;
    const axes = axesOf(set.allocator, view) catch return;
    defer set.allocator.free(axes.settings);
    const features = font_features.of(set.allocator, style) catch return;
    defer set.allocator.free(features);
    take(entryOf(set, .{ .view = view, .axes = axes, .ligatures = takesLigatures(style), .features = features, .combines = out.combines, .style = style, .language = set.languageTag(style, language), .goes_down = asksDown(style, features) }) catch return, out);
}

/// Whether some letters of the document that `node` is in may not be seen yet (`waitsOf`).
pub fn isWaitedFor(node: *NodeBase) bool {
    return (setOf(node) orelse return false).isWaitedFor();
}

/// The characters whose letters in `style` nobody sees yet, since a face that has them is in its block period (CSS Fonts 4 3.2; `node`: as of `fill`). They have the
/// room that they have in the next font of the list, whose letters are not drawn: so in Chrome 160 and in Safari 27.3 with `block` (Firefox 162 draws no line at them
/// either, and nothing of the letters of the text's other faces). `keep` has them.
pub fn waitsOf(keep: Allocator, node: *NodeBase, style: *const ComputedStyle) Allocator.Error![]const platform.TextWait {
    const set = setOf(node) orelse return &.{};
    if (!set.isWaitedFor()) return &.{};
    const view = css.font_request.fromComputed(style) orelse return &.{};
    const document = set.liveDocument() orelse return &.{};
    const described = try set.takeDescribed();
    defer set.giveDescribed(described);
    var waits: std.ArrayList(platform.TextWait) = .empty;
    var before: u32 = 0;
    for (view.families) |family| {
        const name = switch (family) {
            .named => |named| named.name,
            .generic => |generic| if (generic.isEverywhere()) break else generic.name(),
        };
        const at = (if (family == .named) described.familyNamed(name) else null) orelse {
            // One that is installed has nearly every letter that a text asks for, and what comes behind it is waited for by none.
            if (hooks.knowsFamily(document, name)) break;
            continue;
        };
        const places = described.choose(at, requestOf(view));
        var left = places.len;
        while (left > 0) {
            left -= 1;
            const place = places[left];
            const face = described.faceAt(place) orelse continue;
            if (face.font != null) before += 1;
            if (face.isWaitedFor()) for (described.faces[place].ranges) |range| try waits.append(keep, .{ .first = range.first, .last = range.last, .before = before });
        }
    }
    return waits.items;
}

fn requestOf(view: css.font_request.View) font_loading.MatchRequest {
    var request: font_loading.MatchRequest = .{ .width = view.stretch_pct, .weight = view.weight };
    switch (view.style) {
        .normal => {},
        .italic => request.style = .italic,
        .oblique => |angle| {
            request.style = .oblique;
            request.angle = angle;
        },
    }
    return request;
}

/// What a style asks of its fonts.
const Asked = struct {
    view: css.font_request.View,
    axes: platform.FontAxes,
    ligatures: bool,
    features: []const platform.FontFeature,
    /// A text in it may be one upright letter, for which fonts have narrow ones.
    combines: bool,
    style: *const ComputedStyle,
    /// The tag of its text's language (font_languages.zig), one that a font of the set has rules of their own for; 0: for any.
    language: u32 = 0,
    /// Its lines go down, and its letters stand on them as `text-orientation` has it.
    goes_down: bool = false,
};

/// Whether the lines of `style` go down with letters that stand, and it asks for a feature that is another one there.
fn asksDown(style: *const ComputedStyle, features: []const platform.FontFeature) bool {
    const any = for (features) |feature| {
        const is_one = for ([_]*const [4]u8{ "halt", "palt", "vhal", "vpal" }) |name| {
            if (feature.tag == std.mem.readInt(u32, name, .big)) break true;
        } else false;
        if (is_one) break true;
    } else false;
    if (!any) return false;
    const mode, const orientation = .{ style.get(.writing_mode), style.get(.text_orientation) };
    return mode == .keyword and (mode.keyword == .vertical_rl or mode.keyword == .vertical_lr) and !(orientation == .keyword and orientation.keyword == .sideways);
}

/// Whether a text in `style` has the ligatures that its font makes without being asked (CSS Fonts 4 7.2, steps 10, 11 and 13): not with a letter-spacing, nor where
/// font-variant-ligatures says so; and font-feature-settings goes before both.
fn takesLigatures(style: *const ComputedStyle) bool {
    const settings = style.get(.font_feature_settings);
    if (settings == .font_settings) for (settings.font_settings.entries) |entry| if (std.mem.eql(u8, &entry.tag, "liga")) return entry.value != .number or entry.value.number != 0;
    return !isSpaced(style) and switch (style.get(.font_variant_ligatures)) {
        .keyword => |keyword| keyword != .none,
        // (Those that it asks for by their names it has whatever else it says.)
        .text => |text| std.mem.indexOf(u8, text.bytes, "no-common-ligatures") == null or hasWord(text.bytes, "discretionary-ligatures") or hasWord(text.bytes, "historical-ligatures"),
        else => true,
    };
}

fn hasWord(text: []const u8, word: []const u8) bool {
    var each = std.mem.tokenizeScalar(u8, text, ' ');
    while (each.next()) |one| if (std.mem.eql(u8, one, word)) return true;
    return false;
}

/// (`normal` is no length, and 0 is none.)
fn isSpaced(style: *const ComputedStyle) bool {
    return switch (style.get(.letter_spacing)) {
        .length => |length| length.value != 0,
        .number => |number| number != 0,
        else => false,
    };
}

/// What a text gets that asks so: good until another one asks.
fn entryOf(set: *Set, asked: Asked) Allocator.Error!*const Known.Entry {
    const key = keyOf(asked);
    const entry = try knownOf(set, key, asked);
    const size = asked.axes.size orelse return entry;
    if (!entry.sized) return entry;
    const since = entry.sized_since;
    const own = try knownOf(set, std.hash.Wyhash.hash(key, std.mem.asBytes(&size)), asked);
    own.changed = @max(own.changed, since);
    return own;
}

/// The entry at `key`, made when there is none or the fonts have moved. It is good until the next is made.
fn knownOf(set: *Set, key: u64, asked: Asked) Allocator.Error!*Known.Entry {
    const known = &set.layout_fonts;
    if (known.entries.getPtr(key)) |entry| if (entry.version == set.fonts_version) return entry;
    if (known.entries.count() >= known.room) try known.thin(set.allocator);
    var entry: Known.Entry = .{ .version = set.fonts_version, .changed = set.fonts_version, .fonts = null, .names = undefined, .names_len = 0 };
    entry.fonts = try make(set, asked, &entry);
    errdefer if (entry.fonts) |fonts| fonts.release();
    if (entry.sized) entry.sized_since = entry.version;
    const place = try known.entries.getOrPut(set.allocator, key);
    if (place.found_existing) {
        const old = place.value_ptr;
        // A layout knows its fonts by their address: the same ones stay the old record.
        if (entry.isAs(old)) {
            if (entry.fonts) |fonts| fonts.release();
            old.version = entry.version;
            return old;
        }
        if (entry.sized and old.sized) entry.sized_since = old.sized_since;
        if (old.fonts) |fonts| fonts.release();
    } else if (entry.isPlain() and !known.lost) {
        // Nobody asked before, or before there was a face at all: the texts are as they were.
        entry.changed = 0;
    }
    place.value_ptr.* = entry;
    return place.value_ptr;
}

fn take(entry: *const Known.Entry, out: *LayoutStyle) void {
    // (So its style is the one that it had before a rule of the page came.)
    if (entry.isPlain()) return;
    out.fonts = if (entry.fonts) |record| &record.fonts else null;
    out.font_family = @splat(0);
    @memcpy(out.font_family[0..entry.names_len], entry.names[0..entry.names_len]);
    out.font_family_len = entry.names_len;
}

/// The faces of `set` for what is asked, null for none; the other names of the style's list go into `entry`.
fn make(set: *Set, asked: Asked, entry: *Known.Entry) Allocator.Error!?*Record {
    const view = asked.view;
    const record = try Record.make(set.allocator);
    errdefer record.release();
    const arena = record.arena.allocator();
    var faces: std.ArrayList(platform.LayoutFace) = .empty;
    var loaded: std.ArrayList(*LoadedFont) = .empty;
    errdefer record.loaded = loaded.items;
    const request = requestOf(view);
    const document = set.liveDocument();
    const described = try set.takeDescribed();
    defer set.giveDescribed(described);
    var behind: u8 = 0;
    for (view.families) |family| {
        const name = switch (family) {
            .named => |named| named.name,
            // (One without a font is among the names: the layout goes on to the next.)
            .generic => |generic| if (generic.isEverywhere()) break else {
                behind += @intFromBool(append(entry, generic.name()));
                continue;
            },
        };
        const at = described.familyNamed(name) orelse {
            behind += @intFromBool(append(entry, name));
            continue;
        };
        // "If the unicode ranges overlap for a set of composite faces, the later rules win" (CSS Fonts 4 5.2, step 5; its "last defined font face is checked first"): the
        // layout takes a letter from the first of its faces that has it.
        const places = described.choose(at, request);
        var left = places.len;
        while (left > 0) {
            left -= 1;
            const place = places[left];
            const face = described.faceAt(place) orelse continue;
            const font = face.font orelse continue;
            var features = try font_features.withRules(arena, asked.features, face, asked.style, document, name);
            if (asked.language != 0 and font.knows(asked.language)) features = try std.mem.concat(arena, platform.FontFeature, &.{ &.{.{ .tag = platform.FontFeature.of_language, .value = asked.language }}, features });
            if (asked.goes_down) features = try std.mem.concat(arena, platform.FontFeature, &.{ &.{.{ .tag = platform.FontFeature.of_line_down, .value = 1 }}, features });
            const letters = (try font.lettersWith(features)) orelse continue;
            const matching = &described.faces[place].matching;
            var axes = try axesIn(arena, face, matching, asked.axes);
            const advances = try letters.at(axes);
            if (letters.has_sizes) entry.sized = true;
            try loaded.ensureUnusedCapacity(arena, 1);
            try faces.append(arena, try layoutFace(arena, face, font, advances, described.faces[place].ranges, behind));
            const own = &faces.items[faces.items.len - 1];
            own.family = try arena.dupe(u8, name);
            own.ligatures = asked.ligatures;
            own.has_small_capitals = letters.has_small_capitals;
            own.features = if (features.ptr == asked.features.ptr) try arena.dupe(platform.FontFeature, features) else features;
            axes.settings = try arena.dupe(platform.FontAxes.Setting, axes.settings);
            own.axes = axes;
            // (600 is where a text counts as bold in Blink, Gecko and WebKit.)
            own.wants_bold = view.weight >= 600 and matching.weight.high() < 600;
            if (matching.style.axis == .oblique and matching.style.range.low() == 0 and matching.style.range.high() == 0) own.wants_lean = switch (view.style) {
                .normal => 0,
                .italic => 14,
                .oblique => |angle| angle,
            };
            loaded.appendAssumeCapacity(font.retain());
        }
        // (Behind its own faces, before which it would be a font that nobody has.)
        if (document != null and hooks.knowsFamily(document.?, name)) entry.hides = true else behind += @intFromBool(append(entry, name));
    }
    record.loaded = loaded.items;
    record.fonts.faces = faces.items;
    if (faces.items.len != 0) {
        if (asked.combines) for (&record.narrow, &record.fonts.narrow, [_]*const [4]u8{ "hwid", "twid", "qwid" }) |*own, *fonts, tag| {
            var narrower = asked;
            narrower.combines = false;
            narrower.features = try std.mem.concat(arena, platform.FontFeature, &.{ asked.features, &.{.{ .tag = std.mem.readInt(u32, tag, .big), .value = 1 }} });
            var other: Known.Entry = .{ .version = entry.version, .changed = entry.version, .fonts = null, .names = undefined, .names_len = 0 };
            own.* = try make(set, narrower, &other);
            fonts.* = if (own.*) |its| &its.fonts else null;
        };
        return record;
    }
    record.release();
    return null;
}

/// One more name at the end of the list; false where it has no room, and for the empty name, which is no installed font's.
fn append(entry: *Known.Entry, name: []const u8) bool {
    if (name.len == 0) return false;
    const comma: usize = @intFromBool(entry.names_len != 0);
    if (entry.names_len + comma + name.len > name_room) return false;
    if (comma != 0) entry.names[entry.names_len] = ',';
    for (name, entry.names[entry.names_len + comma ..][0..name.len]) |byte, *lower| lower.* = std.ascii.toLower(byte);
    entry.names_len += @intCast(comma + name.len);
    return true;
}

/// How high the lines of a font are, in its size, by what it says itself or its rule in its place.
pub const Line = struct {
    /// How large the font is drawn (CSS Fonts 5 4.2, size-adjust): it is of the letters and of everything else that the font says, what the rule says in its
    /// place too, and is in the others already.
    scale: f32,
    ascent: f64,
    descent: f64,
    line_gap: f64,

    pub fn of(face: *const font_loading.Face, metrics: *const platform.FontMetrics) Line {
        const em: f64 = @floatFromInt(metrics.units_per_em);
        const scale: f64 = percent(face, "size-adjust") orelse 1;
        return .{
            .scale = @floatCast(scale),
            .ascent = scale * (percent(face, "ascent-override") orelse metrics.ascent / em),
            .descent = scale * (percent(face, "descent-override") orelse metrics.descent / em),
            .line_gap = scale * (percent(face, "line-gap-override") orelse metrics.line_gap / em),
        };
    }
};

fn layoutFace(arena: Allocator, face: *const font_loading.Face, font: *const LoadedFont, advances: *const platform.FontAdvances, ranges: []const font_loading.UnicodeRange, behind: u8) Allocator.Error!platform.LayoutFace {
    const metrics = &font.metrics;
    const em: f32 = @floatFromInt(metrics.units_per_em);
    const line: Line = .of(face, metrics);
    const own = try arena.alloc(platform.LayoutFace.Range, ranges.len);
    for (own, ranges) |*range, from| range.* = .{ .first = from.first, .last = from.last };
    return .{
        .advances = advances,
        .scale = line.scale,
        .ascent = line.ascent,
        .descent = line.descent,
        .line_gap = line.line_gap,
        .x_height = line.scale * (metrics.x_height.ratio(metrics.units_per_em) orelse 0.5),
        .cap_height = line.scale * (metrics.cap_height.ratio(metrics.units_per_em) orelse metrics.ascent / em),
        .hanging = if (metrics.hanging_baseline.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .ideographic = if (metrics.ideographic_baseline.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .ideographic_over = if (metrics.ideographic_over_baseline.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .ideographic_ink_over = if (metrics.ideographic_ink_over.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .ideographic_ink_under = if (metrics.ideographic_ink_under.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .mathematical = if (metrics.mathematical_baseline.ratio(metrics.units_per_em)) |its| line.scale * its else null,
        .alphabetic = if (metrics.alphabetic_baseline.ratio(metrics.units_per_em)) |its| line.scale * its else 0,
        .ranges = own,
        .behind = behind,
        .local_name = font.local_name,
        .font = font,
        .has_colours = metrics.has_colours,
    };
}

/// What the face's rule says for `name`; null for `normal`, and for nothing.
fn percent(face: *const font_loading.Face, comptime name: []const u8) ?f64 {
    var stream = css.properties.Stream.init(face.getDescriptor(name));
    const token = stream.next();
    return if (token.token_type == .percentage) (token.numeric_value orelse return null) / 100 else null;
}

/// `axes` as far as the rule of `face` lets them go, with what the rule sets itself (CSS Fonts 4 7.2, steps 2 and 6). One that says nothing of an axis leaves it to
/// the font (4.4: for `auto`, the initial value of the three, "clamping does not occur"), though the face is chosen as a normal one.
fn axesIn(arena: Allocator, face: *const font_loading.Face, matching: *const font_loading.MatchFace, axes: platform.FontAxes) Allocator.Error!platform.FontAxes {
    var its = axes;
    if (says(face, "font-weight")) its.weight = @floatCast(std.math.clamp(axes.weight, matching.weight.low(), matching.weight.high()));
    if (says(face, "font-stretch")) its.width = @floatCast(std.math.clamp(axes.width, matching.width.low(), matching.width.high()));
    if (says(face, "font-style") and matching.style.axis == .oblique) {
        its.italic = false;
        its.slant = @floatCast(std.math.clamp(axes.slant, matching.style.range.low(), matching.style.range.high()));
    }
    // (The letters are for the size that they are drawn in: CSS Fonts 5 4.2, "a multiplier for glyph outlines and metrics".)
    if (its.size) |size| if (percent(face, "size-adjust")) |by| {
        its.size = @floatCast(size * by);
    };
    // (Most rules set nothing.)
    var stream = css.properties.Stream.init(font_loading.descriptorValue(&face.descriptors.block, "font-variation-settings"));
    var settings: std.ArrayList(platform.FontAxes.Setting) = .empty;
    while (true) {
        const token = stream.next();
        if (token.token_type != .string) break;
        const name = token.stringContents();
        if (name.len != 4) break;
        const setting: platform.FontAxes.Setting = .{ .tag = std.mem.readInt(u32, name[0..4], .big), .value = @floatCast(stream.next().numeric_value orelse break) };
        // The size that the text has goes before the rule's (step 9).
        if (setting.tag != optical_size or axes.size == null) try settings.append(arena, setting);
        if (stream.next().token_type != .comma) break;
    }
    if (settings.items.len == 0) return its;
    try settings.appendSlice(arena, axes.settings);
    its.settings = settings.items;
    return its;
}

const optical_size = std.mem.readInt(u32, "opsz", .big);

/// Whether the rule of `face` says something for `name`. (A FontFace that a script makes says `normal` of what it is not given.)
fn says(face: *const font_loading.Face, name: []const u8) bool {
    const value = font_loading.descriptorValue(&face.descriptors.block, name);
    return value.len != 0 and !std.ascii.eqlIgnoreCase(value, "auto");
}

/// How wide the "0" of `font` is, the one of `face`, where a style with `view` puts the axes of a variable font (GitHub #2385), in ems of the font as it is drawn, and whether that
/// goes by the font size; null for a font without axes, of which `FontMetrics.zero_advance` says it.
pub fn zeroOf(allocator: Allocator, face: *const font_loading.Face, font: *const LoadedFont, matching: *const font_loading.MatchFace, view: css.font_request.View) Allocator.Error!?struct { ems: f64, by_size: bool } {
    const letters = font.letters orelse return null;
    if (!letters.has_axes) return null;
    var room: std.heap.ArenaAllocator = .init(allocator);
    defer room.deinit();
    const axes = try axesIn(room.allocator(), face, matching, try axesOf(room.allocator(), view));
    const units: f64 = @floatFromInt((try letters.at(axes)).of('0') orelse return null);
    return .{ .ems = units / 2048, .by_size = letters.has_sizes };
}

/// Where a style with `view` puts the axes of a variable font (CSS Fonts 4 7.2). The settings are the caller's.
fn axesOf(allocator: Allocator, view: css.font_request.View) Allocator.Error!platform.FontAxes {
    var axes: platform.FontAxes = .{ .weight = view.weight, .width = view.stretch_pct, .size = if (view.takes_size) view.size_px else null };
    switch (view.style) {
        .normal => {},
        // (A font that has no `ital` has the slant of an oblique one: 14 degrees, CSS Fonts 4 2.4.)
        .italic => {
            axes.italic = true;
            axes.slant = 14;
        },
        .oblique => |angle| axes.slant = angle,
    }
    const settings = view.settings orelse return axes;
    const own = try allocator.alloc(platform.FontAxes.Setting, settings.entries.len);
    for (own, settings.entries) |*setting, entry| setting.* = .{ .tag = std.mem.readInt(u32, &entry.tag, .big), .value = if (entry.value == .number) @floatCast(entry.value.number) else 0 };
    axes.settings = own;
    return axes;
}

fn keyOf(asked: Asked) u64 {
    const axes = asked.axes;
    var hasher: std.hash.Wyhash = .init(0);
    for (asked.view.families) |family| switch (family) {
        .named => |named| {
            hasher.update(named.name);
            hasher.update("\x00");
        },
        // (What no font before it has is shown in this one, and a layout keeps that with the record.)
        .generic => |generic| {
            hasher.update(&.{ 1, @backingInt(generic) });
            if (generic.isEverywhere()) break;
        },
    };
    for ([_]f32{ axes.weight, axes.width, axes.slant }) |number| hasher.update(std.mem.asBytes(&number));
    hasher.update(&.{ @intFromBool(axes.italic), @backingInt(std.meta.activeTag(asked.view.style)), @intFromBool(axes.size == null), @intFromBool(asked.ligatures), @intFromBool(asked.combines) });
    for (axes.settings) |setting| {
        hasher.update(std.mem.asBytes(&setting.tag));
        hasher.update(std.mem.asBytes(&setting.value));
    }
    for (asked.features) |feature| {
        hasher.update(std.mem.asBytes(&feature.tag));
        hasher.update(std.mem.asBytes(&feature.value));
    }
    if (asked.language != 0) hasher.update(std.mem.asBytes(&asked.language));
    if (asked.goes_down) hasher.update("down");
    const alternates = asked.style.get(.font_variant_alternates);
    if (alternates == .text) hasher.update(alternates.text.bytes);
    return hasher.final();
}

/// Faces of `families` came or went in `set`, the fonts of `document` (null: any may have): the layout reads the styles again that have other fonts now, and no other.
/// How many elements they are. (A face of one weight is for the texts of that weight, and not for all that name its family.)
pub fn moved(set: *Set, document: *NodeBase, families: ?[]const []const u8) usize {
    const instance = document.registeredInstance() orelse return 0;
    if (!refcount.layoutWatched(instance)) return 0;
    const tell = hooks.layoutChanged() orelse return 0;
    const work_counts = @import("../work_counts.zig");
    work_counts.add(.font_walks);
    var told: usize = 0;
    var asked: Moved = .{ .set = set, .families = families };
    var walk = @import("../tree_helpers.zig").ShadowIncludingWalk.init(document);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE or !node.child_facts.styled) continue;
        const state = element_style.existingOfNode(node) orelse continue;
        var is_moved = false;
        if (state.cached) |cached| if (asked.isMoved(cached.style)) {
            state.layout.own = true;
            is_moved = true;
        };
        for (state.pseudo.items) |*pseudo| if (asked.isMoved(pseudo.cached.style)) {
            state.layout.markPseudo(pseudo.name);
            is_moved = true;
        };
        if (!is_moved) continue;
        _ = tell(instance, node.registeredInstance() orelse continue, .style, null);
        work_counts.add(.font_tells);
        told += 1;
    }
    return told;
}

/// Which styles have other fonts than before faces of `families` came or went.
const Moved = struct {
    set: *Set,
    families: ?[]const []const u8,
    /// What was found of the styles before. Most elements have the fonts of their parent, in the same part of their styles (css.computed_groups).
    known: [16]struct { fonts: Fonts = @splat(null), is_spaced: bool = false, is_moved: bool = false } = @splat(.{}),
    oldest: usize = 0,

    /// The parts of a style that say what its fonts are.
    const Fonts = [font_groups.len]?*const anyopaque;

    const font_groups = groups: {
        var is_one: [css.computed_style.groups.count]bool = @splat(false);
        // (Of `letter-spacing` only whether there is any, `is_spaced`: its part has the colors.)
        for (longhands) |longhand| if (longhand != .letter_spacing) {
            is_one[css.computed_style.groups.location[@backingInt(longhand)].group] = true;
        };
        var some: []const u8 = &.{};
        for (is_one, 0..) |is, group| if (is) {
            some = some ++ .{group};
        };
        break :groups some[0..some.len].*;
    };

    fn isMoved(self: *Moved, style: *const ComputedStyle) bool {
        var fonts: Fonts = undefined;
        for (font_groups, &fonts) |group, *font| font.* = style.slots[group];
        const is_spaced = isSpaced(style);
        for (&self.known) |*known| if (std.meta.eql(known.fonts, fonts) and known.is_spaced == is_spaced) return known.is_moved;
        const is_moved = self.names(style) and self.hasOthers(style);
        self.known[self.oldest] = .{ .fonts = fonts, .is_spaced = is_spaced, .is_moved = is_moved };
        self.oldest = (self.oldest + 1) % self.known.len;
        return is_moved;
    }

    /// Whether the list of `style` names one of the families.
    fn names(self: *const Moved, style: *const ComputedStyle) bool {
        const families = self.families orelse return true;
        const value = style.get(.font_family);
        if (value != .font_family) return false;
        for (value.font_family.items) |item| switch (item) {
            .named => |named| for (families) |family| if (@import("infra").unicode_case.eqlFold(named.name, family)) return true,
            .generic => {},
        };
        return false;
    }

    /// Whether what a text in `style` gets is another one now. (Without memory for it, and where nobody had asked before, it is.)
    fn hasOthers(self: *const Moved, style: *const ComputedStyle) bool {
        const view = css.font_request.fromComputed(style) orelse return true;
        const axes = axesOf(self.set.allocator, view) catch return true;
        defer self.set.allocator.free(axes.settings);
        const features = font_features.of(self.set.allocator, style) catch return true;
        defer self.set.allocator.free(features);
        // (The narrow letters of a combined text are others when the fonts are.)
        const entry = entryOf(self.set, .{ .view = view, .axes = axes, .ligatures = takesLigatures(style), .features = features, .combines = false, .style = style, .goes_down = asksDown(style, features) }) catch return true;
        return entry.changed == self.set.fonts_version;
    }
};
