//! An object or an embed that shows a picture is as large as the picture (HTML 15.4.1; GitHub #1298): it was 300 by 150, whatever it showed.
//!
//! Asked of Chrome 160, Firefox 162 and Safari 27.3, which agree on each size. A picture that cannot be read leaves the object's children to be shown in all three; Firefox
//! fires no event for it.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn sizes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // A picture of 60 by 40 pixels, and one of 20 by 20.
    try page.run(
        \\globalThis.picture = (width, height) => { const c = document.createElement('canvas'); c.width = width; c.height = height; return c.toDataURL('image/png'); };
        \\globalThis.said = 'nothing'; globalThis.wide = picture(60, 40); globalThis.small = picture(20, 20);
        \\const loaded = (e) => new Promise((done) => { e.onload = () => done('load'); e.onerror = () => done('error'); });
        \\const size = (e) => { const r = e.getBoundingClientRect(); return r.width + ' by ' + r.height; };
        \\(async () => {
        \\  const off = [], is = (name, got, want) => { if (got !== want) off.push(name + ': ' + got + ' for ' + want); };
        \\  for (const [name, address] of [['object', 'data'], ['embed', 'src']]) {
        \\    const e = document.createElement(name); e[address] = wide; let at = loaded(e); document.body.append(e); is(name + ' event', await at, 'load'); is(name, size(e), '60 by 40');
        \\    e.style.width = '120px'; is(name + ' by its ratio', size(e), '120 by 80'); e.style.width = '';
        \\    e.width = 30; is(name + ' with a width', size(e), '30 by 20'); e.removeAttribute('width');
        \\    at = loaded(e); e[address] = small; await at; is(name + ', another picture', size(e), '20 by 20'); e.remove();
        \\  }
        \\  const bad = document.createElement('object'); bad.data = 'data:image/png;base64,AAAA'; bad.append('X'); const at = loaded(bad); document.body.append(bad); is('a damaged picture', await at, 'error'); is('its contents', String(bad.getBoundingClientRect().width < 40), 'true');
        \\  said = off.join('\n') || 'ok';
        \\})().catch((e) => { said = String(e && e.stack || e); });
    );
    try page.settle();
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

test "an object and an embed are as large as the picture that they show" {
    try helpers.onFreshThread(sizes);
}
