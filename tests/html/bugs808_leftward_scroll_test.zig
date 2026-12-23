//! A right-to-left page overflows to the left, and its scroll positions run from 0 to negative ones (GitHub #908): scroll(),
//! scrollBy(), scrollIntoView() and the root element's scrollLeft go there. The values are those of Chrome 159, Firefox 161 and
//! Safari 27.3, which agree in every one.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// frame(html): the window of a frame of 200 by 150 that shows `html`; at(window): its scroll position.
const frames =
    \\globalThis.frame = html => {
    \\  const f = document.createElement('iframe');
    \\  f.style = 'width:200px;height:150px;border:0';
    \\  document.body.append(f);
    \\  const d = f.contentDocument;
    \\  d.open(); d.write('<!doctype html>' + html); d.close();
    \\  return f.contentWindow;
    \\};
    \\globalThis.at = w => w.scrollX + ',' + w.scrollY;
    \\globalThis.wide = '<style>*{margin:0}</style><div style="width:300px;height:400px;margin-left:50px"></div>';
;

fn expect(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

const moves =
    \\(html => {
    \\  const w = frame(html), log = [];
    \\  const say = () => log.push(at(w));
    \\  w.scrollTo(-9999, 0); say();
    \\  w.scrollTo(9999, 0); say();
    \\  w.scrollTo(0, 0); w.scrollBy(-30, 0); say();
    \\  w.scrollBy(-30, 40); say();
    \\  w.scrollTo({ left: -25 }); say();
    \\  log.push(w.document.querySelector('div').getBoundingClientRect().left);
    \\  return log.join(' ');
    \\})
;

fn pageScrollsToTheLeft() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(frames);
    try expect(page, "-100,0 0,0 -30,0 -60,40 -25,40 -75", moves ++ "('<html dir=rtl>' + wide)");
    try expect(page, "-100,0 0,0 -30,0 -60,40 -25,40 -75", moves ++ "('<body dir=rtl>' + wide)");
    // A left-to-right page stops at 0, and the body's direction is the page's.
    try expect(page, "0,0 150,0 0,0 0,40 0,40 50", moves ++ "(wide)");
    try expect(page, "0,0 150,0 0,0 0,40 0,40 50", moves ++ "('<html dir=rtl><body dir=ltr>' + wide)");
}

test "a right-to-left page is scrolled from 0 to the left, and a left-to-right one stops at 0" {
    try helpers.onFreshThread(pageScrollsToTheLeft);
}

fn elementsComeIntoView() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(frames);
    const views =
        \\((root, side, dir) => {
        \\  const w = frame(root + '<style>*{margin:0}</style><div style="width:600px;height:600px;position:relative">' +
        \\    '<p style="position:absolute;' + side + ':210px;top:200px;width:50px;height:50px" dir=' + dir + '></p></div>');
        \\  return ['start', 'center', 'end', 'nearest'].map(inline => {
        \\    w.scrollTo(0, 0);
        \\    w.document.querySelector('p').scrollIntoView({ inline });
        \\    return at(w);
        \\  }).join(' ');
        \\})
    ;
    // The start is the side where the element's own lines begin.
    try expect(page, "-210,200 -135,200 -60,200 -60,200", views ++ "('<html dir=rtl>', 'right', 'rtl')");
    try expect(page, "-60,200 -135,200 -210,200 -60,200", views ++ "('<html dir=rtl>', 'right', 'ltr')");
    try expect(page, "60,200 135,200 210,200 60,200", views ++ "('', 'left', 'rtl')");
    try expect(page, "210,200 135,200 60,200 60,200", views ++ "('', 'left', 'ltr')");
}

test "scrollIntoView() goes to the left on a right-to-left page, and its start is where the element's lines begin" {
    try helpers.onFreshThread(elementsComeIntoView);
}
