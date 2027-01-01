//! While the page around a frame stands still, the frame's document does not ask it again how large it is, whether it is shown and in which color scheme (GitHub #2292): each
//! read of a style in a frame asked the frame's element for all three. And whatever moves there is seen by the next read, with nobody to tell of it.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\document.head.innerHTML = '<style>iframe { width: 300px; height: 100px; border: 0 } .wide { width: 400px } .gone { display: none } .dark { color-scheme: dark } @keyframes grow { from { width: 310px } to { width: 390px } }</style>';
    \\document.body.innerHTML = '<div id=box><iframe id=f></iframe></div><p id=beside>x</p>';
    \\globalThis.inside = f.contentDocument;
    \\inside.head.innerHTML = '<style>b { color: rgb(1, 1, 1) } @media (min-width: 350px) { b { color: rgb(2, 2, 2) } } @media (prefers-color-scheme: dark) { b { font-style: italic } } iframe { width: 50%; height: 50%; border: 0 }</style>';
    \\inside.body.style.margin = 0; inside.body.innerHTML = '<b id=b>b</b><canvas id=c></canvas><iframe id=g></iframe>';
    \\const b = inside.getElementById('b'), style = f.contentWindow.getComputedStyle(b), text = inside.getElementById('c').getContext('2d');
    \\const deep = inside.getElementById('g').contentDocument; deep.head.innerHTML = '<style>i { color: rgb(1, 1, 1) } @media (min-width: 180px) { i { color: rgb(2, 2, 2) } }</style>'; deep.body.innerHTML = '<i></i>';
    \\const deepStyle = deep.defaultView.getComputedStyle(deep.querySelector('i'));
    \\globalThis.now = () => `${style.color} ${style.fontStyle} ${f.contentWindow.innerWidth} ${deepStyle.color} ${deep.defaultView.innerWidth}`;
    \\globalThis.reads = { style: () => style.color, text: () => text.measureText('abc'), size: () => f.contentWindow.innerWidth, deep: () => deepStyle.color, media: () => f.contentWindow.matchMedia('(min-width: 350px)').matches };
    \\globalThis.hundred = (which) => { for (let i = 0; i < 100; i++) reads[which](); };
;

fn standing() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const reads = try page.browser.scope.of(dom.frame_reads.Reads);
    var off: usize = 0;
    for ([_][]const u8{ "style", "text", "size", "deep", "media" }) |which| {
        var buffer: [64]u8 = undefined;
        const source = try std.fmt.bufPrint(&buffer, "hundred('{s}')", .{which});
        try page.run(source);
        const before = .{ reads.containers, reads.renderings };
        try page.run(source);
        // (Two frames stand around the innermost.)
        const containers, const renderings = .{ reads.containers - before[0], reads.renderings - before[1] };
        if (containers <= 2 and renderings <= 2) continue;
        std.debug.print("a hundred reads of {s} ask how large the frame is {d} times, and whether it is shown {d} times\n", .{ which, containers, renderings });
        off += 1;
    }
    try testing.expectEqual(0, off);
}

test "a hundred reads in a frame ask the page around it once" {
    try helpers.onFreshThread(standing);
}

fn moving() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const small = "rgb(1, 1, 1) normal 300 rgb(1, 1, 1) 150";
    const wide = "rgb(2, 2, 2) normal 400 rgb(2, 2, 2) 200";
    var off: usize = 0;
    for ([_]struct { []const u8, []const u8 }{
        .{ "", small },
        .{ "f.className = 'wide'", wide },
        .{ "f.className = ''", small },
        .{ "f.style.width = '400px'", wide },
        .{ "f.style.width = '100%'; box.style.width = '300px'", small },
        .{ "box.style.width = '400px'", wide },
        .{ "f.style.width = ''; document.styleSheets[0].insertRule('#box iframe { width: 400px }')", wide },
        .{ "document.styleSheets[0].deleteRule(0)", small },
        .{ "f.className = 'dark'", "rgb(1, 1, 1) italic 300 rgb(1, 1, 1) 150" },
        .{ "f.className = ''", small },
        .{ "box.style.colorScheme = 'dark'", "rgb(1, 1, 1) italic 300 rgb(1, 1, 1) 150" },
        .{ "box.style.colorScheme = ''", small },
        .{ "globalThis.grown = f.animate([{ width: '400px' }, { width: '400px' }], { duration: 1000, fill: 'both' }); grown.pause()", wide },
        .{ "grown.effect.setKeyframes([{ width: '300px' }, { width: '400px' }]); grown.currentTime = 0", small },
        .{ "grown.currentTime = 1000", wide },
        .{ "grown.cancel()", small },
        .{ "box.className = 'gone'", "  0  0" },
        .{ "box.className = ''", small },
        .{ "inside.getElementById('g').style.width = '200px'", "rgb(1, 1, 1) normal 300 rgb(2, 2, 2) 200" },
        .{ "inside.getElementById('g').style.width = ''", small },
        // What says nothing of the frame changes nothing.
        .{ "beside.textContent = 'y'; beside.className = 'x'", small },
    }) |step| {
        try page.run(step[0]);
        // The first read after it, one that stands on that, and one after a hundred.
        for (0..3) |i| {
            if (i == 2) try page.run("for (const which in reads) try { hundred(which); } catch {}");
            const got = try page.evaluate("now()");
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, step[1])) continue;
            std.debug.print("after {s}, read {d}: {s} and not {s}\n", .{ step[0], i, got, step[1] });
            off += 1;
        }
    }
    try testing.expectEqual(0, off);
}

test "the next read in a frame sees whatever moves in the page around it" {
    try helpers.onFreshThread(moving);
}
