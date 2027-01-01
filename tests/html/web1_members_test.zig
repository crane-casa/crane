//! Members that all three browsers have and no specification of today, or none that Crane read (GitHub #1466): decode() of an SVG image, the `zoomAndPan` of SVG 1.1, a filter's `href` and FontFace's `sizeAdjust`.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn decoded() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each row: what its promise comes to, in the order in which they were asked for.
    try page.run(
        \\const green = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', vector = 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"/>';
        \\const broken = 'data:image/png;base64,iVBO00PDR0BADBEEF00KGg'; globalThis.said = {};
        \\const image = (href) => { const e = document.createElementNS('http://www.w3.org/2000/svg', 'image'); if (href) e.setAttribute('href', href); return e; };
        \\const row = (what, promise) => { said[what] = 'waits'; promise.then((value) => { said[what] = String(value); }, (e) => { said[what] = e.name; }); return promise; };
        \\row('a picture', image(green).decode()); row('a drawing', image(vector).decode()); row('a broken one', image(broken).decode()); row('none', image().decode());
        \\const one = image(green); row('again', one.decode()).then(() => row('once it is there', one.decode())); const other = image(green); if (other.decode() === other.decode()) said.same = 1;
        \\const changed = image(green); row('another asked for', changed.decode()); changed.setAttribute('href', vector); row('the other', changed.decode());
        \\const taken = image(green); row('its address taken', taken.decode()); taken.removeAttribute('href');
        \\const put = image(green); row('put into the page', put.decode()); document.body.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'svg')).append(put);
        \\const link = image(); link.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', green); row('by xlink:href', link.decode());
        \\const nowhere = document.implementation.createHTMLDocument('').adoptNode(image(green)); row('in no page', nowhere.decode());
    );
    try loop_settle.settle(page.browser);
    const said = try page.evaluate("Object.entries(said).map((one) => one.join(': ')).join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\a picture: undefined
        \\a drawing: undefined
        \\a broken one: EncodingError
        \\none: EncodingError
        \\again: undefined
        \\another asked for: EncodingError
        \\the other: undefined
        \\its address taken: EncodingError
        \\put into the page: undefined
        \\by xlink:href: undefined
        \\in no page: EncodingError
        \\once it is there: undefined
    , said);
}

test "decode() of an SVG image answers when its picture is there (GitHub #1466)" {
    try helpers.onFreshThread(decoded);
}

fn there() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<svg id=s zoomAndPan=disable><view id=v /><filter id=f href="#g" /></svg>'; globalThis.wrong = [];
        \\const row = (what, is, want) => { if (String(is) !== String(want)) wrong.push(`${what}: ${is}`); };
        \\row('zoomAndPan', [s.zoomAndPan, v.zoomAndPan], '1,2'); s.zoomAndPan = 2; row('set', s.getAttribute('zoomAndPan'), 'magnify'); v.zoomAndPan = 1; v.zoomAndPan = 0; v.zoomAndPan = 7; row('and not by another number', [v.zoomAndPan, v.getAttribute('zoomAndPan')], '1,disable');
        \\row('its constants', [SVGSVGElement.SVG_ZOOMANDPAN_UNKNOWN, v.SVG_ZOOMANDPAN_DISABLE, SVGViewElement.SVG_ZOOMANDPAN_MAGNIFY, 'SVGZoomAndPan' in window], '0,1,2,false');
        \\row('href', [f.href.baseVal, f.href === f.href, f.href instanceof SVGAnimatedString], '#g,true,true');
        \\const face = new FontFace('a', 'url(a)'); row('sizeAdjust', face.sizeAdjust, '100%'); face.sizeAdjust = '50%'; row('set', face.sizeAdjust, '50%');
        \\try { face.sizeAdjust = '-1%'; row('below 0', 'no error'); } catch (e) { row('below 0', e.name, 'SyntaxError'); } row('and it stays', face.sizeAdjust, '50%'); row('given', new FontFace('a', 'url(a)', { sizeAdjust: '200%' }).sizeAdjust, '200%');
    );
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "zoomAndPan, a filter's href and sizeAdjust are there (GitHub #1466)" {
    try helpers.onFreshThread(there);
}
