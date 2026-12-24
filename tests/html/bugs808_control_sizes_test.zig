//! How large a control is that the page gives no size (HTML 15.5, which leaves most of it to the user agent): a select as wide as the
//! widest of its options (15.5.16; GitHub #1050), the others with the padding, the border and the font that they have by themselves
//! (GitHub #1051). The sizes are those of Chrome 160 on Linux, which has the same fonts.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// size(markup, selector): how large the border box of its first element is, or of the one that `selector` names, to a tenth of a pixel.
/// sel(attributes, options): that of a select of these. near(size, expected): whether it is that but for two pixels, where a user agent's own drawing is in it.
const script =
    \\document.body.style.margin = '0';
    \\globalThis.f = v => Math.round(v * 10) / 10;
    \\globalThis.box = e => { const r = e.getBoundingClientRect(); return f(r.width) + 'x' + f(r.height); };
    \\globalThis.size = (markup, selector) => { document.body.innerHTML = markup; return box(selector ? document.querySelector(selector) : document.body.firstElementChild); };
    \\globalThis.sel = (attributes, ...labels) => size('<select ' + attributes + '>' + labels.map(l => '<option>' + l).join('') + '</select>');
    \\globalThis.near = (size, expected) => { const [a, b] = [size, expected].map(s => s.split('x').map(Number)); return a.every((v, i) => Math.abs(v - b[i]) <= 2) || size; };
    \\globalThis.field = (type, style = '') => size(`<input type=${type} style="${style}">`);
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

fn dropDowns() !void {
    try check(&.{
        .{ "[sel(''), sel('', ''), sel('', 'x'), sel('', 'xxxx')].join()", "22x19,22x19,29x19,49x19" },
        // The widest option, whichever is shown and whether one can be chosen.
        .{ "sel('', 'x', 'One long option text here', 'xx')", "172x19" },
        .{ "size('<select><option disabled>One long option text here<option selected>x</select>')", "172x19" },
        .{ "size('<select><option hidden>One long option text here<option>x</select>')", "172x19" },
        // What it is called: its label, or its text with one space for each run.
        .{ "size('<select><option label=\"Another label\">x</select>')", "101x19" },
        .{ "size('<select><option label=\"\">xxxx</select>')", "49x19" },
        .{ "size('<select><option label=\"  Another   label \">x</select>')", "120x19" },
        .{ "size('<select><option>  spaces   in   it  </select>') === size('<select><option>spaces in it</select>')", "true" },
        .{ "size('<select><option>x<b>x<i>x</i></b>x<!--no--></select>')", "49x19" },
        // One in a group stands to the right; what the group is called does not count.
        .{ "size('<select><optgroup label=\"A long label of a group\"><option>x</optgroup></select>')", "44x19" },
        .{ "size('<select><optgroup><option>x</optgroup><option>One long option text here</select>')", "172x19" },
        // The select's own font and spacing, and none of the option's.
        .{ "sel('style=\"font:20px serif\"', 'xxxx')", "62x26" },
        .{ "size('<select><option style=\"font-size:30px;font-weight:bold\">xxxx</select>')", "49x19" },
        .{ "sel('style=\"letter-spacing:2px\"', 'xxxx')", "57x19" },
        .{ "sel('style=\"text-transform:uppercase\"', 'xxxx')", "58x19" },
        // With an edge, without the arrow, right to left.
        .{ "sel('style=\"padding:3px 7px;border:5px solid\"', 'xxxx')", "71x33" },
        .{ "sel('style=\"appearance:none\"', 'xxxx')", "29x17" },
        .{ "sel('dir=rtl', 'xxxx')", "49x19" },
        // As wide as it is told to be, and no narrower than that in a float.
        .{ "sel('style=\"width:200px\"', 'xxxx')", "200x19" },
        .{ "sel('style=\"width:min-content\"', 'xxxx yyyy')", "80x19" },
        // Its line is its font's, whatever the page says of lines, but where the page draws it.
        .{ "[sel('style=\"line-height:50px\"', 'xxxx'), sel('style=\"line-height:5px\"', 'xxxx'), sel('style=\"line-height:50px;appearance:none\"', 'xxxx')].join()", "49x19,49x19,29x52" },
        .{ "size('<div style=\"float:left\"><select><option>xxxx</select></div>').split('x')[0]", "49" },
    });
}

fn listBoxes() !void {
    try check(&.{
        .{ "[sel('size=4', 'x'), sel('size=4', 'One long option text here'), sel('size=4')].join()", "27.7x70,170.7x70,17x66" },
        .{ "[sel('size=2', 'x'), sel('multiple', 'x'), sel('size=1', 'x'), sel('size=0', 'x')].join()", "27.7x36,27.7x70,29x19,29x19" },
        .{ "sel('multiple', '1', '2', '3', '4', '5', '6')", "28.4x70" },
        .{ "size('<select size=4><optgroup label=\"G\"><option>xxxx</optgroup></select>')", "65.7x70" },
        .{ "[sel('multiple style=\"font-size:20px\"', '1'), sel('size=3 style=\"line-height:50px\"', 'xxxx')].join()", "32.1x102,47.7x53" },
    });
}

fn changes() !void {
    try check(&.{
        .{ "size('<select id=s><option>xxxx<option>x</select>')", "49x19" },
        // (Chrome keeps its old width here until something else changes.)
        .{ "s.options[1].text = 'One long option text here'; box(s)", "172x19" },
        .{ "s.options[1].firstChild.data = 'xxxx'; box(s)", "49x19" },
        .{ "s.options[0].label = 'Another label'; box(s)", "101x19" },
        .{ "s.options[0].remove(); box(s)", "49x19" },
        .{ "s.add(new Option('One long option text here')); box(s)", "172x19" },
        .{ "s.options.length = 1; box(s)", "49x19" },
        .{ "s.innerHTML = '<optgroup label=g><option>x</optgroup>'; box(s)", "44x19" },
        .{ "s.selectedIndex = 0; s.firstChild.replaceWith(s.options[0]); box(s)", "29x19" },
        .{ "s.style.fontSize = '26.6666px'; box(s)", "36x34" },
        .{ "s.style.fontSize = ''; s.size = 4; box(s)", "27.7x70" },
        .{ "s.multiple = true; s.size = 0; s.options[0].text = 'xxxx'; box(s)", "47.7x70" },
        .{ "s.multiple = false; box(s)", "49x19" },
    });
}

fn others() !void {
    try check(&.{
        // A field: `size` average characters, and what the widest one has more.
        .{ "[...'text search password email url tel number'.split(' ')].map(t => field(t)).join()", "185x21,185x21,185x21,185x21,185x21,185x21,185x21" },
        .{ "[size('<input size=1>'), size('<input size=10>'), size('<input size=0>')].join()", "33x21,105x21,185x21" },
        .{ "[field('text', 'font-size:20px'), field('text', 'font:20px serif')].join()", "273x29,253x29" },
        .{ "[size('<textarea></textarea>'), size('<textarea cols=1 rows=1></textarea>')].join()", "182x36,30x21" },
        .{ "size('<div style=\"font:30px/2 serif\"><input></div>', 'input')", "185x21" },
        // Its line is no lower than its font's.
        .{ "[field('text', 'line-height:50px'), field('text', 'line-height:5px'), size('<textarea style=\"line-height:5px\"></textarea>')].join()", "185x56,185x21,182x16" },
        // Buttons are as large as what they say.
        .{ "[size('<button>x</button>'), size('<button></button>'), size('<input type=submit>'), size('<input type=reset>'), size('<input type=button>')].join()", "22.7x21,16x6,57.5x21,50.8x21,16x21" },
        .{ "size('<div style=\"font:30px/2 serif\"><button>x</button></div>', 'button')", "22.7x21" },
        // The rest, which the user agent draws.
        .{ "[field('checkbox'), field('radio'), field('range'), field('color')].join()", "13x13,13x13,129x16,50x27" },
        .{ "[size('<meter></meter>'), size('<progress></progress>'), size('<meter style=\"font-size:32px\"></meter>')].join()", "80x16,160x16,160x32" },
        .{ "[field('file'), field('file', 'font:20px serif'), field('file', 'line-height:50px')].join()", "253x21,340x29,253x50" },
        .{ "near(field('date'), '125.33x21.33')", "true" },
        .{ "near(field('month'), '155.33x21.33')", "true" },
        .{ "near(field('week'), '147.33x21.33')", "true" },
        .{ "near(field('time'), '104x24')", "true" },
        .{ "near(field('datetime-local'), '211.33x21.33')", "true" },
    });
}

test "a select is as wide as the widest of its options (HTML 15.5.16; GitHub #1050)" {
    try helpers.onFreshThread(dropDowns);
}

test "a select that shows several rows is as wide as its widest one, and as many rows high (HTML 15.5.16; GitHub #1050)" {
    try helpers.onFreshThread(listBoxes);
}

test "a select whose options change is as wide as they are now (HTML 15.5.16; GitHub #1050)" {
    try helpers.onFreshThread(changes);
}

test "a field, a button and what else a form has are as large as the font, the padding and the border that they have by themselves make them (HTML 15.5; GitHub #1051)" {
    try helpers.onFreshThread(others);
}
