//! What is at a point of a page is found without asking each of its boxes (GitHub #2278): `elementFromPoint()`, a click and each move of a mouse ask it. Crane had gone over all of them, 1.6 million
//! instructions a call on a page of 3,000 elements and ten times that on one of 30,000.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const platform = @import("platform");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.build = (cards) => {
    \\  document.body.innerHTML = '<style>.c { border-radius: 8px; padding: 4px; margin: 2px; height: 90px; overflow: hidden } #bar { position: sticky; top: 0; height: 40px }</style><div id=bar>a <b>bar</b></div>' +
    \\    Array.from({ length: cards }, (_, i) => `<div class=c><h3><a>Headline ${i}</a></h3><p><span>by someone</span> <i>today</i></p><ul><li><a>a</a></li><li><a>b</a></li></ul></div>`).join('');
    \\  document.elementFromPoint(1, 1);
    \\};
    \\globalThis.times = 0;
    \\globalThis.ask = (change) => { let k = 0; for (let i = 0; i < 20; i++) { times++; change?.(times); k += document.elementFromPoint((i * 37) % 700 + .5, (i * 53) % 600 + .3).localName.length; } return k; };
;

/// What is done before each question. (A Debug build lays the whole page out again for a change that is told, to compare: moved_test.zig has those.)
const changes = [_]struct { []const u8, [:0]const u8 }{
    .{ "nothing", "ask()" },
    .{ "the page is scrolled, and a bar sticks to its top", "ask((n) => scrollTo(0, n % 97))" },
};

fn asked(page: helpers.Page, question: []const u8) !void {
    try page.run(question);
}

fn costs() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    // (Its own instructions are most of what the thread checker's build does, more of them on a long page: how many boxes are looked at is counted in the layout's own tests, moved_test.zig.)
    if (builtin.sanitize_thread) return error.SkipZigTest;
    // (A Debug build asks each box too, to compare, of a page that is not too long.)
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var each: [changes.len][2]u64 = undefined;
    for ([_]u32{ 600, 6000 }, 0..) |cards, i| {
        var room: [32]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&room, "build({d})", .{cards}));
        for (&each, changes) |*own, change| {
            try page.run(change[1]);
            own[i] = try instruction_count.perCall(1, 3, asked, .{ page, change[1] });
        }
    }
    var failed = false;
    for (each, changes) |own, change| if (own[1] >= 2 * own[0]) {
        std.debug.print("{s}: {d} instructions for 20 questions on the small page, {d} on the large one\n", .{ change[0], own[0], own[1] });
        failed = true;
    };
    try testing.expect(!failed);
}

test "what is at a point costs less than twice as much on a page ten times as long" {
    try helpers.onFreshThread(costs);
}

/// The same answers as when each box is asked, which a Debug build does and compares: scrolled, transformed, fixed, sticky, vertical, in columns, in the top layer, clipped and in space.
fn answers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const box = (i) => `<div class="k k${i % 13}" id=k${i}><p>text ${i} <b>bold</b></p><i></i></div>`;
        \\document.body.innerHTML = `<style>body { margin: 0; height: 3000px } .k { padding: 3px; position: relative } .k i { position: absolute; right: 0; top: 0; width: 30px; height: 12px }
        \\  .k1 { height: 60px; overflow: auto } .k1 p { height: 200px } .k2 { transform: rotate(8deg) } .k3 { position: sticky; top: 5px } .k4 { writing-mode: vertical-rl; height: 50px } .k5 { columns: 3 }
        \\  .k6 { transform-style: preserve-3d; transform: perspective(300px) rotateY(40deg) } .k6 p { transform: translateZ(20px); backface-visibility: hidden } .k7 { float: right; width: 40% } .k8 { clip-path: circle(40%) }
        \\  .k9 i { position: fixed; right: 40px; top: 60px } .k10 { overflow: clip; height: 20px } .k11 { visibility: hidden } .k11 b { visibility: visible } .k12 { display: inline-block; z-index: -1 }</style>` +
        \\  Array.from({ length: 78 }, (_, i) => box(i)).join('') + '<dialog id=d>modal <b>one</b></dialog>';
        \\globalThis.others = [];
        \\globalThis.look = () => { let k = 0; for (let y = 0; y < 720; y += 23) for (let x = 0; x < 1280; x += 61) { const all = document.elementsFromPoint(x + .4, y + .7); k += all.length; if ((all[0] ?? null) !== document.elementFromPoint(x + .4, y + .7)) others.push([all[0]?.id, x, y]); } return k; };
        \\globalThis.seen = [look()];
        \\scrollTo(0, 700); seen.push(look());
        \\for (const e of document.querySelectorAll('.k1')) e.scrollTop = 70; seen.push(look());
        \\k2.style.transform = 'scale(3)'; seen.push(look());
        \\k15.style.transform = 'none'; seen.push(look());
        \\d.showModal(); seen.push(look()); d.close(); k30.remove(); k44.inert = true; seen.push(look());
    );
    const said = try page.evaluate("seen.every((n) => n > 1000) + ' ' + seen.length + ' ' + others.slice(0, 5).join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true 7 ", said);
}

test "what is at a point is found as when each box is asked" {
    try helpers.onFreshThread(answers);
}
