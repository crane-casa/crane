//! What a size, a margin, a padding or an inset made of min(), max(), clamp() and the other functions of CSS Values 4 10 comes to once the size
//! that its percentages are of is known (GitHub #1047). The values are those of Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// wide(value, size): the width of a block of that `width` in one of `size` px, 740 by default. The others say which property has the value.
const script =
    \\document.head.innerHTML = '<style>*{margin:0;padding:0} body{font:16px/20px monospace;width:740px}</style>';
    \\document.body.innerHTML = '<div id=o style="width:740px"><div id=d>x</div></div>';
    \\const o = document.getElementById('o'), d = document.getElementById('d'), f = v => Math.round(v * 100) / 100;
    \\globalThis.with_ = (style, size = 740, outer = '') => { o.style.cssText = 'width:' + size + 'px;' + outer; d.style.cssText = style; return d.getBoundingClientRect(); };
    \\globalThis.wide = (value, size) => f(with_('width:' + value, size).width);
    \\globalThis.all = (values, size) => values.map(v => wide(v, size)).join(' ');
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
        // Each in a scope of its own.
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

fn widths() !void {
    try check(&.{
        // The page of the issue.
        .{ "all(['min(100%, 300px)', 'max(10%, 300px)', 'clamp(100px, 50%, 300px)', 'calc(min(100%, 300px) - 20px)'])", "300 300 300 280" },
        .{ "all(['min(100%, 300px)', 'max(10%, 300px)', 'clamp(100px, 50%, 300px)', 'calc(min(100%, 300px) - 20px)'], 200)", "200 300 100 180" },
        // In one another, in sums and products.
        .{ "all(['min(max(50%, 100px), 200px)', 'max(min(50%, 100px), 20%)', 'calc((min(50%, 200px) + max(10%, 10px)) / 2)', 'calc(3 * min(10%, 50px))', 'calc(100% - max(20%, 100px))'])", "200 148 137 150 592" },
        .{ "all(['min(100%, 50% + 100px, 400px)', 'clamp(10%, 100px + 10%, 90%)', 'clamp(none, 50%, 300px)', 'clamp(100px, 10%, none)'])", "400 174 300 100" },
        // The other functions.
        .{ "all(['round(down, 100%, 300px)', 'round(up, 100%, 300px)', 'round(100%, 300px)', 'round(to-zero, 50%, 100px)', 'mod(100%, 300px)', 'rem(100%, 300px)'])", "600 900 600 300 140 140" },
        .{ "all(['abs(100% - 800px)', 'calc(100px * sign(100% - 100px))', 'calc(100px + 50px * sign(100% - 800px))', 'hypot(30%, 100px)'], 400)", "400 100 50 156.2" },
        // What is known is worked out before.
        .{ "all(['min(200px, 300px)', 'calc(min(20px, 30px) + 10%)', 'min(100%, 1e9px)'])", "200 94 740" },
        // None is less than nothing.
        .{ "all(['min(100%, -10px)', 'calc(min(10%, 100px) - 500px)'])", "0 0" },
        .{ "getComputedStyle((with_('width:min(100%, 300px)'), d)).width", "300px" },
        .{ "getComputedStyle((with_('width:clamp(100px, 50%, 300px)', 400), d)).width", "200px" },
        // No number is none, and an endless one the longest.
        .{ "all(['calc(max(100%, 10px) * NaN)', 'max(100%, NaN * 1px)'])", "0 0" },
        .{ "wide('min(100%, infinity * 1px)') + ' ' + (wide('max(100%, infinity * 1px)') > 1e6)", "740 true" },
    });
}

test "a width of min(), max(), clamp() and the other functions is what they give for the block that it is in" {
    try helpers.onFreshThread(widths);
}

fn others() !void {
    try check(&.{
        // Each of the lengths that a box has.
        .{ "with_('height:min(50%, 30px)', 740, 'height:100px').height + ' ' + with_('height:min(50%, 30px)', 740, 'height:40px').height + ' ' + with_('height:min(50%, 30px)').height", "30 20 20" },
        .{ "f(with_('min-width:max(50%, 300px);width:0').width) + ' ' + f(with_('max-width:min(50%, 300px)').width) + ' ' + f(with_('width:0;min-width:clamp(1px, 50%, 9px)').width)", "370 300 9" },
        .{ "f(with_('min-height:max(50%, 30px)', 740, 'height:100px').height) + ' ' + f(with_('max-height:min(50%, 30px);height:90px', 740, 'height:100px').height)", "50 30" },
        .{ "const r = with_('margin:max(1%, 10px) min(5%, 20px) 0 max(5%, 20px)'); [r.x - o.getBoundingClientRect().x, r.width].map(f).join()", "37,683" },
        .{ "f(with_('padding:min(5%, 9px) max(5%, 9px);width:100px').width) + ' ' + f(d.getBoundingClientRect().height)", "174 38" },
        .{ "const at = style => { const r = with_('position:absolute;width:10px;height:10px;' + style, 200, 'position:relative;height:100px'), b = o.getBoundingClientRect(); return [r.x - b.x, r.y - b.y].map(f).join(); }; globalThis.at = at; at('left:min(50%, 30px);top:max(50%, 30px)') + ' ' + at('right:min(50%, 30px);bottom:max(50%, 30px)')", "30,50 160,40" },
        .{ "const r = with_('position:relative;left:min(50%, 30px);top:max(10%, 3px)', 200, 'height:100px'), b = o.getBoundingClientRect(); [r.x - b.x, r.y - b.y].map(f).join()", "30,10" },
        .{ "const x = style => { with_(style); const range = document.createRange(); range.selectNodeContents(d); return f(range.getBoundingClientRect().x - o.getBoundingClientRect().x); }; [x('text-indent:min(10%, 30px)'), x('text-indent:max(10%, 30px)'), x('padding-left:clamp(1px, 10%, 5px)')].join()", "30,74,5" },
        .{ "f(with_('width:fit-content;min-width:min(50%, 90px)').width) + ' ' + f(with_('display:inline-block;width:min(50%, 90px)').width)", "90 90" },
        // Of a picture, and of a box in a box in a box.
        .{ "o.innerHTML = '<canvas id=c width=400 height=200 style=\"width:min(100%, 100px)\"></canvas>'; const r = c.getBoundingClientRect(); o.replaceChildren(d); [r.width, r.height].join()", "100,50" },
        .{ "with_('', 500); d.innerHTML = '<div style=\"width:min(80%, 450px)\"><div id=i style=\"width:max(50%, 100px)\"></div></div>'; const w = f(i.getBoundingClientRect().width); d.textContent = 'x'; w", "200" },
        // Where nothing says what a percentage is of it counts as `auto` does.
        .{ "with_('height:max(50%, 90px)').height", "20" },
        .{ "with_('margin-left:min(auto, 3px);margin-left:7px').x - o.getBoundingClientRect().x", "7" },
    });
}

test "so is every other length of a box: heights, least and most sizes, margins, paddings, insets, the indent" {
    try helpers.onFreshThread(others);
}

fn moves() !void {
    try check(&.{
        // It is worked out again as the block around it changes, as its own value does, and as an animation goes over it.
        .{ "with_('width:min(100%, 300px)'); const seen = [200, 900, 250].map(w => { o.style.width = w + 'px'; return d.getBoundingClientRect().width; }); seen.join()", "200,300,250" },
        .{ "with_('width:min(100%, 300px)'); const seen = ['min(100%, 310px)', 'max(100%, 310px)', '50%', '40px', 'min(100%, 310px)'].map(w => { d.style.width = w; return d.getBoundingClientRect().width; }); seen.join()", "310,740,370,40,310" },
        .{ "with_(''); const a = d.animate([{ width: 'min(100%, 200px)' }, { width: 'max(50%, 100px)' }], 1000); a.pause(); a.currentTime = 500; const w = f(d.getBoundingClientRect().width); a.cancel(); w", "285" },
        // The same ones in many boxes, one of them changed.
        .{ "with_('', 500); d.innerHTML = '<p class=q></p>'.repeat(5); const s = document.createElement('style'); s.textContent = '.q { width: min(50%, 400px) }'; document.head.append(s); const w = () => [...d.children].map(e => e.getBoundingClientRect().width).join(); const was = w(); d.children[2].style.width = 'min(50%, 100px)'; const now = w(); d.children[2].remove(); const last = w(); s.remove(); d.textContent = 'x'; [was, now, last].join(' ')", "250,250,250,250,250 250,250,100,250,250 250,250,250,250" },
        // A pseudo-element's, and an anonymous box's that takes the indent from its parent.
        .{ "const s = document.createElement('style'); s.textContent = '#d::before { content: \"\"; float: left; width: min(50%, 30px); height: 3px }'; document.head.append(s); with_(''); const range = document.createRange(); range.selectNodeContents(d.firstChild); const x = f(range.getBoundingClientRect().x - o.getBoundingClientRect().x); s.remove(); x", "30" },
        .{ "with_('text-indent:min(10%, 30px)'); d.innerHTML = '<p>a</p>b<p>c</p>'; const range = document.createRange(); range.selectNode(d.childNodes[1]); const x = f(range.getBoundingClientRect().x - o.getBoundingClientRect().x); d.textContent = 'x'; x >= 0", "true" },
        // What scrolls an element into view reads one too.
        .{ "o.style.cssText = 'height:100px;overflow:auto;scroll-padding-top:min(50%, 20px)'; d.style.cssText = 'margin-top:300px;height:10px;margin-bottom:300px'; d.scrollIntoView(); const y = d.getBoundingClientRect().y - o.getBoundingClientRect().y; o.style.cssText = d.style.cssText = ''; y", "20" },
    });
}

test "a calculation is worked out again as what it is of changes, and its boxes keep no other's" {
    try helpers.onFreshThread(moves);
}
