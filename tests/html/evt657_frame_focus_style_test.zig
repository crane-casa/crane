//! A field in a frame has the style of `:focus` each time that it gets the focus: also where nothing in the frame had it when the focus came to the frame,
//! since the field had lost it - by `blur()`, by the focus of the page around, or since the frame was hidden. Whether the focused element matches `:focus`
//! is kept as long as nobody says that the focus has come to the frame, or gone from it, and only a frame in which something was focused was told
//! (GitHub #1121): the field matched `:focus` and had the style of one that does not. The rows are Chrome 160's.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const script =
    \\globalThis.rows = (async () => {
    \\  const out = [], frames = async (n = 2) => { while (n--) await new Promise(requestAnimationFrame); };
    \\  const f = document.createElement('iframe'); f.srcdoc = '<!doctype html><style>input { color: black } input:focus { color: red }</style><input id=i>';
    \\  const loaded = new Promise((r) => { f.onload = r; }); document.body.append(f); const b = document.body.appendChild(document.createElement('button')); await loaded; await frames();
    \\  const i = f.contentDocument.getElementById('i'), say = (what) => out.push(`${what}: ${i.matches(':focus')} ${f.contentWindow.getComputedStyle(i).color}`);
    \\  say('at first'); i.focus(); say('focused');
    \\  f.style.display = 'none'; await frames(); f.style.display = ''; await frames(); say('its frame was hidden'); i.focus(); say('focused again');
    \\  b.focus(); say('the page has the focus'); i.focus(); say('and the field again');
    \\  b.focus(); say('and the page'); i.blur(); say('the field loses what it had'); i.focus(); say('and is focused'); await frames(); say('and stays so');
    \\  return out;
    \\})().catch((x) => ['threw ' + x + ' ' + x.stack]);
;

const expected =
    \\at first: false rgb(0, 0, 0)
    \\focused: true rgb(255, 0, 0)
    \\its frame was hidden: false rgb(0, 0, 0)
    \\focused again: true rgb(255, 0, 0)
    \\the page has the focus: false rgb(0, 0, 0)
    \\and the field again: true rgb(255, 0, 0)
    \\and the page: false rgb(0, 0, 0)
    \\the field loses what it had: false rgb(0, 0, 0)
    \\and is focused: true rgb(255, 0, 0)
    \\and stays so: true rgb(255, 0, 0)
;

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join('\\n'); });");
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(said !== null)");
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the page's rows");
        try page.turn();
    }
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

test "a field in a frame that gets the focus again has the style of :focus" {
    try helpers.onFreshThread(rows);
}
