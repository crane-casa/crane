//! Text and blocks beside floats where the margins of nested blocks collapse, or where one clears the floats (CSS 2 8.3.1, 9.5 and 9.5.2;
//! GitHub #1128, #1134): which floats are beside a line is asked of the place that the margins give its block. The boxes are those of
//! Chrome 159, Firefox 161 and Safari 27.3, which agree on each.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// put(html): a formatting context with a block of 180 px and `html` in it, where [L100x15] is a left float of 100 by 15 px, [R100x15] a
/// right one, and [X] a span with a letter of 10 by 10 px on a line of 20. boxes(context): of each element of class t its boxes, and how
/// high the block is. changed(turn): each third change of each such element, laid out again and as new, and back again.
///
/// A Debug build holds every layout after a change against a whole one of the document. So the page has the block under test and the one before it, and not all of them:
/// with 36 this test took 90 times as many instructions as the others here on average, nearly all for blocks that nothing had changed in (GitHub #1894).
const script =
    \\document.head.innerHTML = '<style>body{margin:0;font:10px/20px Ahem}.c{display:flow-root;width:400px}</style>'; document.body.replaceChildren();
    \\globalThis.put = html => { const context = document.createElement('div'); context.className = 'c'; context.innerHTML = '<div style="width:180px">' + html.replace(/\[([LR])(\d+)x([\d.]+)\]/g, (all, side, width, height) => `<i class=t style="float:${side === 'L' ? 'left' : 'right'};width:${width}px;height:${height}px"></i>`).replace(/\[([^\]]*)\]/g, '<span class=t>$1</span>') + '</div>'; document.body.append(context); return context; };
    \\globalThis.boxes = context => { const round = v => Math.round(v * 100) / 100, o = context.getBoundingClientRect(); return [...context.querySelectorAll('.t')].map(e => `${e.localName} ${[...e.getClientRects()].map(r => [r.x - o.x, r.y - o.y, r.width, r.height].map(round).join()).join(' + ')}`).join(' | ') + ' | high ' + round(context.firstChild.getBoundingClientRect().height); };
    \\globalThis.contexts = []; globalThis.say = html => { const context = put(html); contexts.push(context); const said = boxes(context); context.remove(); return said; };
    \\globalThis.changes = [['marginTop', '13px'], ['marginTop', '55px'], ['marginBottom', '-7px'], ['display', 'none'], ['height', '33px'], ['clear', 'both'], ['float', 'left'], ['borderTop', '1px solid']];
    \\globalThis.changed = (turn) => { const wrong = []; for (const [at, context] of contexts.entries()) { document.body.replaceChildren(...contexts.slice(Math.max(0, at - 1), at + 1)); const first = boxes(context); for (const element of context.querySelectorAll('.t')) for (const [name, value] of changes) { if (turn++ % 3) continue; const was = element.style[name]; element.style[name] = value; const now = boxes(context), other = context.cloneNode(true); document.body.append(other); const fresh = boxes(other); other.remove(); if (now !== fresh) wrong.push(`${context.innerHTML}\n  ${name}: ${value} on ${element.outerHTML}\n  laid out again ${now}\n  new            ${fresh}`); element.style[name] = was; if (boxes(context) !== first) wrong.push(`${context.innerHTML}\n  ${name}: ${value} on ${element.outerHTML} and back: ${boxes(context)}`); } } return wrong.length ? wrong.length + ' differ, the first:\n' + wrong.slice(0, 3).join('\n') : 'the same'; };
;

const Case = struct { what: []const u8, html: []const u8, boxes: []const u8 };
const cases = [_]Case{
    .{ .what = "a paragraph", .html = "[L100x15]<div class=t style=\"clear:left\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "words beside a right float", .html = "[R100x15]<div class=t style=\"clear:both\">[XXXX XXXX XXXX]</div>", .boxes = "i 80,0,100,15 | div 0,15,180,20 | span 0,20,140,10 | high 35" },
    .{ .what = "a paragraph in a block that clears", .html = "[L100x15]<div class=t style=\"clear:both\"><div class=t>[X]</div></div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "a footer below two columns that fill the width", .html = "[L100x15][L80x15]<footer class=t style=\"clear:both\">[X]</footer>", .boxes = "i 0,0,100,15 | i 100,0,80,15 | footer 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "a formatting context", .html = "[L100x15]<div class=t style=\"clear:both;display:flow-root\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "with a float in it", .html = "[L100x15]<div class=t style=\"clear:both\">[L20x15][X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | i 0,15,20,15 | span 20,20,10,10 | high 35" },
    .{ .what = "a paragraph that clears, with a margin above it", .html = "[L100x15]<div class=t style=\"clear:left;margin-top:5px\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "with a margin that goes below the float", .html = "[L100x15]<div class=t style=\"clear:left;margin-top:25px\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "clear: left beside a longer right float", .html = "[L100x15][R50x60]<div class=t style=\"clear:left\">[XXXXX XXXXX XXXXX]</div>", .boxes = "i 0,0,100,15 | i 130,0,50,60 | div 0,15,180,40 | span 0,20,110,10 + 0,40,50,10 | high 55" },
    .{ .what = "clear: right beside a left float", .html = "[L100x15]<div class=t style=\"clear:right\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,0,180,20 | span 100,5,10,10 | high 20" },
    .{ .what = "heights with fractions", .html = "<i style=\"float:left;width:100px;height:2.9px\"></i><div style=\"height:0.8px\"></div><div><div class=t style=\"clear:left\">[X]</div></div>", .boxes = "div 0,2.9,180,20 | span 0,7.9,10,10 | high 22.9" },
    .{ .what = "a block after a margin, its child has one too", .html = "[L100x80]<div style=\"margin-bottom:40px;height:20px\"></div><div class=t><div class=t style=\"margin-top:30px\">[X]</div></div>", .boxes = "i 0,0,100,80 | div 0,60,180,20 | div 0,60,180,20 | span 100,65,10,10 | high 80" },
    .{ .what = "the same, three deep", .html = "[L100x80]<div style=\"margin-bottom:40px;height:20px\"></div><div class=t style=\"margin-top:10px\"><div class=t style=\"margin-top:30px\"><div class=t style=\"margin-top:35px\">[X]</div></div></div>", .boxes = "i 0,0,100,80 | div 0,60,180,20 | div 0,60,180,20 | div 0,60,180,20 | span 100,65,10,10 | high 80" },
    .{ .what = "a first child with a margin, beside a float", .html = "[L100x40]<div class=t><div class=t style=\"margin-top:30px\">[X XX]</div></div>", .boxes = "i 0,30,100,40 | div 0,30,180,20 | div 0,30,180,20 | span 100,35,40,10 | high 20" },
    .{ .what = "a first child whose margin goes below the float", .html = "[L100x40]<div class=t><div class=t style=\"margin-top:45px\">[X]</div></div>", .boxes = "i 0,45,100,40 | div 0,45,180,20 | div 0,45,180,20 | span 100,50,10,10 | high 20" },
    .{ .what = "a formatting context whose sibling has a margin", .html = "[L100x80]<div style=\"margin-bottom:40px;height:20px\"></div><div class=t><div class=t style=\"margin-top:30px;display:flow-root\">[X]</div></div>", .boxes = "i 0,0,100,80 | div 0,60,180,20 | div 100,60,80,20 | span 100,65,10,10 | high 80" },
    .{ .what = "a float, then a heading with a margin, then text", .html = "<div class=t>[L100x40]<div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,20,180,60 | i 0,20,100,40 | div 0,20,180,20 | span 100,25,20,10 | div 0,40,180,40 | span 100,45,80,10 + 0,65,110,10 | high 60" },
    .{ .what = "the same after a paragraph", .html = "<div class=t>[X]</div><div class=t>[L100x40]<div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,40,180,60 | i 0,40,100,40 | div 0,40,180,20 | span 100,45,20,10 | div 0,60,180,40 | span 100,65,80,10 + 0,85,110,10 | high 100" },
    .{ .what = "the same after a paragraph with a margin of its own", .html = "<div class=t style=\"margin-bottom:15px\">[X]</div><div class=t>[L100x40]<div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,40,180,60 | i 0,40,100,40 | div 0,40,180,20 | span 100,45,20,10 | div 0,60,180,40 | span 100,65,80,10 + 0,85,110,10 | high 100" },
    .{ .what = "a section with a margin smaller than its heading", .html = "<div class=t>[X]</div><div class=t style=\"margin-top:10px\">[L100x40]<div class=t style=\"margin-top:25px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,45,180,60 | i 0,45,100,40 | div 0,45,180,20 | span 100,50,20,10 | div 0,65,180,40 | span 100,70,80,10 + 0,90,110,10 | high 105" },
    .{ .what = "a section with a border", .html = "<div class=t>[X]</div><div class=t style=\"margin-top:10px;border-top:1px solid\">[L100x40]<div class=t style=\"margin-top:25px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,30,180,86 | i 0,31,100,40 | div 0,56,180,20 | span 100,61,20,10 | div 0,76,180,40 | span 0,81,170,10 + 0,101,20,10 | high 116" },
    .{ .what = "two floats, one in an empty block", .html = "<div class=t>[X]</div><div class=t><div class=t style=\"margin-top:5px\">[L50x40]</div>[L50x30]<div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,40,180,60 | div 0,40,180,0 | i 0,40,50,40 | i 50,40,50,30 | div 0,40,180,20 | span 100,45,20,10 | div 0,60,180,40 | span 100,65,80,10 + 0,85,110,10 | high 100" },
    .{ .what = "an empty block with a float between two paragraphs", .html = "<div class=t>[X]</div><div class=t>[L100x40]</div><div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,20,180,0 | i 0,20,100,40 | div 0,40,180,20 | span 100,45,20,10 | div 0,60,180,40 | span 0,65,170,10 + 0,85,20,10 | high 100" },
    .{ .what = "the same, the empty block has margins", .html = "<div class=t>[X]</div><div class=t style=\"margin:7px 0 12px\">[L100x40]</div><div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,27,180,0 | i 0,27,100,40 | div 0,40,180,20 | span 100,45,20,10 | div 0,60,180,40 | span 100,65,80,10 + 0,85,110,10 | high 100" },
    .{ .what = "a float outside and one inside", .html = "[L60x30]<div class=t>[L130x40]<div class=t style=\"margin-top:20px\">[XX]</div><div class=t>[X X X X X X X X X]</div></div>", .boxes = "i 0,20,60,30 | div 0,20,180,80 | i 0,50,130,40 | div 0,20,180,20 | span 60,25,20,10 | div 0,40,180,60 | span 130,45,50,10 + 130,65,50,10 + 130,85,50,10 | high 80" },
    .{ .what = "a formatting context below a margin", .html = "<div class=t>[L100x40]<div class=t style=\"margin-top:20px;display:flow-root\">[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,20,180,60 | i 0,20,100,40 | div 100,20,80,60 | span 100,25,80,10 + 100,45,80,10 + 100,65,20,10 | high 60" },
    .{ .what = "a float in a paragraph, whose parent has a larger margin", .html = "<div class=t>[X]</div><div class=t style=\"margin-top:30px\"><div class=t style=\"margin-top:10px\">[L100x40][XX XX XX XX XX XX XX XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,50,180,80 | div 0,50,180,80 | i 0,50,100,40 | span 100,55,80,10 + 100,75,80,10 + 0,95,170,10 + 0,115,50,10 | high 130" },
    .{ .what = "a paragraph with only a float, then one with a margin", .html = "<div class=t><div class=t style=\"margin-top:10px\">[L100x40]</div><div class=t style=\"margin-top:30px\">[XX XX XX XX XX XX XX XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,30,180,80 | div 0,30,180,0 | i 0,30,100,40 | div 0,30,180,80 | span 100,35,80,10 + 100,55,80,10 + 0,75,170,10 + 0,95,50,10 | high 80" },
    .{ .what = "a negative margin", .html = "<div class=t>[X]</div><div class=t>[L100x40]<div class=t style=\"margin-top:-10px\">[XX]</div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,10,180,60 | i 0,10,100,40 | div 0,10,180,20 | span 100,15,20,10 | div 0,30,180,40 | span 100,35,80,10 + 0,55,110,10 | high 70" },
    .{ .what = "a height and no content", .html = "<div class=t>[X]</div><div class=t>[L100x40]<div class=t style=\"margin-top:20px;height:10px\"></div><div class=t>[XX XX XX XX XX XX XX]</div></div>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | div 0,40,180,70 | i 0,40,100,40 | div 0,40,180,10 | div 0,50,180,60 | span 100,55,80,10 + 100,75,80,10 + 0,95,20,10 | high 110" },
    .{ .what = "clear, with a margin that goes below the float", .html = "[L100x15]<div class=t style=\"clear:left;margin-top:25px\">[X]</div>", .boxes = "i 0,0,100,15 | div 0,15,180,20 | span 0,20,10,10 | high 35" },
    .{ .what = "clear, a margin larger than a float outside", .html = "[L100x20]<div class=t><div class=t style=\"clear:left;margin-top:30px\">[X]</div></div>", .boxes = "i 0,0,100,20 | div 0,0,180,40 | div 0,20,180,20 | span 0,25,10,10 | high 40" },
    .{ .what = "clear, a margin smaller than a float outside", .html = "[L100x40]<div class=t><div class=t style=\"clear:left;margin-top:30px\">[X]</div></div>", .boxes = "i 0,0,100,40 | div 0,0,180,60 | div 0,40,180,20 | span 0,45,10,10 | high 60" },
    .{ .what = "clear after a float inside, one outside", .html = "[L50x60]<div class=t>[L50x20]<div class=t style=\"clear:left;margin-top:30px\">[X]</div></div>", .boxes = "i 0,0,50,60 | div 0,0,180,80 | i 50,0,50,20 | div 0,60,180,20 | span 0,65,10,10 | high 80" },
    .{ .what = "a list item beside a float after a paragraph", .html = "<div class=t style=\"margin-bottom:10px\">[X]</div>[L100x60]<ul class=t style=\"margin:10px 0;padding:0;list-style:none\"><li class=t style=\"margin-top:15px\">[XX XX XX XX XX XX XX XX XX XX XX XX XX XX]</li></ul>", .boxes = "div 0,0,180,20 | span 0,5,10,10 | i 0,30,100,60 | ul 0,35,180,80 | li 0,35,180,80 | span 100,40,80,10 + 100,60,80,10 + 100,80,80,10 + 0,100,140,10 | high 115" },
    .{ .what = "floats at the top of a flow-root, no content", .html = "<div class=t style=\"display:flow-root\"><div class=t style=\"margin-top:20px\">[L100x40]</div></div>", .boxes = "div 0,0,180,60 | div 0,20,180,0 | i 0,20,100,40 | high 60" },
};

fn besideFloats() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "say(`{s}`)", .{case.html});
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, case.boxes, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ case.what, case.boxes, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
    // (A third of the changes, another one in each run.)
    const changed = try page.evaluate(switch (std.testing.random_seed % 3) {
        0 => "changed(0)",
        1 => "changed(1)",
        else => "changed(2)",
    });
    defer testing.allocator.free(changed);
    try testing.expectEqualStrings("the same", changed);
}

test "a block is beside the floats that are where its margins put it, and what is in one that clears them is beside none; a change gives what a new page has (GitHub #1128, #1134)" {
    try helpers.onFreshThread(besideFloats);
}
