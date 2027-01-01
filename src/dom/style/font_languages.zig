//! Which of a font's own rules for languages a text has (OpenType 1.9.1, "Language system tags"): a font may have one form of a letter for Serbian and another one for Russian, and no "fi" in one for
//! Turkish, where the i would lose its dot (CSS Fonts 4 7.1, "language-specific display"). The language is the text's, or what `font-language-override` says (CSS Fonts 4 6.13).
//!
//! The tags are those of OpenType's registry, for the languages that fonts have rules for. Any other language of three letters has those for its tag, in capitals.

const std = @import("std");
const css = @import("css");

const Language = struct { []const u8, [2]?*const [4]u8 };

fn one(tag: *const [4]u8) [2]?*const [4]u8 {
    return .{ tag, null };
}

/// By the primary subtag (BCP 47).
const registry = std.StaticStringMap([2]?*const [4]u8).initComptime([_]Language{
    .{ "af", one("AFK ") }, .{ "ar", one("ARA ") },         .{ "as", one("ASM ") }, .{ "az", one("AZE ") }, .{ "ba", one("BSH ") }, .{ "be", one("BEL ") },  .{ "bg", one("BGR ") },  .{ "bn", one("BEN ") },
    .{ "bo", one("TIB ") }, .{ "br", one("BRE ") },         .{ "bs", one("BOS ") }, .{ "ca", one("CAT ") }, .{ "co", one("COS ") }, .{ "crh", one("CRT ") }, .{ "cs", one("CSY ") },  .{ "cu", one("CSL ") },
    .{ "cv", one("CHU ") }, .{ "cy", one("WEL ") },         .{ "da", one("DAN ") }, .{ "de", one("DEU ") }, .{ "el", one("ELL ") }, .{ "en", one("ENG ") },  .{ "eo", one("NTO ") },  .{ "es", one("ESP ") },
    .{ "et", one("ETI ") }, .{ "eu", one("EUQ ") },         .{ "fa", one("FAR ") }, .{ "fi", one("FIN ") }, .{ "fo", one("FOS ") }, .{ "fr", one("FRA ") },  .{ "fy", one("FRI ") },  .{ "ga", one("IRI ") },
    .{ "gd", one("GAE ") }, .{ "gl", one("GAL ") },         .{ "gn", one("GUA ") }, .{ "gu", one("GUJ ") }, .{ "ha", one("HAU ") }, .{ "he", one("IWR ") },  .{ "hi", one("HIN ") },  .{ "hr", one("HRV ") },
    .{ "hu", one("HUN ") }, .{ "hy", one("HYE ") },         .{ "id", one("IND ") }, .{ "ig", one("IBO ") }, .{ "is", one("ISL ") }, .{ "it", one("ITA ") },  .{ "ja", one("JAN ") },  .{ "ka", one("KAT ") },
    .{ "kk", one("KAZ ") }, .{ "kl", one("GRN ") },         .{ "km", one("KHM ") }, .{ "kn", one("KAN ") }, .{ "ko", one("KOR ") }, .{ "ks", one("KSH ") },  .{ "ku", one("KUR ") },  .{ "ky", one("KIR ") },
    .{ "la", one("LAT ") }, .{ "lb", one("LTZ ") },         .{ "lo", one("LAO ") }, .{ "lt", one("LTH ") }, .{ "lv", one("LVI ") }, .{ "mi", one("MRI ") },  .{ "mk", one("MKD ") },  .{ "ml", one("MLR ") },
    .{ "mn", one("MNG ") }, .{ "mo", .{ "MOL ", "ROM " } }, .{ "mr", one("MAR ") }, .{ "ms", one("MLY ") }, .{ "mt", one("MTS ") }, .{ "my", one("BRM ") },  .{ "nb", one("NOR ") },  .{ "ne", one("NEP ") },
    .{ "nl", one("NLD ") }, .{ "nn", .{ "NYN ", "NOR " } }, .{ "no", one("NOR ") }, .{ "oc", one("OCI ") }, .{ "or", one("ORI ") }, .{ "os", one("OSS ") },  .{ "pa", one("PAN ") },  .{ "pl", one("PLK ") },
    .{ "ps", one("PAS ") }, .{ "pt", one("PTG ") },         .{ "rm", one("RMS ") }, .{ "ro", one("ROM ") }, .{ "ru", one("RUS ") }, .{ "sa", one("SAN ") },  .{ "sah", one("YAK ") }, .{ "sd", one("SND ") },
    .{ "se", one("NSM ") }, .{ "si", one("SNH ") },         .{ "sk", one("SKY ") }, .{ "sl", one("SLV ") }, .{ "so", one("SML ") }, .{ "sq", one("SQI ") },  .{ "sr", one("SRB ") },  .{ "sv", one("SVE ") },
    .{ "sw", one("SWK ") }, .{ "syr", one("SYR ") },        .{ "ta", one("TAM ") }, .{ "te", one("TEL ") }, .{ "tg", one("TAJ ") }, .{ "th", one("THA ") },  .{ "tk", one("TKM ") },  .{ "tr", one("TRK ") },
    .{ "tt", one("TAT ") }, .{ "ug", one("UYG ") },         .{ "uk", one("UKR ") }, .{ "ur", one("URD ") }, .{ "uz", one("UZB ") }, .{ "vi", one("VIT ") },  .{ "wo", one("WLF ") },  .{ "yi", one("JII ") },
    .{ "yo", one("YBA ") }, .{ "zu", one("ZUL ") },
});

fn numberOf(tag: *const [4]u8) u32 {
    return std.mem.readInt(u32, tag, .big);
}

/// The tags for a text in `language` (BCP 47), the first one that a font has first; 0 for none.
pub fn tagsOf(language: []const u8) [2]u32 {
    var parts = std.mem.splitScalar(u8, language, '-');
    const primary = parts.first();
    if (primary.len < 2 or primary.len > 3) return .{ 0, 0 };
    var buffer: [3]u8 = undefined;
    const lower = std.ascii.lowerString(&buffer, primary);
    if (std.mem.eql(u8, lower, "zh")) return .{ numberOf(writingOfChinese(&parts)), 0 };
    if (std.mem.eql(u8, lower, "ro")) while (parts.next()) |part| if (std.ascii.eqlIgnoreCase(part, "MD")) return .{ numberOf("MOL "), numberOf("ROM ") };
    if (registry.get(lower)) |tags| return .{ if (tags[0]) |tag| numberOf(tag) else 0, if (tags[1]) |tag| numberOf(tag) else 0 };
    if (primary.len != 3) return .{ 0, 0 };
    var tag: [4]u8 = "    ".*;
    for (tag[0..3], primary) |*to, letter| {
        if (!std.ascii.isAlphabetic(letter)) return .{ 0, 0 };
        to.* = std.ascii.toUpper(letter);
    }
    return .{ numberOf(&tag), 0 };
}

fn writingOfChinese(parts: *std.mem.SplitIterator(u8, .scalar)) *const [4]u8 {
    while (parts.next()) |part| {
        if (std.ascii.eqlIgnoreCase(part, "HK") or std.ascii.eqlIgnoreCase(part, "MO")) return "ZHH ";
        if (std.ascii.eqlIgnoreCase(part, "TW")) return "ZHT ";
        // (The script stands before the region, which says more.)
        if (std.ascii.eqlIgnoreCase(part, "Hant")) return if (parts.next()) |region| (if (std.ascii.eqlIgnoreCase(region, "HK") or std.ascii.eqlIgnoreCase(region, "MO")) "ZHH " else "ZHT ") else "ZHT ";
    }
    return "ZHS ";
}

/// What `font-language-override` of `style` names; null: it says nothing.
pub fn overrideOf(style: *const css.computed_style.ComputedStyle) ?u32 {
    const value = style.get(.font_language_override);
    if (value != .text) return null;
    // (It is kept as it is written: in quotes, with a backslash before one of these.)
    const text = value.text.bytes;
    var tag: [4]u8 = "    ".*;
    var count: usize = 0;
    var at: usize = 1;
    while (at + 1 < text.len and count < tag.len) : (at += 1) {
        if (text[at] == '\\') at += 1;
        tag[count] = text[at];
        count += 1;
    }
    return numberOf(&tag);
}

test "the tags for a language, by its first part and what Chinese is written in" {
    const expectTags = struct {
        fn of(language: []const u8, tags: [2]?*const [4]u8) !void {
            try std.testing.expectEqual([2]u32{ if (tags[0]) |tag| numberOf(tag) else 0, if (tags[1]) |tag| numberOf(tag) else 0 }, tagsOf(language));
        }
    }.of;
    for ([_]Language{
        .{ "tr", .{ "TRK ", null } },      .{ "TR-tr", .{ "TRK ", null } },   .{ "ro", .{ "ROM ", null } },         .{ "ro-MD", .{ "MOL ", "ROM " } },    .{ "zh", .{ "ZHS ", null } },
        .{ "zh-TW", .{ "ZHT ", null } },   .{ "zh-Hant", .{ "ZHT ", null } }, .{ "zh-Hant-HK", .{ "ZHH ", null } }, .{ "zh-Hans-SG", .{ "ZHS ", null } }, .{ "kab", .{ "KAB ", null } },
        .{ "x-klingon", .{ null, null } }, .{ "", .{ null, null } },          .{ "qq", .{ null, null } },           .{ "english", .{ null, null } },
    }) |row| try expectTags(row[0], row[1]);
}
