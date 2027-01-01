//! The operator dictionary of MathML Core (Appendix B, specs/w3c/mathml-core.md): what an `<mo>` is by what is in it and by where it stands, and which way it grows.
//!
//! The tables are the specification's own, Figures 24, 25, 26 and 28, with ranges that touch one another as one: 725 entries, and 246 characters that grow along the line.

const std = @import("std");
const platform = @import("platform");

const Form = platform.LayoutMath.Form;

/// "The dictionary-based attributes" of an operator (3.2.4.2), its spaces in em.
pub const Properties = struct {
    lspace: f64,
    rspace: f64,
    stretchy: bool = false,
    symmetric: bool = false,
    largeop: bool = false,
    movablelimits: bool = false,
};

const Category = enum {
    default,
    force_default,
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    L,
    M,

    /// Figure 26.
    fn properties(self: Category) Properties {
        const thick = 0.2777777777777778;
        const medium = 0.2222222222222222;
        const thin = 0.16666666666666666;
        return switch (self) {
            .default, .force_default => .{ .lspace = thick, .rspace = thick },
            .A => .{ .lspace = thick, .rspace = thick, .stretchy = true },
            .B => .{ .lspace = medium, .rspace = medium },
            .C => .{ .lspace = thin, .rspace = thin },
            .D, .E, .K => .{ .lspace = 0, .rspace = 0 },
            .F, .G => .{ .lspace = 0, .rspace = 0, .stretchy = true, .symmetric = true },
            .H => .{ .lspace = thin, .rspace = thin, .symmetric = true, .largeop = true },
            .I => .{ .lspace = 0, .rspace = 0, .stretchy = true },
            .J => .{ .lspace = thin, .rspace = thin, .symmetric = true, .largeop = true, .movablelimits = true },
            .L => .{ .lspace = thin, .rspace = 0 },
            .M => .{ .lspace = 0, .rspace = thin },
        };
    }
};

const Range = struct { u16, u16 };

/// Figure 25.
const dictionary = [_]struct { form: Form, category: Category, ranges: []const Range }{
    .{ .form = .infix, .category = .A, .ranges = &.{
        .{ 0x2190, 0x2195 }, .{ 0x219A, 0x21AE }, .{ 0x21B0, 0x21B5 }, .{ 0x21B9, 0x21B9 }, .{ 0x21BC, 0x21D5 }, .{ 0x21DA, 0x21F0 }, .{ 0x21F3, 0x21FF },
        .{ 0x2794, 0x2794 }, .{ 0x2799, 0x2799 }, .{ 0x279B, 0x27A1 }, .{ 0x27A5, 0x27A6 }, .{ 0x27A8, 0x27AF }, .{ 0x27B1, 0x27B1 }, .{ 0x27B3, 0x27B3 },
        .{ 0x27B5, 0x27B5 }, .{ 0x27B8, 0x27B8 }, .{ 0x27BA, 0x27BE }, .{ 0x27F0, 0x27F1 }, .{ 0x27F4, 0x27FF }, .{ 0x2900, 0x2920 }, .{ 0x2934, 0x2937 },
        .{ 0x2942, 0x2975 }, .{ 0x297C, 0x297F }, .{ 0x2B04, 0x2B07 }, .{ 0x2B0C, 0x2B11 }, .{ 0x2B30, 0x2B3E }, .{ 0x2B40, 0x2B4C }, .{ 0x2B60, 0x2B65 },
        .{ 0x2B6A, 0x2B6D }, .{ 0x2B70, 0x2B73 }, .{ 0x2B7A, 0x2B7D }, .{ 0x2B80, 0x2B87 }, .{ 0x2B95, 0x2B95 }, .{ 0x2BA0, 0x2BAF }, .{ 0x2BB8, 0x2BB8 },
    } },
    .{ .form = .infix, .category = .B, .ranges = &.{
        .{ 0x2B, 0x2B },     .{ 0x2D, 0x2D },     .{ 0xB1, 0xB1 },     .{ 0xF7, 0xF7 },     .{ 0x322, 0x322 },   .{ 0x2044, 0x2044 }, .{ 0x2212, 0x2216 }, .{ 0x2227, 0x222A },
        .{ 0x2236, 0x2236 }, .{ 0x2238, 0x2238 }, .{ 0x228C, 0x228E }, .{ 0x2293, 0x2296 }, .{ 0x2298, 0x2298 }, .{ 0x229D, 0x229F }, .{ 0x22BB, 0x22BD }, .{ 0x22CE, 0x22CF },
        .{ 0x22D2, 0x22D3 }, .{ 0x2795, 0x2797 }, .{ 0x29B8, 0x29B8 }, .{ 0x29BC, 0x29BC }, .{ 0x29C4, 0x29C5 }, .{ 0x29F5, 0x29FB }, .{ 0x2A1F, 0x2A2E }, .{ 0x2A38, 0x2A3A },
        .{ 0x2A3E, 0x2A3E }, .{ 0x2A40, 0x2A4F }, .{ 0x2A51, 0x2A63 }, .{ 0x2ADB, 0x2ADB }, .{ 0x2AF6, 0x2AF6 }, .{ 0x2AFB, 0x2AFB }, .{ 0x2AFD, 0x2AFD },
    } },
    .{
        .form = .infix,
        .category = .C,
        .ranges = &.{
            .{ 0x25, 0x25 },     .{ 0x2A, 0x2A },     .{ 0x2E, 0x2E },     .{ 0x3F, 0x40 },     .{ 0x5E, 0x5E },     .{ 0xB7, 0xB7 },     .{ 0xD7, 0xD7 },     .{ 0x323, 0x323 },   .{ 0x32E, 0x32E },
            .{ 0x2022, 0x2022 }, .{ 0x2043, 0x2043 }, .{ 0x2217, 0x2219 }, .{ 0x223F, 0x2240 }, .{ 0x2297, 0x2297 }, .{ 0x2299, 0x229B }, .{ 0x22A0, 0x22A1 }, .{ 0x22BA, 0x22BA }, .{ 0x22C4, 0x22C7 },
            .{ 0x22C9, 0x22CC }, .{ 0x2305, 0x2306 }, .{ 0x27CB, 0x27CB }, .{ 0x27CD, 0x27CD }, .{ 0x29C6, 0x29C8 }, .{ 0x29D4, 0x29D7 }, .{ 0x29E2, 0x29E2 }, .{ 0x2A1D, 0x2A1E }, .{ 0x2A2F, 0x2A37 },
            .{ 0x2A3B, 0x2A3D }, .{ 0x2A3F, 0x2A3F }, .{ 0x2A50, 0x2A50 }, .{ 0x2A64, 0x2A65 }, .{ 0x2ADC, 0x2ADD }, .{ 0x2AFE, 0x2AFE },
        },
    },
    .{ .form = .prefix, .category = .D, .ranges = &.{
        .{ 0x21, 0x21 },     .{ 0x2B, 0x2B },     .{ 0x2D, 0x2D },     .{ 0xAC, 0xAC },     .{ 0xB1, 0xB1 },     .{ 0x331, 0x331 },   .{ 0x2018, 0x2018 }, .{ 0x201C, 0x201C },
        .{ 0x2200, 0x2201 }, .{ 0x2203, 0x2204 }, .{ 0x2207, 0x2207 }, .{ 0x2212, 0x2213 }, .{ 0x221F, 0x2222 }, .{ 0x2234, 0x2235 }, .{ 0x223C, 0x223C }, .{ 0x22BE, 0x22BF },
        .{ 0x2310, 0x2310 }, .{ 0x2319, 0x2319 }, .{ 0x2795, 0x2796 }, .{ 0x27C0, 0x27C0 }, .{ 0x299B, 0x29AF }, .{ 0x2AEC, 0x2AED },
    } },
    .{ .form = .postfix, .category = .E, .ranges = &.{
        .{ 0x21, 0x22 },     .{ 0x25, 0x27 },     .{ 0x60, 0x60 },     .{ 0xA8, 0xA8 },   .{ 0xB0, 0xB0 },   .{ 0xB2, 0xB4 },   .{ 0xB8, 0xB9 },     .{ 0x2CA, 0x2CB },   .{ 0x2D8, 0x2DA },
        .{ 0x2DD, 0x2DD },   .{ 0x311, 0x311 },   .{ 0x320, 0x320 },   .{ 0x325, 0x325 }, .{ 0x327, 0x327 }, .{ 0x331, 0x331 }, .{ 0x2019, 0x201B }, .{ 0x201D, 0x201F }, .{ 0x2032, 0x2037 },
        .{ 0x2057, 0x2057 }, .{ 0x20DB, 0x20DC }, .{ 0x23CD, 0x23CD },
    } },
    .{ .form = .prefix, .category = .F, .ranges = &.{
        .{ 0x28, 0x28 },     .{ 0x5B, 0x5B },     .{ 0x7B, 0x7C },     .{ 0x2016, 0x2016 }, .{ 0x2308, 0x2308 }, .{ 0x230A, 0x230A }, .{ 0x2329, 0x2329 }, .{ 0x2772, 0x2772 },
        .{ 0x27E6, 0x27E6 }, .{ 0x27E8, 0x27E8 }, .{ 0x27EA, 0x27EA }, .{ 0x27EC, 0x27EC }, .{ 0x27EE, 0x27EE }, .{ 0x2980, 0x2980 }, .{ 0x2983, 0x2983 }, .{ 0x2985, 0x2985 },
        .{ 0x2987, 0x2987 }, .{ 0x2989, 0x2989 }, .{ 0x298B, 0x298B }, .{ 0x298D, 0x298D }, .{ 0x298F, 0x298F }, .{ 0x2991, 0x2991 }, .{ 0x2993, 0x2993 }, .{ 0x2995, 0x2995 },
        .{ 0x2997, 0x2997 }, .{ 0x2999, 0x2999 }, .{ 0x29D8, 0x29D8 }, .{ 0x29DA, 0x29DA }, .{ 0x29FC, 0x29FC },
    } },
    .{ .form = .postfix, .category = .G, .ranges = &.{
        .{ 0x29, 0x29 },     .{ 0x5D, 0x5D },     .{ 0x7C, 0x7D },     .{ 0x2016, 0x2016 }, .{ 0x2309, 0x2309 }, .{ 0x230B, 0x230B }, .{ 0x232A, 0x232A }, .{ 0x2773, 0x2773 },
        .{ 0x27E7, 0x27E7 }, .{ 0x27E9, 0x27E9 }, .{ 0x27EB, 0x27EB }, .{ 0x27ED, 0x27ED }, .{ 0x27EF, 0x27EF }, .{ 0x2980, 0x2980 }, .{ 0x2984, 0x2984 }, .{ 0x2986, 0x2986 },
        .{ 0x2988, 0x2988 }, .{ 0x298A, 0x298A }, .{ 0x298C, 0x298C }, .{ 0x298E, 0x298E }, .{ 0x2990, 0x2990 }, .{ 0x2992, 0x2992 }, .{ 0x2994, 0x2994 }, .{ 0x2996, 0x2996 },
        .{ 0x2998, 0x2999 }, .{ 0x29D9, 0x29D9 }, .{ 0x29DB, 0x29DB }, .{ 0x29FD, 0x29FD },
    } },
    .{ .form = .prefix, .category = .H, .ranges = &.{
        .{ 0x222B, 0x2233 }, .{ 0x2A0B, 0x2A1C },
    } },
    .{ .form = .postfix, .category = .I, .ranges = &.{
        .{ 0x5E, 0x5F },   .{ 0x7E, 0x7E },     .{ 0xAF, 0xAF },     .{ 0x2C6, 0x2C7 },   .{ 0x2C9, 0x2C9 },   .{ 0x2CD, 0x2CD }, .{ 0x2DC, 0x2DC }, .{ 0x2F7, 0x2F7 },
        .{ 0x302, 0x302 }, .{ 0x203E, 0x203E }, .{ 0x2322, 0x2323 }, .{ 0x23B4, 0x23B5 }, .{ 0x23DC, 0x23E1 },
    } },
    .{ .form = .prefix, .category = .J, .ranges = &.{
        .{ 0x220F, 0x2211 }, .{ 0x22C0, 0x22C3 }, .{ 0x2A00, 0x2A0A }, .{ 0x2A1D, 0x2A1E }, .{ 0x2AFC, 0x2AFC }, .{ 0x2AFF, 0x2AFF },
    } },
    .{ .form = .infix, .category = .K, .ranges = &.{
        .{ 0x2F, 0x2F }, .{ 0x5C, 0x5C }, .{ 0x5F, 0x5F }, .{ 0x2061, 0x2064 }, .{ 0x2206, 0x2206 },
    } },
    .{ .form = .prefix, .category = .L, .ranges = &.{
        .{ 0x2145, 0x2146 }, .{ 0x2202, 0x2202 }, .{ 0x221A, 0x221C },
    } },
    .{ .form = .infix, .category = .M, .ranges = &.{
        .{ 0x2C, 0x2C }, .{ 0x3A, 0x3B },
    } },
};

/// Figure 24: `Operators_2_ascii_chars`.
const pairs = [_]*const [2]u8{ "!!", "!=", "&&", "**", "*=", "++", "+=", "--", "-=", "->", "//", "/=", ":=", "<=", "<>", "==", ">=", "||" };

/// Figure 28, but for the two that no u16 is.
const along_the_line = [_]Range{
    .{ 0x3D, 0x3D },     .{ 0x5E, 0x5F },     .{ 0x7E, 0x7E },     .{ 0xAF, 0xAF },     .{ 0x2C6, 0x2C7 },   .{ 0x2C9, 0x2C9 },   .{ 0x2CD, 0x2CD },   .{ 0x2DC, 0x2DC },   .{ 0x2F7, 0x2F7 },
    .{ 0x302, 0x302 },   .{ 0x332, 0x332 },   .{ 0x203E, 0x203E }, .{ 0x20D0, 0x20D1 }, .{ 0x20D6, 0x20D7 }, .{ 0x20E1, 0x20E1 }, .{ 0x2190, 0x2190 }, .{ 0x2192, 0x2192 }, .{ 0x2194, 0x2194 },
    .{ 0x2198, 0x219E }, .{ 0x21A0, 0x21A0 }, .{ 0x21A2, 0x21A4 }, .{ 0x21A6, 0x21A6 }, .{ 0x21A9, 0x21AE }, .{ 0x21B4, 0x21B4 }, .{ 0x21B9, 0x21B9 }, .{ 0x21BC, 0x21BD }, .{ 0x21C0, 0x21C1 },
    .{ 0x21C4, 0x21C4 }, .{ 0x21C6, 0x21C7 }, .{ 0x21C9, 0x21C9 }, .{ 0x21CB, 0x21D0 }, .{ 0x21D2, 0x21D2 }, .{ 0x21D4, 0x21D4 }, .{ 0x21DA, 0x21DD }, .{ 0x21E0, 0x21E0 }, .{ 0x21E2, 0x21E2 },
    .{ 0x21E4, 0x21E6 }, .{ 0x21E8, 0x21E8 }, .{ 0x21F0, 0x21F0 }, .{ 0x21F4, 0x21F4 }, .{ 0x21F6, 0x21FF }, .{ 0x2322, 0x2323 }, .{ 0x23B4, 0x23B5 }, .{ 0x23DC, 0x23E1 }, .{ 0x2500, 0x2500 },
    .{ 0x2794, 0x2794 }, .{ 0x2799, 0x2799 }, .{ 0x279B, 0x27A1 }, .{ 0x27A5, 0x27A6 }, .{ 0x27A8, 0x27AF }, .{ 0x27B1, 0x27B1 }, .{ 0x27B3, 0x27B3 }, .{ 0x27B5, 0x27B5 }, .{ 0x27B8, 0x27B8 },
    .{ 0x27BA, 0x27BE }, .{ 0x27F4, 0x27FF }, .{ 0x2900, 0x2907 }, .{ 0x290C, 0x2911 }, .{ 0x2914, 0x2920 }, .{ 0x2942, 0x2948 }, .{ 0x294A, 0x294B }, .{ 0x294E, 0x294E }, .{ 0x2950, 0x2950 },
    .{ 0x2952, 0x2953 }, .{ 0x2956, 0x2957 }, .{ 0x295A, 0x295B }, .{ 0x295E, 0x295F }, .{ 0x2962, 0x2962 }, .{ 0x2964, 0x2964 }, .{ 0x2966, 0x296D }, .{ 0x2970, 0x2975 }, .{ 0x297C, 0x297D },
    .{ 0x2B04, 0x2B05 }, .{ 0x2B0C, 0x2B0C }, .{ 0x2B30, 0x2B3E }, .{ 0x2B40, 0x2B4C }, .{ 0x2B60, 0x2B60 }, .{ 0x2B62, 0x2B62 }, .{ 0x2B64, 0x2B64 }, .{ 0x2B6A, 0x2B6A }, .{ 0x2B6C, 0x2B6C },
    .{ 0x2B70, 0x2B70 }, .{ 0x2B72, 0x2B72 }, .{ 0x2B7A, 0x2B7A }, .{ 0x2B7C, 0x2B7C }, .{ 0x2B80, 0x2B80 }, .{ 0x2B82, 0x2B82 }, .{ 0x2B84, 0x2B84 }, .{ 0x2B86, 0x2B86 }, .{ 0x2B95, 0x2B95 },
    .{ 0xFE35, 0xFE38 },
};

fn has(ranges: []const Range, character: u21) bool {
    var from: usize = 0;
    var to = ranges.len;
    while (from < to) {
        const middle = from + (to - from) / 2;
        const first, const last = ranges[middle];
        if (character < first) to = middle else if (character > last) from = middle + 1 else return true;
    }
    return false;
}

/// "The algorithm to determine the category of an operator": of `content` in `form`.
fn categoryOf(content: []const u8, form: Form) Category {
    // 1 and 2.
    // utf-8: one with half of a pair in it is in no dictionary.
    const view = std.unicode.Utf8View.init(content) catch return .default;
    var each = view.iterator();
    const first = each.nextCodepoint() orelse return .default;
    const second = each.nextCodepoint();
    if (each.nextCodepoint() != null) return .default;
    const character: u21 = if (second) |behind| found: {
        // (Two characters that are two pairs of surrogates are four long.)
        if (first > 0xFFFF or behind > 0xFFFF) return .default;
        if (behind == 0x338 or behind == 0x20D2) break :found first;
        for (pairs, 0x320..) |pair, own| if (pair[0] == first and pair[1] == behind) break :found @intCast(own);
        return .default;
    } else found: {
        if (first == 0x1EEF0 or first == 0x1EEF1) return if (form == .postfix) .I else .default;
        if (first >= 0x320 and first <= 0x3FF) return .default;
        break :found first;
    };
    // 3.
    if (form == .infix and (character == 0x7C or character == 0x223C)) return .force_default;
    for (&dictionary) |*row| if (row.form == form and has(row.ranges, character)) return row.category;
    return .default;
}

/// "The algorithm for determining the properties of an embellished operator", steps 3 to 5: of the text `content` in `form`, which the element said itself or not.
pub fn propertiesOf(content: []const u8, form: Form, is_said: bool) Properties {
    var category = categoryOf(content, form);
    if (category == .default and !is_said) for ([_]Form{ .infix, .postfix, .prefix }) |other| {
        category = categoryOf(content, other);
        if (category != .default) break;
    };
    return category.properties();
}

/// Whether the "intrinsic stretch axis" of `character` is the inline one.
pub fn growsAlong(character: u21) bool {
    return has(&along_the_line, character) or character == 0x1EEF0 or character == 0x1EEF1;
}

const testing = std.testing;

test "an operator has the spaces and the properties of its category, by its form or by the first other one that the dictionary has" {
    const thick = 0.2777777777777778;
    const medium = 0.2222222222222222;
    const thin = 0.16666666666666666;
    try testing.expectEqual(Properties{ .lspace = medium, .rspace = medium }, propertiesOf("+", .infix, false));
    try testing.expectEqual(Properties{ .lspace = 0, .rspace = 0 }, propertiesOf("+", .prefix, false));
    try testing.expectEqual(Properties{ .lspace = 0, .rspace = 0, .stretchy = true, .symmetric = true }, propertiesOf("(", .prefix, false));
    // It has no infix form in there, nor a postfix one.
    try testing.expectEqual(propertiesOf("(", .prefix, false), propertiesOf("(", .infix, false));
    try testing.expectEqual(Properties{ .lspace = thick, .rspace = thick }, propertiesOf("(", .infix, true));
    try testing.expectEqual(Properties{ .lspace = thick, .rspace = thick }, propertiesOf("|", .infix, false));
    try testing.expectEqual(Properties{ .lspace = thin, .rspace = thin, .symmetric = true, .largeop = true, .movablelimits = true }, propertiesOf("\u{2211}", .prefix, false));
    try testing.expectEqual(Properties{ .lspace = thin, .rspace = thin, .symmetric = true, .largeop = true }, propertiesOf("\u{222B}", .infix, false));
    try testing.expectEqual(Properties{ .lspace = 0, .rspace = thin }, propertiesOf(",", .infix, false));
    try testing.expectEqual(Properties{ .lspace = thin, .rspace = 0 }, propertiesOf("\u{2202}", .prefix, false));
    // `!=`, which is U+0321 in the table, and a sign with a line through it.
    try testing.expectEqual(Properties{ .lspace = thick, .rspace = thick }, propertiesOf("!=", .infix, false));
    try testing.expectEqual(Properties{ .lspace = medium, .rspace = medium }, propertiesOf("&&", .infix, false));
    try testing.expectEqual(Properties{ .lspace = thin, .rspace = thin }, propertiesOf("\u{223F}", .infix, false));
    try testing.expectEqual(propertiesOf("\u{2192}", .infix, false), propertiesOf("\u{2192}\u{338}", .infix, false));
    try testing.expectEqual(Properties{ .lspace = 0, .rspace = 0, .stretchy = true }, propertiesOf("\u{1EEF0}", .postfix, false));
    for ([_][]const u8{ "", "abc", "lim", "\u{322}", "\u{1D465}" }) |none| try testing.expectEqual(Properties{ .lspace = thick, .rspace = thick }, propertiesOf(none, .infix, false));
    var entries: usize = 0;
    for (&dictionary) |*row| for (row.ranges) |range| {
        entries += range[1] - range[0] + 1;
    };
    try testing.expectEqual(725 + 1, entries);
}

test "arrows, bars and braces over a formula grow along the line, and everything else across it" {
    for ([_]u21{ '=', '^', '_', 0xAF, 0x203E, 0x2192, 0x23DE, 0x23DF, 0xFE37, 0x1EEF1 }) |own| try testing.expect(growsAlong(own));
    for ([_]u21{ '(', '|', 0x2191, 0x2211, 0x222B, 0x221A, 'x' }) |own| try testing.expect(!growsAlong(own));
}
