//! Lane bst598 (GitHub #1227): which absolutely positioned boxes a layout places again.
//!
//! What decides where one stands, and how large it is, lies between it and its containing block, that one included (CSS Positioned Layout 3
//! 3.5.1, 4): the containing block's size, the place of each box between the two, and the static position, which is where its parent's layout
//! met it. Every incremental layout placed all of the document all the same, and went up to the root for each up to four times: 5.8 million
//! instructions for a thousand of them, ten levels deep, at each layout that had nothing to do with any.
//!
//! Held here: a layout places none that it did not come near, counted by the layout itself; and each way in which one does move, in Chrome
//! 160's and Firefox 162's words (the pages say the same in both; the static position of one in the top layer is Chrome's, the start of its
//! containing block: CSS Position 4 3.1). Debug builds compare each incremental layout with a whole one, too.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const Browser = browser_mod.Browser;

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    const got = try ctx.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn placedBy(browser: *Browser) !u64 {
    const bp = html.platform_state.of(browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    return platform.adapter.layoutStyleRechecks(bp).placed;
}

fn open(page: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{});
    errdefer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://bst598.test/" });
    return browser;
}

/// 100 boxes, each in five others, with a positioned one in each: one that stands by its insets, one at its static position.
const many =
    \\<!doctype html><style>body { margin: 0 } .c { position: relative; height: 20px } .p { position: absolute; top: 1px; left: 2px; width: 10px; height: 5px }
    \\.s { height: 2px } .q { position: absolute; width: 4px; height: 4px }</style><body><div id="host"></div><p id="last">x</p><script>
    \\const host = document.getElementById('host'), last = document.getElementById('last');
    \\host.innerHTML = ('<div>'.repeat(5) + '<div class="c"><div class="s"></div><div class="p"></div><div class="q"></div></div>' + '</div>'.repeat(5)).repeat(100);
    \\const c = host.querySelectorAll('.c'); document.body.offsetHeight;
    \\</script>
;

test "a layout places no positioned box that it did not come near" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open(many);
    defer browser.deinit();
    const before = try placedBy(browser);
    try expectAnswer(browser, "for (let i = 0; i < 3; i++) { last.remove(); document.body.offsetHeight; document.body.append(last); document.body.offsetHeight; } String(document.body.offsetHeight > 2000)", "true");
    try testing.expectEqual(@as(u64, 0), try placedBy(browser) - before);
}

test "a layout in one of the boxes places the positioned ones of that box alone" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open(many);
    defer browser.deinit();
    const before = try placedBy(browser);
    try expectAnswer(browser, "(() => { const q = c[50].children[2], was = q.offsetTop; c[50].children[0].style.height = '9px'; return was + ' ' + q.offsetTop + ' ' + c[49].children[2].offsetTop + ' ' + c[50].children[1].offsetTop; })()", "2 9 2 1");
    try testing.expectEqual(@as(u64, 2), try placedBy(browser) - before);
}

/// Each case answers with where and how large its boxes are before each change and after it.
const cases =
    \\<!doctype html><style>body { margin: 0; font: 14px sans-serif } .cb { position: relative } .p { position: absolute; width: 5px; height: 5px }</style><body><div id="host"></div><script>
    \\const host = document.getElementById('host');
    \\const at = (e) => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(' '); };
    \\const cases = {
    \\  // The static place moves by the sibling before it. The box between it and its containing block is as high as before: that one is not laid out again.
    \\  sibling() { host.innerHTML = '<div id="cb" class="cb" style="height: 200px"><div style="height: 100px"><div id="s" style="height: 10px"></div><div id="p" class="p"></div></div></div>';
    \\    const was = at(p); s.style.height = '40px'; return [was, at(p)]; },
    \\  // The same, with the containing block's place moved too, and with a margin.
    \\  both() { host.innerHTML = '<div id="t" style="height: 10px"></div><div id="cb" class="cb"><div id="s" style="height: 10px"></div><div><div id="p" class="p" style="margin: 2px"></div></div></div>';
    \\    const was = at(p); s.style.height = '20px'; t.style.height = '15px'; return [was, at(p)]; },
    \\  // From the end sides of a containing block that gets larger.
    \\  ends() { host.innerHTML = '<div id="cb" class="cb" style="width: 100px; height: 50px"><div><div id="p" class="p" style="right: 3px; bottom: 4px"></div></div></div>';
    \\    const was = at(p); cb.style.width = '120px'; const wide = at(p); cb.style.height = '70px'; return [was, wide, at(p)]; },
    \\  // A size that its containing block makes.
    \\  sized() { host.innerHTML = '<div id="cb" class="cb" style="width: 100px; height: 50px"><div id="p" class="p" style="left: 10%; right: 5px; top: 1px; width: auto; height: 50%"></div></div>';
    \\    const was = at(p); cb.style.width = '200px'; cb.style.height = '80px'; return [was, at(p)]; },
    \\  // A box between the two moves: the place in the containing block stays.
    \\  between() { host.innerHTML = '<div id="cb" class="cb"><div id="s" style="height: 10px"></div><div style="padding: 1px"><div id="p" class="p" style="left: 6px; top: 7px"></div></div></div>';
    \\    const was = at(p), top = p.offsetTop; s.style.height = '90px'; return [was, at(p), top, p.offsetTop]; },
    \\  // The containing block moves with what is in it.
    \\  moved() { host.innerHTML = '<div id="s" style="height: 10px"></div><div id="cb" class="cb" style="height: 20px"><div id="p" class="p" style="left: 6px; top: 7px"></div></div>';
    \\    const was = at(p); s.style.height = '35px'; return [was, at(p)]; },
    \\  // Fixed boxes in an absolutely positioned one that moves: one has its insets, the other its static place.
    \\  fixed() { host.innerHTML = '<div id="cb" class="p" style="left: 10px; top: 20px; width: 50px; height: 50px"><div id="p" class="p" style="position: fixed; left: 5px; top: 6px"></div><div id="q" class="p" style="position: fixed"></div></div>';
    \\    const was = [at(p), at(q)]; cb.style.left = '30px'; cb.style.top = '50px'; return [...was, at(p), at(q)]; },
    \\  // One in another, which gets wider with what holds it.
    \\  nested() { host.innerHTML = '<div id="cb" class="cb" style="width: 100px; height: 50px"><div class="p" style="left: 0; right: 10px; width: auto; height: 20px"><div><div id="p" class="p" style="right: 1px"></div></div></div></div>';
    \\    const was = at(p); cb.style.width = '160px'; return [was, at(p)]; },
    \\  // The inline box that it stands in is moved.
    \\  inline() { host.innerHTML = '<div id="cb" class="cb"><span id="r" style="position: relative; left: 3px; top: 1px"><i id="p" class="p"></i></span></div>';
    \\    const was = p.getBoundingClientRect(); r.style.left = '9px'; r.style.top = '5px'; const is = p.getBoundingClientRect(); return [is.x - was.x, is.y - was.y]; },
    \\  // A box between them holds it from then on, and does no more.
    \\  holder() { host.innerHTML = '<div id="cb" class="cb"><div style="height: 10px"></div><div id="w" style="margin-left: 20px"><div id="p" class="p" style="left: 1px; top: 2px"></div></div></div>';
    \\    const was = at(p); w.style.position = 'relative'; const held = at(p); w.style.position = ''; return [was, held, at(p)]; },
    \\  // It is told itself: other insets, another size, contents that make its size.
    \\  own() { host.innerHTML = '<div id="cb" class="cb" style="width: 100px; height: 50px"><div id="p" class="p" style="right: 0; width: auto; height: auto"><div id="s" style="width: 10px; height: 10px"></div></div></div>';
    \\    const was = at(p); s.style.width = '30px'; const grown = at(p); p.style.right = '7px'; const moved = at(p); p.style.right = 'auto'; return [was, grown, moved, at(p)]; },
    \\  // It comes, goes, and stands in the flow.
    \\  comes() { host.innerHTML = '<div id="cb" class="cb"><div style="height: 5px"></div><div id="w"></div></div>'; const one = '<div id="p" class="p"></div>';
    \\    w.innerHTML = one; const was = at(p); p.style.position = 'static'; const flows = at(p) + ' ' + cb.offsetHeight; p.style.position = ''; const again = at(p) + ' ' + cb.offsetHeight; w.innerHTML = ''; return [was, flows, again, cb.offsetHeight]; },
    \\  // It stands in a float, which moves.
    \\  float() { host.innerHTML = '<div id="cb" class="cb" style="width: 200px; height: 60px"><div id="s" style="float: left; width: 10px; height: 10px"></div><div style="float: left; width: 50px; height: 20px"><div id="p" class="p" style="top: 3px"></div></div></div>';
    \\    const was = at(p); s.style.width = '40px'; return [was, at(p)]; },
    \\  // A box with containment holds the fixed one, and holds it no more.
    \\  contained() { host.innerHTML = '<div style="height: 10px"></div><div id="w" style="contain: layout; margin-left: 20px; height: 30px"><div id="s" style="height: 2px"></div><div id="p" class="p" style="position: fixed; left: 1px; top: 2px"></div></div>';
    \\    const was = at(p); w.style.contain = ''; const free = at(p); w.style.contain = 'layout'; return [was, free, at(p)]; },
    \\  // In the top layer: the page holds it, whatever moves around where it is written.
    \\  page() { host.innerHTML = '<div class="cb" style="padding: 10px"><div id="s" style="height: 10px"></div><div id="p" popover style="position: absolute; inset: auto; left: 3px; top: 4px; margin: 0; border: 0; padding: 0; width: 5px; height: 5px"></div><div id="q" popover="manual" style="position: absolute; inset: auto; margin: 0; border: 0; padding: 0; width: 5px; height: 5px"></div></div>';
    \\    q.showPopover(); p.showPopover(); const was = [at(p), at(q)]; s.style.height = '50px'; return [...was, at(p), at(q)]; },
    \\  // The side that its containing block starts at.
    \\  side() { host.innerHTML = '<div id="cb" class="cb" style="width: 100px; height: 50px"><div id="p" class="p" style="left: 5px; right: 5px"></div></div>';
    \\    const was = at(p); cb.style.direction = 'rtl'; return [was, at(p)]; },
    \\};
    \\globalThis.run = (name) => cases[name]().join(' | ');
    \\</script>
;

test "a positioned box follows whatever moves or sizes it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open(cases);
    defer browser.deinit();
    for ([_][2][]const u8{
        .{ "sibling", "0 10 5 5 | 0 40 5 5" },
        .{ "both", "2 22 5 5 | 2 37 5 5" },
        .{ "ends", "92 41 5 5 | 112 41 5 5 | 112 61 5 5" },
        .{ "sized", "10 1 85 25 | 20 1 175 40" },
        .{ "between", "6 7 5 5 | 6 7 5 5 | 7 | 7" },
        .{ "moved", "6 17 5 5 | 6 42 5 5" },
        .{ "fixed", "5 6 5 5 | 10 20 5 5 | 5 6 5 5 | 30 50 5 5" },
        .{ "nested", "84 0 5 5 | 144 0 5 5" },
        .{ "inline", "6 | 4" },
        .{ "holder", "1 2 5 5 | 21 12 5 5 | 1 2 5 5" },
        .{ "own", "90 0 10 10 | 70 0 30 10 | 63 0 30 10 | 0 0 30 10" },
        .{ "comes", "0 5 5 5 | 0 5 5 5 10 | 0 5 5 5 5 | 5" },
        .{ "float", "10 3 5 5 | 40 3 5 5" },
        .{ "contained", "21 12 5 5 | 1 2 5 5 | 21 12 5 5" },
        .{ "page", "3 4 5 5 | 0 0 5 5 | 3 4 5 5 | 0 0 5 5" },
        .{ "side", "5 0 5 5 | 90 0 5 5" },
    }) |case| {
        errdefer std.debug.print("case {s}\n", .{case[0]});
        var script: [64]u8 = undefined;
        try expectAnswer(browser, try std.fmt.bufPrint(&script, "run('{s}')", .{case[0]}), case[1]);
    }
}

// The popover stands where it stood on the page, and so elsewhere in the box around its element, which moved: it is placed, and laid out no
// more. What holds a fixed box in it may be that box (which is another question, and the browsers have an answer: the viewport). Debug builds
// compare what the layout says of it with a whole one.
test "a box of the top layer that is placed elsewhere in what is around its element takes the fixed ones in it along" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open(
        \\<!doctype html><style>body { margin: 0 } #p { inset: auto; margin: 0; border: 0; padding: 0; width: 50px; height: 50px; position: absolute; left: 7px; top: 8px } i { position: fixed; left: 1px; top: 2px; width: 5px; height: 5px }</style>
        \\<body><div id="x" style="height: 10px"></div><div style="contain: layout; margin: 20px"><div id="p" popover="manual"><i></i></div></div>
    );
    defer browser.deinit();
    try expectAnswer(browser, "(() => { const at = () => { const r = p.getBoundingClientRect(); return r.x + ' ' + r.y; }; p.showPopover(); const was = at(); x.style.height = '30px'; return was + ' | ' + at(); })()", "7 8 | 7 8");
}
