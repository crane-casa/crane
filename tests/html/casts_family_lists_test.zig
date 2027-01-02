//! Lane casts: a text finds the page's own font in its list of families, whatever stands in the list before it, and however much of that (CSS Fonts 4 5.3: a family name that
//! matches none is skipped).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

/// Each letter of Ahem is as wide as the font size.
const script =
    \\globalThis.face = (async () => {
    \\  const face = new FontFace('Own', Uint8Array.from(atob(ahem), (c) => c.charCodeAt(0))); document.fonts.add(face); await face.load();
    \\  document.body.innerHTML = '<span id=text>XXXXX</span>';
    \\  const wide = (list) => { text.style.font = '20px serif'; text.style.fontFamily = list; return text.getBoundingClientRect().width; };
    \\  const many = (name, n) => Array(n).fill(name).join(', ');
    \\  const out = [];
    \\  for (const [what, list] of [
    \\    ['alone', 'Own'], ['behind one that nobody has', 'Nobody, Own'], ['behind two hundred of one letter', many('x', 200) + ', Own'],
    \\    ['behind the empty name', '"", Own'], ['behind a name and the empty one', 'Nobody, "", Own'], ['behind it many times', many('""', 300) + ', Own'],
    \\    ['behind it and a name', '"", "", Nobody, "", Own'],
    \\  ]) out.push(`${what}: ${wide(list)}`);
    \\  return out.join('\n');
    \\})();
    \\face.then((said) => { globalThis.said = said; }, (e) => { globalThis.said = `threw ${e}`; });
;

fn inEachList() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "tests/wpt/fonts/Ahem.ttf", a, .limited(1 << 20));
    defer a.free(bytes);
    const text = try a.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
    defer a.free(text);
    const source = try std.fmt.allocPrint(a, "globalThis.ahem = '{s}'; {s}", .{ std.base64.standard.Encoder.encode(text, bytes), script });
    defer a.free(source);
    try page.run(source);
    try page.settle();
    const said = try page.evaluate("String(globalThis.said)");
    defer a.free(said);
    try std.testing.expectEqualStrings(
        \\alone: 100
        \\behind one that nobody has: 100
        \\behind two hundred of one letter: 100
        \\behind the empty name: 100
        \\behind a name and the empty one: 100
        \\behind it many times: 100
        \\behind it and a name: 100
    , said);
}

test "a text has the page's own font wherever that stands in its list" {
    try helpers.onFreshThread(inEachList);
}
