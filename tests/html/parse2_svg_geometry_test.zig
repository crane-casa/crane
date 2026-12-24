//! Where the elements of a drawing are (SVG 2 4.6.3 and 8.11, CSSOM View): getCTM(), getScreenCTM(), getBBox(), the boxes and the
//! elements at a point, which answered with an exception, with no box and with the svg element (GitHub #1096, #721).
//!
//! parse2_svg_geometry_cases.js holds the drawings and what Chrome 160 said of each, and says how many answers are others.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_svg_geometry_cases.js");

fn drawings() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>body { margin: 8px } svg { display: block }</style>';");
    try page.run(cases);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0 wrong", answer);
}

test "the elements of a drawing are where the browsers have them (GitHub #1096, #721)" {
    try helpers.onFreshThread(drawings);
}

/// `transform-box: fill-box` turns an element around what is in it, which may turn around what is in that: each box is found once, or 64 of
/// them would take 2^64 steps. And the box of a stroke that no transform scales does not wait for the transform that it is for.
fn turned() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  document.head.innerHTML = '<style>body { margin: 8px } svg { display: block } .fill { transform-box: fill-box; transform-origin: 0 0; transform: rotate(90deg) }</style>';
        \\  document.body.innerHTML = '<svg id=s width=100 height=50></svg><svg width=100 height=50><g id=g style="transform-box: stroke-box; transform-origin: 0 0; transform: scale(2)"><path id=p d="M0 0H10" stroke=red stroke-width=2 style="vector-effect: non-scaling-stroke" /></g></svg>';
        \\  const made = tag => document.createElementNS('http://www.w3.org/2000/svg', tag), said = [];
        \\  const box = r => [r.x, r.y, r.width, r.height].map(v => Math.round(v * 100) / 100 + 0).join(' ');
        \\  let at = s;
        \\  for (let i = 1; i <= 64; i++) { const g = made('g'); g.setAttribute('class', 'fill'); at.append(g); at = g; }
        \\  const r = made('rect'); r.setAttribute('width', 10); r.setAttribute('height', 20); at.append(r);
        \\  // Two turns around the left upper corner bring 10 by 20 to where it was less 30.
        \\  said.push(box(s.getBBox()), box(at.getBBox()), box(s.firstChild.getBoundingClientRect()), box(r.getBoundingClientRect()));
        \\  said.push(box(p.getBoundingClientRect()), box(g.getBoundingClientRect()), box(p.getBBox({ stroke: true })));
        \\  return said.join('; ');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("-960 0 10 20; 0 0 10 20; -952 8 10 20; -952 8 10 20; 8 59 20 0; 8 59 20 0; 0 -0.5 10 1", said);
}

test "what turns around its own box is asked for that box once (GitHub #1096)" {
    try helpers.onFreshThread(turned);
}

/// `width: auto` and `height: auto` of an `image` are its picture's, here 4 by 2, or go by the other one that is given (SVG 2 7.8).
fn pictures() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
        \\const given = ['', 'width=10', 'height=10', 'width=10 height=10', 'width=-10 height=10', 'width=10 height=10 style="height: auto"', 'width=10 height=10 style="width: auto; height: auto"', 'width=0'];
        \\document.body.innerHTML = '<svg width=100 height=100>' + given.map(a => `<image x=1 y=2 href="${png}" ${a} />`).join('') + '<image x=1 y=2 /><image x=1 y=2 height=5 href="data:,nothing" /></svg>';
        \\const box = r => [r.x, r.y, r.width, r.height].join(' '), images = [...document.querySelectorAll('image')];
        \\globalThis.sizes = () => images.map(e => box(e.getBBox())).join('; ');
        \\globalThis.before = sizes();
    );
    try page.settle();
    const said = try page.evaluate("before + '\\n' + sizes()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\0 0 0 0; 0 0 0 0; 0 0 0 0; 1 2 10 10; 0 0 0 0; 0 0 0 0; 0 0 0 0; 0 0 0 0; 0 0 0 0; 0 0 0 0
        \\1 2 4 2; 1 2 10 5; 1 2 20 10; 1 2 10 10; 1 2 20 10; 1 2 10 5; 1 2 4 2; 0 0 0 0; 0 0 0 0; 0 0 0 0
    , said);
}

test "an image element in a drawing is as large as its picture (GitHub #721)" {
    try helpers.onFreshThread(pictures);
}

/// How often what every style depends on was looked at for one read of the box of the group `id`, and for one hit test in it (a count of Debug
/// builds: StyleEngine.Rare.prepares).
fn lookedFor(document: *runtime.Instance, id: []const u8) ![2]u64 {
    const group = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
    const rare = dom.style.hooks.engineOf(document).?.rare orelse return error.NoRareState;
    // Once before: everything that this read finds changed is asked of the first.
    var rect: html.layout_reads.Rect = undefined;
    var before: u64 = 0;
    for (0..2) |_| {
        before = rare.prepares;
        const rects = try html.layout_reads.clientRects(group, testing.allocator);
        defer testing.allocator.free(rects);
        rect = rects[0];
    }
    const boxes = rare.prepares - before;
    before = rare.prepares;
    const found = try html.layout_reads.hitTest(document, rect.x + 1, rect.y + 1, testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings("rect", dom.element_data.of(found[0]).?.localName());
    return .{ boxes, rare.prepares - before };
}

fn lookedOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const group = (id, n) => `<svg width=300 height=100><g id=${id} transform="translate(5 5)">${Array.from({ length: n }, (_, i) => `<rect x=${i % 40} y=${i} width=10 height=10 fill=red />`).join('')}</g></svg>`;
        \\document.body.innerHTML = group('few', 5) + group('many', 90); few.getBoundingClientRect();
    );
    const document = page.browser.current_context.?.document_instance.?;
    // The layout's own look, the reader's, and a hit's at the svg element: an element's style would be one more each.
    for ([_][]const u8{ "few", "many" }) |id| for (try lookedFor(document, id)) |looks| try testing.expect(looks <= 4);
}

test "a read of a drawing looks once at what its elements' styles depend on, however many it asks (GitHub #1096)" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    try helpers.onFreshThread(lookedOnce);
}
