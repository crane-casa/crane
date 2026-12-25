//! Lane bst598 (GitHub #1454): getAnimations() of a frame's document, or of a tree or an element in it, knows which rules hold for the size that the frame has
//! now, though nothing in it has changed and nobody has read a style there since.
//!
//! - Guarded: a rule that a media query begins and one that it ends, for the document, a shadow tree, all that is in an element and the elements alone, in a frame
//!   and in a frame of one.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const library =
    \\const rules = '<style>@keyframes test { from { color: green } to { color: green } }' +
    \\  '@media (min-width: 300px) { #wide { animation: test 1s linear forwards } } @media (max-width: 299px) { #narrow { animation: test 1s linear forwards } }</style>' +
    \\  '<div id="wide">x</div><div id="narrow">x</div>';
    \\const named = (animations) => animations.map((one) => one.effect.target.id).join();
    \\const ways = {
    \\  'the document': (d) => { d.body.innerHTML = rules; return () => d.getAnimations(); },
    \\  'a shadow tree': (d) => { const root = d.body.appendChild(d.createElement('main')).attachShadow({ mode: 'open' }); root.innerHTML = rules; return () => root.getAnimations(); },
    \\  'all in an element': (d) => { d.body.innerHTML = rules; return () => d.body.getAnimations({ subtree: true }); },
    \\  'each element': (d) => { d.body.innerHTML = rules; return () => [...d.querySelectorAll('div')].flatMap((one) => one.getAnimations()); },
    \\};
    \\const frameIn = (d, style) => { d.body.style.margin = 0; const f = d.createElement('iframe'); f.style.cssText = 'border: 0; height: 100px; ' + style; d.body.append(f); return f; };
    \\globalThis.run = (way, deep) => {
    \\  const outer = frameIn(document, 'width: 200px'), inner = deep ? frameIn(outer.contentDocument, 'width: 100%') : outer, ask = ways[way](inner.contentDocument);
    \\  const said = [named(ask())];
    \\  for (const width of ['400px', '200px']) { outer.style.width = width; said.push(named(ask())); }
    \\  outer.remove();
    \\  return said.join(' | ');
    \\};
;

fn asked() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("{" ++ library ++ "}");
    var failed = false;
    for ([_][]const u8{ "the document", "a shadow tree", "all in an element", "each element" }) |way| for ([_]bool{ false, true }) |deep| {
        const script = try std.fmt.allocPrint(a, "run('{s}', {})", .{ way, deep });
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        if (std.mem.eql(u8, said, "narrow | wide | narrow")) continue;
        std.debug.print("{s}{s}: {s}\n", .{ way, if (deep) ", in a frame of a frame" else "", said });
        failed = true;
    };
    try std.testing.expect(!failed);
}

test "getAnimations() in a frame has the rules of the size that the frame has now" {
    try helpers.onFreshThread(asked);
}
