//! How large a replaced box is that has one size from the page, or a limit (CSS 2 10.3.2, 10.4, 10.6.2): a picture keeps its ratio, a control
//! and a frame have none. The values are those of Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// picture(style): how large a canvas of 300 by 150 px is in a box of 1000 by 400. alone(markup): whether the element of that markup, which
/// has `STYLE` for its style, has the height that it has by itself when the page sets its width, and the reverse, by a size and by a limit;
/// or the first style with which it has not.
const script =
    \\document.head.innerHTML = '<style>*{margin:0}</style>';
    \\const f = v => Math.round(v * 10) / 10;
    \\globalThis.sized = (markup, style) => { document.body.innerHTML = '<div style="width:1000px;height:400px">' + markup.replace('STYLE', style) + '</div>'; const r = document.body.firstChild.firstElementChild.getBoundingClientRect(); return [f(r.width), f(r.height)]; };
    \\globalThis.picture = (style, markup = '<canvas style="STYLE"></canvas>') => sized(markup, style).join('x');
    \\globalThis.alone = markup => {
    \\  const [w, h] = sized(markup, '');
    \\  const [across] = sized(markup, 'width:500px'), [, down] = sized(markup, 'height:300px');
    \\  for (const [style, width, height] of [['width:500px', across, h], ['height:300px', w, down], ['width:50%', across, h], ['min-width:500px', across, h], ['min-height:300px', w, down], ['max-width:500px', w, h], ['max-height:300px', w, h], ['width:500px;height:300px', across, down], ['width:900px;max-width:500px', across, h], ['width:100px;min-width:500px', across, h]]) {
    \\    const got = sized(markup, style);
    \\    if (Math.abs(got[0] - width) > 0.2 || Math.abs(got[1] - height) > 0.2) return style + ': ' + got.join('x') + ', not ' + width + 'x' + height;
    \\  }
    \\  return 'yes';
    \\};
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
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn withNone() !void {
    try check(&.{
        .{ "alone('<iframe style=\"STYLE\"></iframe>')", "yes" },
        .{ "picture('width:600px;border:0', '<iframe style=\"STYLE\"></iframe>')", "600x150" },
        .{ "picture('height:50px;border:0', '<iframe style=\"STYLE\"></iframe>')", "300x50" },
        .{ "alone('<audio controls style=\"max-height:none;STYLE\"></audio>') === 'yes' || sized('<audio controls style=\"STYLE\"></audio>', 'width:500px')[1] === sized('<audio controls style=\"STYLE\"></audio>', '')[1]", "true" },
        .{ "alone('<input style=\"STYLE\">')", "yes" },
        .{ "alone('<textarea style=\"STYLE\"></textarea>')", "yes" },
        .{ "alone('<select style=\"STYLE\"><option>x</select>')", "yes" },
        .{ "alone('<select size=3 style=\"STYLE\"><option>x</select>')", "yes" },
        .{ "['range', 'color', 'file', 'date', 'password'].map(t => alone(`<input type=${t} style=\"STYLE\">`)).join()", "yes,yes,yes,yes,yes" },
        .{ "['checkbox', 'radio'].map(t => { const m = `<input type=${t} style=\"STYLE\">`, [w, h] = sized(m, ''); return [sized(m, 'width:500px')[1] === h, sized(m, 'height:300px')[0] === w]; }).join()", "true,true,true,true" },
        .{ "alone('<meter style=\"STYLE\"></meter>')", "yes" },
        .{ "alone('<progress style=\"STYLE\"></progress>')", "yes" },
        // With one that the page gives them.
        .{ "[picture('width:200px', '<iframe style=\"border:0;aspect-ratio:2;STYLE\"></iframe>'), picture('height:60px', '<iframe style=\"border:0;aspect-ratio:2;STYLE\"></iframe>')].join()", "200x100,120x60" },
    });
}

fn pictures() !void {
    try check(&.{
        .{ "[picture(''), picture('width:200px'), picture('height:60px'), picture('width:50%'), picture('width:200px;height:60px')].join()", "300x150,200x100,120x60,500x250,200x60" },
        // The table of 10.4: a limit alone.
        .{ "[picture('max-width:90px'), picture('min-width:400px'), picture('max-height:60px'), picture('min-height:300px')].join()", "90x45,400x200,120x60,600x300" },
        // Two of a kind: the one that is further from it.
        .{ "[picture('max-width:60px;max-height:90px'), picture('max-width:200px;max-height:60px')].join()", "60x30,120x60" },
        .{ "[picture('min-width:330px;min-height:300px'), picture('min-width:600px;min-height:160px')].join()", "600x300,600x300" },
        // One of each.
        .{ "[picture('min-width:400px;max-height:60px'), picture('max-width:60px;min-height:200px')].join()", "400x60,60x200" },
        // What follows from a limit is in the other ones.
        .{ "[picture('max-width:90px;min-height:50px'), picture('min-height:300px;max-width:500px'), picture('max-height:60px;min-width:150px'), picture('min-width:400px;max-height:180px')].join()", "90x50,500x300,150x60,400x180" },
        .{ "[picture('min-width:500px;max-width:90px'), picture('min-height:300px;max-height:60px')].join()", "500x250,600x300" },
        // A percentage of what is there, and of what is not.
        .{ "[picture('max-width:10%'), picture('max-height:25%')].join()", "100x50,200x100" },
        .{ "picture('max-height:25%', '<div><canvas style=\"STYLE\"></canvas></div>') && (r => r.width + 'x' + r.height)(document.querySelector('canvas').getBoundingClientRect())", "300x150" },
        .{ "picture('max-width:110px;padding:5px;box-sizing:border-box')", "110x60" },
        .{ "picture('max-width:100px;padding:5px')", "110x60" },
        // With a size from the page for one of the two, that one is held first, and the other follows.
        .{ "[picture('width:200px;max-width:90px'), picture('height:100px;max-height:50px'), picture('width:200px;max-height:50px'), picture('height:100px;max-width:90px'), picture('width:100px;min-width:400px')].join()", "90x45,100x50,200x50,90x100,400x200" },
        .{ "[picture('width:200px;height:60px;max-width:90px'), picture('width:200px;height:60px;min-height:90px')].join()", "90x60,200x90" },
        // By another ratio.
        .{ "[picture('aspect-ratio:3;width:90px'), picture('aspect-ratio:3;max-width:90px'), picture('aspect-ratio:auto 3;width:90px')].join()", "90x30,90x30,90x45" },
        // In a box that is as wide as it.
        .{ "(m => ['min-content', 'max-content'].map(w => { document.body.innerHTML = `<div style=\"width:${w}\">${m}</div>`; return document.body.firstChild.getBoundingClientRect().width; }).join())('<canvas style=\"max-width:50%\"></canvas>')", "0,300" },
        .{ "(m => ['min-content', 'max-content'].map(w => { document.body.innerHTML = `<div style=\"width:${w}\">${m}</div>`; return document.body.firstChild.getBoundingClientRect().width; }).join())('<canvas style=\"max-width:100px;padding:5px;box-sizing:border-box\"></canvas>')", "100,100" },
    });
}

test "a control and a frame have no ratio: a width from the page leaves their height alone, and a height their width (CSS 2 10.3.2)" {
    try helpers.onFreshThread(withNone);
}

test "a picture that a limit holds keeps its ratio, by each row of the table of CSS 2 10.4" {
    try helpers.onFreshThread(pictures);
}
