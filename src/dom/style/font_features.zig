//! The features that a style asks its fonts for (CSS Fonts 4 7.2, "feature and variation precedence"): what the rule of the font says, then the `font-variant` properties and `font-kerning`, then
//! `font-feature-settings`. The last one of a name counts.
//!
//! What a text has without asking - its ligatures and the space between two letters - is the font readers' to know (platform/kit/sfnt). A page that says nothing of this pays a look at nine values.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const font_loading = @import("font_loading.zig");
const hooks = @import("hooks.zig");
const Rule = @import("rules.zig").Rule;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Feature = platform.FontFeature;
const Block = css.font_feature_values.Block;

/// The longhands that say something of it, beside `font-feature-settings`.
pub const longhands = [_]css.properties.Longhand{
    .font_variant_ligatures, .font_variant_caps, .font_variant_alternates, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning,
};

fn named(comptime name: *const [4]u8, value: u32) Feature {
    return .{ .tag = comptime std.mem.readInt(u32, name, .big), .value = value };
}

/// What each word of the properties asks for (6.4 to 6.10).
const words = std.StaticStringMap([]const Feature).initComptime(.{
    .{ "common-ligatures", &[_]Feature{ named("liga", 1), named("clig", 1) } },
    .{ "no-common-ligatures", &[_]Feature{ named("liga", 0), named("clig", 0) } },
    .{ "discretionary-ligatures", &[_]Feature{named("dlig", 1)} },
    .{ "no-discretionary-ligatures", &[_]Feature{named("dlig", 0)} },
    .{ "historical-ligatures", &[_]Feature{named("hlig", 1)} },
    .{ "no-historical-ligatures", &[_]Feature{named("hlig", 0)} },
    .{ "contextual", &[_]Feature{named("calt", 1)} },
    .{ "no-contextual", &[_]Feature{named("calt", 0)} },
    .{ "small-caps", &[_]Feature{named("smcp", 1)} },
    .{ "all-small-caps", &[_]Feature{ named("c2sc", 1), named("smcp", 1) } },
    .{ "petite-caps", &[_]Feature{named("pcap", 1)} },
    .{ "all-petite-caps", &[_]Feature{ named("c2pc", 1), named("pcap", 1) } },
    .{ "unicase", &[_]Feature{named("unic", 1)} },
    .{ "titling-caps", &[_]Feature{named("titl", 1)} },
    .{ "historical-forms", &[_]Feature{named("hist", 1)} },
    .{ "lining-nums", &[_]Feature{named("lnum", 1)} },
    .{ "oldstyle-nums", &[_]Feature{named("onum", 1)} },
    .{ "proportional-nums", &[_]Feature{named("pnum", 1)} },
    .{ "tabular-nums", &[_]Feature{named("tnum", 1)} },
    .{ "diagonal-fractions", &[_]Feature{named("frac", 1)} },
    .{ "stacked-fractions", &[_]Feature{named("afrc", 1)} },
    .{ "ordinal", &[_]Feature{named("ordn", 1)} },
    .{ "slashed-zero", &[_]Feature{named("zero", 1)} },
    .{ "jis78", &[_]Feature{named("jp78", 1)} },
    .{ "jis83", &[_]Feature{named("jp83", 1)} },
    .{ "jis90", &[_]Feature{named("jp90", 1)} },
    .{ "jis04", &[_]Feature{named("jp04", 1)} },
    .{ "simplified", &[_]Feature{named("smpl", 1)} },
    .{ "traditional", &[_]Feature{named("trad", 1)} },
    .{ "full-width", &[_]Feature{named("fwid", 1)} },
    .{ "proportional-width", &[_]Feature{named("pwid", 1)} },
    .{ "ruby", &[_]Feature{named("ruby", 1)} },
    .{ "sub", &[_]Feature{named("subs", 1)} },
    .{ "super", &[_]Feature{named("sups", 1)} },
});

/// Whether `style` asks for anything.
pub fn asks(style: *const ComputedStyle) bool {
    for (longhands) |longhand| {
        const value = style.get(longhand);
        if (value != .keyword or (value.keyword != .normal and value.keyword != .auto)) return true;
    }
    const settings = style.get(.font_feature_settings);
    return settings == .font_settings and settings.font_settings.entries.len != 0;
}

/// Those of a text in `style`, but for the names of `font-variant-alternates`, which are each family's (`alternatesOf`). OWNED.
pub fn of(allocator: Allocator, style: *const ComputedStyle) Allocator.Error![]Feature {
    var all: std.ArrayList(Feature) = .empty;
    errdefer all.deinit(allocator);
    if (!asks(style)) return all.items;
    for (longhands) |longhand| switch (style.get(longhand)) {
        .keyword => |keyword| if (keyword == .none) switch (longhand) {
            .font_variant_ligatures => try all.appendSlice(allocator, &.{ named("liga", 0), named("clig", 0), named("dlig", 0), named("hlig", 0), named("calt", 0) }),
            .font_kerning => try all.append(allocator, named("kern", 0)),
            else => {},
        },
        .text => |text| {
            var each = std.mem.tokenizeScalar(u8, text.bytes, ' ');
            while (each.next()) |word| if (words.get(word)) |features| try all.appendSlice(allocator, features);
        },
        else => {},
    };
    const settings = style.get(.font_feature_settings);
    if (settings == .font_settings) for (settings.font_settings.entries) |entry| {
        const value: f64 = if (entry.value == .number) entry.value.number else 1;
        try all.append(allocator, .{ .tag = std.mem.readInt(u32, &entry.tag, .big), .value = std.math.lossyCast(u32, value) });
    };
    return all.toOwnedSlice(allocator);
}

/// `features` with what the rule of `face` says before them (its `font-feature-settings`), and with what `style` asks for by a name that the rules of `document` give a number in `family`
/// (6.8 and 6.9). `features` itself where there is nothing of either.
pub fn withRules(arena: Allocator, features: []const Feature, face: *const font_loading.Face, style: *const ComputedStyle, document: ?*runtime.Instance, family: []const u8) Allocator.Error![]const Feature {
    var all: std.ArrayList(Feature) = .empty;
    var stream = css.properties.Stream.init(font_loading.descriptorValue(&face.descriptors.block, "font-feature-settings"));
    while (true) {
        const token = stream.next();
        if (token.token_type != .string) break;
        const name = token.stringContents();
        if (name.len != 4) break;
        var value: u32 = 1;
        const next = stream.peek();
        if (next.numeric_value) |number| {
            value = std.math.lossyCast(u32, number);
            _ = stream.next();
        } else if (next.token_type == .ident) {
            value = @intFromBool(!std.ascii.eqlIgnoreCase(next.value, "off"));
            _ = stream.next();
        }
        try all.append(arena, .{ .tag = std.mem.readInt(u32, name[0..4], .big), .value = value });
        if (stream.next().token_type != .comma) break;
    }
    const alternates = style.get(.font_variant_alternates);
    if (alternates == .text and document != null and std.mem.indexOfScalar(u8, alternates.text.bytes, '(') != null) try alternatesOf(arena, alternates.text.bytes, document.?, family, &all);
    if (all.items.len == 0) return features;
    try all.appendSlice(arena, features);
    return all.items;
}

/// `text`, a computed `font-variant-alternates` as it is written: "stylistic(one) styleset(two, three)".
fn alternatesOf(arena: Allocator, text: []const u8, document: *runtime.Instance, family: []const u8, all: *std.ArrayList(Feature)) Allocator.Error!void {
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, '(')) |open| {
        const close = std.mem.indexOfScalarPos(u8, text, open, ')') orelse return;
        const begin = if (std.mem.lastIndexOfScalar(u8, text[at..open], ' ')) |space| at + space + 1 else at;
        at = close + 1;
        const block = Block.parse(text[begin..open]) orelse continue;
        var names = std.mem.tokenizeAny(u8, text[open + 1 .. close], ", ");
        while (names.next()) |escaped| {
            const name = try css.tokenizer.decode(arena, escaped);
            const numbers = try numbersOf(document, family, block, name, arena) orelse continue;
            if (numbers.len == 0) continue;
            switch (block) {
                .stylistic => try all.append(arena, named("salt", numbers[0])),
                .swash => try all.appendSlice(arena, &.{ named("swsh", numbers[0]), named("cswh", numbers[0]) }),
                .ornaments => try all.append(arena, named("ornm", numbers[0])),
                .annotation => try all.append(arena, named("nalt", numbers[0])),
                .styleset => for (numbers) |number| if (number >= 1 and number <= 99) try all.append(arena, numbered("ss", number, 1)),
                .character_variant => if (numbers[0] >= 1 and numbers[0] <= 99) try all.append(arena, numbered("cv", numbers[0], if (numbers.len > 1) numbers[1] else 1)),
            }
        }
    }
}

fn numbered(begin: *const [2]u8, number: u32, value: u32) Feature {
    const tag = [4]u8{ begin[0], begin[1], '0' + @as(u8, @intCast(number / 10)), '0' + @as(u8, @intCast(number % 10)) };
    return .{ .tag = std.mem.readInt(u32, &tag, .big), .value = value };
}

/// What the last `@font-feature-values` rule for `family`, of the strongest cascade layer (Cascade 5 6.4), says of `name` in its block. (Into `arena`: a rule is a script's to change.)
fn numbersOf(document: *runtime.Instance, family: []const u8, block: Block, name: []const u8, arena: Allocator) Allocator.Error!?[]const u32 {
    const Find = struct {
        family: []const u8,
        block: Block,
        name: []const u8,
        found: ?[]const u32 = null,
        layer: u16 = 0,

        fn visit(context: *anyopaque, rule: *Rule, layer: u16) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            if (rule.data != .font_feature_values) return;
            const its = &rule.data.font_feature_values.descriptors;
            const is_for = for (its.font_families.items) |one| {
                if (one == .named and std.ascii.eqlIgnoreCase(one.named.name, self.family)) break true;
            } else false;
            if (is_for and layer >= self.layer) if (its.map(self.block).get(self.name)) |numbers| {
                self.found = numbers;
                self.layer = layer;
            };
        }
    };
    var find: Find = .{ .family = family, .block = block, .name = name };
    hooks.visitFeatureValues(document, &find, Find.visit) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    return if (find.found) |numbers| try arena.dupe(u32, numbers) else null;
}
