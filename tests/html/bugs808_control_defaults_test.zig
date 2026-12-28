//! What a control has that the page does not style: its font, its padding, its border, its colours and its margins (HTML 15.5, which leaves
//! them to the user agent; GitHub #1051), and how large that makes it. The values are those that Chrome 159 and Firefox 161 have in common,
//! and Chrome's where they differ (dom/style/html.css says which).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// show(markup): in a parent whose own font, colour and spacing a control takes nothing of. of(markup, names): the computed values of its
/// first element. w(id): how large the box is.
const script =
    \\document.body.style.margin = '0';
    \\globalThis.f = v => Math.round(v * 100) / 100;
    \\globalThis.show = markup => { document.body.innerHTML = '<div id=h style="width:700px;font:italic bold 20px/30px serif;color:rgb(1,2,3);letter-spacing:1px;white-space:nowrap">' + markup + '</div>'; return document.getElementById('h').firstElementChild; };
    \\globalThis.of = (markup, names) => { const e = show(markup); const s = getComputedStyle(e); return names.split(' ').map(n => s.getPropertyValue(n)).join('|'); };
    \\globalThis.w = e => { const r = e.getBoundingClientRect(); return f(r.width) + 'x' + f(r.height); };
    \\globalThis.types = list => list.split(' ').map(t => `<input type=${t}>`);
    \\globalThis.same = (all, names) => { const got = [...new Set(all.map(m => of(m, names)))]; return got.length === 1 ? got[0] : 'different: ' + all.map(m => m + ' ' + of(m, names)).join('; '); };
;

const Case = struct { []const u8, []const u8 };

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source, const expected = case;
        const scoped = try std.fmt.allocPrint(testing.allocator, "(0, eval)({f})", .{std.json.fmt(source, .{})});
        defer testing.allocator.free(scoped);
        const got = try page.evaluate(scoped);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn values() !void {
    try check(&.{
        // The font: no control has any of its parent's.
        .{ "same([...types('text search password email url tel number color file checkbox radio range submit reset button hidden'), '<input>', '<button>x</button>', '<select><option>x</select>', '<select size=3><option>x</select>'], 'font-size font-family font-style font-weight line-height letter-spacing')", "13.3333px|Arial|normal|400|normal|normal" },
        .{ "same([...types('date time month week datetime-local'), '<textarea></textarea>'], 'font-size font-family font-style font-weight line-height')", "13.3333px|monospace|normal|400|normal" },
        .{ "same(['<meter></meter>', '<progress></progress>', '<output>x</output>', '<label>x</label>', '<fieldset>x</fieldset>'], 'font-size font-family font-style color')", "20px|serif|italic|rgb(1, 2, 3)" },
        // The padding and the border.
        .{ "same([...types('text search password email url tel number'), '<input>'], 'padding border-width border-style border-top-color background-color color cursor margin')", "1px 2px|2px|inset|rgb(118, 118, 118)|rgb(255, 255, 255)|rgb(0, 0, 0)|text|0px" },
        .{ "same(types('date time month week datetime-local'), 'padding border-width border-style border-top-color background-color color cursor margin')", "0px 0px 0px 1px|2px|inset|rgb(118, 118, 118)|rgb(255, 255, 255)|rgb(0, 0, 0)|default|0px" },
        .{ "same([...types('submit reset button'), '<button>x</button>', '<button></button>'], 'padding border-width border-style border-top-color background-color color cursor text-align margin')", "1px 6px|2px|outset|rgb(118, 118, 118)|rgb(239, 239, 239)|rgb(0, 0, 0)|default|center|0px" },
        .{ "of('<textarea></textarea>', 'padding border-width border-style border-top-color background-color color cursor white-space resize overflow-x overflow-y')", "2px|1px|solid|rgb(118, 118, 118)|rgb(255, 255, 255)|rgb(0, 0, 0)|text|pre-wrap|both|auto|auto" },
        .{ "same(['<select><option>x</select>', '<select size=3><option>x</select>'], 'padding border-width border-style border-top-color color cursor')", "0px|1px|solid|rgb(118, 118, 118)|rgb(0, 0, 0)|default" },
        .{ "['<select></select>', '<select size=1></select>', '<select size=2></select>', '<select multiple></select>'].map(m => of(m, 'background-color')).join()", "rgb(239, 239, 239),rgb(239, 239, 239),rgb(255, 255, 255),rgb(255, 255, 255)" },
        // A drop-down box has the line of its font, unless the page draws it.
        .{ "['', ';appearance:none', ';border:5px solid;background:red'].map(s => of(`<select style=\"line-height:50px${s}\"></select>`, 'line-height')).join()", "normal,50px,normal" },
        .{ "of('<select size=3 style=\"line-height:50px\"></select>', 'line-height')", "50px" },
        .{ "[of('<select></select>', 'vertical-align white-space'), of('<select size=2></select>', 'vertical-align')].join()", "baseline|pre,text-bottom" },
        .{ "of('<input type=color>', 'padding border-width border-style background-color cursor box-sizing')", "1px 2px|1px|solid|rgb(239, 239, 239)|default|border-box" },
        .{ "same(types('checkbox radio range file image hidden'), 'padding border-width border-style background-image')", "0px|0px|none|none" },
        .{ "types('checkbox radio range file').map(m => of(m, 'margin cursor')).join()", "3px 3px 3px 4px|default,3px 3px 0px 5px|default,2px|default,0px|default" },
        .{ "types('file checkbox').map(m => of(m, 'color')).join()", "rgb(1, 2, 3),rgb(0, 0, 0)" },
        .{ "same(['<meter></meter>', '<progress></progress>'], 'display vertical-align block-size box-sizing padding')", "inline-block|-4px|20px|border-box|0px" },
        .{ "[of('<meter></meter>', 'width'), of('<progress></progress>', 'width')].join()", "100px,200px" },
        // One that is not to be used.
        .{ "same(['<button disabled>x</button>', '<input disabled>', '<input type=submit disabled>', '<select disabled></select>', '<textarea disabled></textarea>'], 'border-top-color')", "rgba(118, 118, 118, 0.3)" },
        .{ "same(['<button disabled>x</button>', '<input disabled>', '<input type=submit disabled>', '<textarea disabled></textarea>'], 'background-color')", "rgba(239, 239, 239, 0.3)" },
        .{ "same(['<input type=checkbox disabled>', '<input type=range disabled>'], 'background-color')", "rgba(0, 0, 0, 0)" },
        .{ "same(['<button disabled>x</button>', '<input disabled>', '<input type=submit disabled>', '<select disabled></select>', '<textarea disabled></textarea>'], 'color')", "rgb(128, 128, 128)" },
        // In a dark page.
        .{ "document.documentElement.style.colorScheme = 'dark'; const all = ['<input>', '<textarea></textarea>', '<select></select>', '<button>x</button>'].map(m => of(m, 'border-top-color background-color color')).join(); document.documentElement.style.colorScheme = ''; all", "rgb(133, 133, 133)|rgb(59, 59, 59)|rgb(255, 255, 255),rgb(133, 133, 133)|rgb(59, 59, 59)|rgb(255, 255, 255),rgb(133, 133, 133)|rgb(107, 107, 107)|rgb(255, 255, 255),rgb(255, 255, 255)|rgb(107, 107, 107)|rgb(255, 255, 255)" },
        // What the page says wins, and what it takes away is gone.
        .{ "same(['<button style=\"all:unset\">x</button>', '<input style=\"all:unset\">', '<textarea style=\"all:unset\"></textarea>', '<select style=\"all:unset\"></select>'], 'font-size font-family font-style padding border-width color background-color')", "20px|serif|italic|0px|0px|rgb(1, 2, 3)|rgba(0, 0, 0, 0)" },
        .{ "same(['<button style=\"appearance:none\">x</button>', '<input type=submit style=\"appearance:none\">'], 'font-size padding border-width border-style')", "13.3333px|1px 6px|2px|outset" },
        .{ "same(['<button style=\"font:inherit\">x</button>', '<input style=\"font:inherit\">', '<textarea style=\"font:inherit\"></textarea>'], 'font-size font-family font-style line-height letter-spacing')", "20px|serif|italic|30px|normal" },
    });
}

test "a control has a font, a padding, a border and colours of its own (HTML 15.5; GitHub #1051)" {
    try helpers.onFreshThread(values);
}
