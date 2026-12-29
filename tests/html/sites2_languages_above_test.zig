//! A rule for what is in an element of a language - `:lang(ko) *` - asks each element around the one that is matched for its language, and an element has its
//! language from the ones around it (HTML 3.2.6.2). So each element of a page had every one above it looked through once for each above it, for each such
//! rule: 136 of 1,763 million cycles until a recorded page of a note-taking service has loaded, whose style sheets have a dozen of them (GitHub #2262).
//!
//! The languages of the elements that a walk is under are kept (selector_matching.zig `Languages`), and a question about one of them let go of those below it.
//! What is counted is the elements that are looked through for a language of their own.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// `depth` boxes in one another and 60 elements with one each in the innermost, none of which gives a language but the root. `rules`: of each such selector one.
fn lookedThrough(comptime depth: []const u8) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.documentElement.lang = 'en'; " ++
        "document.head.innerHTML = '<style>:lang(ko) *, :lang(ja) > * { widows: 3 } :is(:lang(fr), :lang(es-es)) * { widows: 4 } :lang(en) i { orphans: 5 } .walk * { order: 1 } ' + Array.from({ length: 60 }, (_, i) => `.p${i} { top: ${i}px }`).join('') + '</style>'; " ++
        "document.body.innerHTML = '<div>'.repeat(" ++ depth ++ ") + Array.from({ length: 60 }, (_, i) => `<p class=p${i}><i>x</i></p>`).join('') + '</div>'.repeat(" ++ depth ++ "); document.body.innerText;");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("document.documentElement.className = 'walk'; document.body.innerText; if (getComputedStyle(document.querySelector('.p7 i')).orphans !== '5' || getComputedStyle(document.querySelector('.p7 i')).widows !== '2') throw 'another language';");
    }
    return counts.languages_read;
}

fn eachOnce() !void {
    const flat = try lookedThrough("2");
    const deep = try lookedThrough("20");
    // 125 elements, and 143: each is looked through once by each walk of the page, however deep it is.
    if (flat > 4 * 125 or deep > 4 * 143) std.debug.print("a restyle of 125 elements, 5 deep: {d} looked through for a language; of 143, 23 deep: {d}\n", .{ flat, deep });
    try testing.expect(flat <= 4 * 125);
    try testing.expect(deep <= 4 * 143);
}

test "a rule about the language around an element looks through no element twice" {
    try helpers.onFreshThread(eachOnce);
}
