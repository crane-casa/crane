//! What a page's first styles cost: every page pays them, and only some of them have a use for what is known of a style that was made again (dom.style.restyle_memo,
//! GitHub #1983). An element that is new in the document asks nothing of it, notes nothing for it, and is read as often as it was before there was any: one read
//! and one style for each, each beginning at the element above it. Debug builds count.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Rare = dom.style.engine.StyleEngine.Rare;

fn rareOf(page: helpers.Page) !*Rare {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.rare orelse error.NoRareState;
}

/// The elements of the page's section.
const elements = 40 * (1 + 4 * 3 + 1) + 1;

const script =
    \\document.head.append(Object.assign(document.createElement('style'), { textContent: '.page .card { color: rgb(1, 2, 3); padding: 2px } .page .card b { font-weight: 600 } .card:hover { color: red } .page .row > i { opacity: 0.5 } .dark .card { color: white } a:hover b { color: blue } .card:nth-child(2) { margin: 0 }' }));
    \\const host = document.createElement('div');
    \\host.innerHTML = '<div class=page>' + ('<div class=row>' + '<div class=card><b>x</b><span>y</span></div>'.repeat(4) + '<i>z</i></div>').repeat(40) + '</div>';
    \\globalThis.section = host.firstChild;
    \\globalThis.styles = [section, ...section.querySelectorAll('*')].map((element) => getComputedStyle(element));
    \\globalThis.come = () => { section.remove(); document.body.append(section); let k = 0; for (const style of styles) k += style.color.length; return k; };
    \\document.body.append(section);
    \\getComputedStyle(document.body).color;
;

const Counts = struct {
    reads: usize,
    made: usize,
    entries: usize,
    asked: usize,

    fn of(rare: *const Rare) Counts {
        return .{ .reads = rare.style_reads, .made = rare.resolutions, .entries = rare.lineage_entries, .asked = rare.outcomes_asked };
    }
};

fn firstStyles() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const rare = try rareOf(page);
    for ([_][]const u8{ "the page comes", "it goes and comes again", "and once more" }) |what| {
        const before: Counts = .of(rare);
        try page.run("come()");
        const now: Counts = .of(rare);
        const own: Counts = .{ .reads = now.reads - before.reads, .made = now.made - before.made, .entries = now.entries - before.entries, .asked = now.asked - before.asked };
        errdefer std.debug.print("{s}: {any}\n", .{ what, own });
        try testing.expectEqual(elements, own.reads);
        try testing.expectEqual(elements, own.made);
        // (A few reads go by themselves first, from the root on.)
        try testing.expect(own.entries <= elements + 40);
        // (Those are the ones that are looked for from the root on.)
        try testing.expect(own.asked <= 4);
        // Nothing is kept for a page that has made no style again.
        try testing.expectEqual(0, rare.restyles.entries.len);
    }
}

test "an element that is new in the document asks nothing that only one can have an answer to which had a style before" {
    try helpers.onFreshThread(firstStyles);
}
