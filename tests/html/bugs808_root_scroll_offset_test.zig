//! The root element's scrollTop and scrollLeft are the viewport's, and set it (CSSOM View 6, "The scrollTop attribute, on setting",
//! steps 6-10), as `document.documentElement.scrollTop = 0` of a page's "back to top" does; in quirks mode the body's are.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn offsetsScrollTheViewport() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const got = try page.evaluate(
        \\const frame = html => {
        \\  const f = document.createElement('iframe');
        \\  f.style = 'width:200px;height:150px;border:0';
        \\  document.body.append(f);
        \\  const d = f.contentDocument;
        \\  d.open(); d.write(html + '<style>*{margin:0}</style><div style="width:300px;height:400px"></div>'); d.close();
        \\  return f.contentWindow;
        \\};
        \\const log = [];
        \\for (const mode of ['<!doctype html>', '']) {
        \\  const w = frame(mode), d = w.document;
        \\  const say = what => log.push(what + ' ' + w.scrollX + ',' + w.scrollY);
        \\  d.documentElement.scrollTop = 40; say('root top 40:');
        \\  d.documentElement.scrollLeft = 30; say('root left 30:');
        \\  d.body.scrollTop = 20; say('body top 20:');
        \\  d.scrollingElement.scrollTop += 9999; say('to the end:');
        \\  d.scrollingElement.scrollTop = NaN; say('NaN:');
        \\  d.scrollingElement.scrollLeft = -50; say('left -50:');
        \\  d.querySelector('div').scrollTop = 10; say('a div:');
        \\}
        \\log.join('\n')
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\root top 40: 0,40
        \\root left 30: 30,40
        \\body top 20: 30,40
        \\to the end: 30,250
        \\NaN: 30,0
        \\left -50: 0,0
        \\a div: 0,0
        \\root top 40: 0,0
        \\root left 30: 0,0
        \\body top 20: 0,20
        \\to the end: 0,250
        \\NaN: 0,0
        \\left -50: 0,0
        \\a div: 0,0
    , got);
}

test "the root element's scrollTop and scrollLeft scroll the page, and in quirks mode the body's do" {
    try helpers.onFreshThread(offsetsScrollTheViewport);
}
