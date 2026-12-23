//! An element whose style attribute script writes and whose style it reads,
//! over and over - a drag, an animation of script's own - is matched against
//! the rules once: nothing that decides which of them match it changed, so
//! each later read takes the ones that did and adds what the attribute says now
//! (dom.style.engine `KeptMatch`).
//!
//! Debug builds match the element in full as well at each such read and panic
//! on any difference, so every step below is checked against a match of its
//! own; and they count the reads that took the kept rules, which shows that
//! the loops below do and that a change that can move the match does not.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many reads took the kept rules so far: none before the engine has rare
/// state of its own.
fn keptMatches(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    return if (style_engine.rare) |rare| rare.kept_matches else 0;
}

fn expectText(page: helpers.Page, script: []const u8, want: []const u8) !void {
    const got = try page.evaluate(script);
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n", .{script});
    try testing.expectEqualStrings(want, got);
}

/// `script` run, and how many of its reads took the kept rules.
fn taken(page: helpers.Page, script: []const u8, want: []const u8) !usize {
    const before = try keptMatches(page);
    try expectText(page, script, want);
    return try keptMatches(page) - before;
}

const sheet =
    \\.box { color: rgb(1, 2, 3); margin-left: 2px } .box:hover { color: red } .on.box { color: rgb(9, 9, 9) }
    \\.in .box { padding-left: 3px } .before + .box { padding-top: 4px } .box:nth-child(3) { padding-bottom: 5px }
    \\.box:focus { order: 6 } .box::before { content: "b"; color: rgb(7, 7, 7) }
    \\.held { margin-left: 9px !important } @container style(--k: 1) { .box { text-indent: 8px } }
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run("document.head.innerHTML = `<style>" ++ sheet ++ "</style>`;" ++
        \\document.body.innerHTML = '<div id=outer><p class=before></p><p class=box id=e tabindex=0>e</p></div><p class=box id=other>o</p>';
        \\globalThis.e = document.getElementById('e');
        \\globalThis.other = document.getElementById('other');
        \\globalThis.outer = document.getElementById('outer');
        \\globalThis.cs = getComputedStyle(e);
        \\cs.color;
    );
    return page;
}

fn loops() !void {
    const page = try open();
    defer page.close();
    // The first write of a loop is matched in full, to keep what it finds.
    for ([_]struct { []const u8, []const u8 }{
        .{ "for (let i = 0; i < 20; i++) { e.style.left = i + 'px'; cs.left; } cs.left + ' ' + cs.color", "19px rgb(1, 2, 3)" },
        .{ "for (let i = 0; i < 20; i++) { e.style.marginLeft = i + 'px'; cs.marginLeft; } cs.marginLeft", "19px" },
        .{ "for (let i = 0; i < 20; i++) { e.setAttribute('style', 'color: rgb(0, 0, ' + i + ')'); cs.color; } cs.color", "rgb(0, 0, 19)" },
        .{ "for (let i = 0; i < 20; i++) { e.style.cssText = 'position: relative; top: ' + i + 'px'; e.getBoundingClientRect(); } cs.top + ' ' + cs.color", "19px rgb(1, 2, 3)" },
        // A property a rule sets with more weight, and one the rules set anew where the attribute says no more.
        .{ "e.classList.add('held'); for (let i = 0; i < 20; i++) { e.style.marginLeft = i + 'px'; cs.marginLeft; } e.style.color = 'red'; cs.color; e.style.color = ''; e.style.top = '1px'; cs.marginLeft + ' ' + cs.color", "9px rgb(1, 2, 3)" },
    }) |loop| {
        const count = try taken(page, loop[0], loop[1]);
        errdefer std.debug.print("{s}\n{d} reads took the kept rules\n", .{ loop[0], count });
        try testing.expect(count >= 18);
    }
}

test "an element restyled by its style attribute and read in a loop is matched against the rules once" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try helpers.onFreshThread(loops);
}

/// `change`, then two writes of the element's style attribute, each read: the first is matched in full.
fn changes() !void {
    const page = try open();
    defer page.close();
    try page.run("globalThis.move = (n) => { e.style.left = n + 'px'; return [cs.left, cs.color, cs.marginLeft, cs.paddingLeft, cs.paddingTop, cs.paddingBottom, cs.order, cs.textIndent].join(' '); }; move(1); move(2); move(3);");
    for ([_]struct { []const u8, []const u8 }{
        .{ "e.classList.add('on')", "rgb(9, 9, 9) 2px 0px 4px 0px 0 0px" },
        .{ "outer.className = 'in'", "rgb(9, 9, 9) 2px 3px 4px 0px 0 0px" },
        .{ "e.before(document.createElement('i'))", "rgb(9, 9, 9) 2px 3px 0px 5px 0 0px" },
        .{ "e.previousSibling.remove()", "rgb(9, 9, 9) 2px 3px 4px 0px 0 0px" },
        .{ "e.focus()", "rgb(9, 9, 9) 2px 3px 4px 0px 6 0px" },
        .{ "e.blur()", "rgb(9, 9, 9) 2px 3px 4px 0px 0 0px" },
        .{ "outer.style.setProperty('--k', '1')", "rgb(9, 9, 9) 2px 3px 4px 0px 0 8px" },
        .{ "outer.style.removeProperty('--k')", "rgb(9, 9, 9) 2px 3px 4px 0px 0 0px" },
        .{ "document.styleSheets[0].insertRule('.box.on { margin-left: 7px }', 0)", "rgb(9, 9, 9) 7px 3px 4px 0px 0 0px" },
        .{ "document.styleSheets[0].deleteRule(0)", "rgb(9, 9, 9) 2px 3px 4px 0px 0 0px" },
        .{ "document.body.append(e)", "rgb(9, 9, 9) 2px 0px 0px 5px 0 0px" },
        .{ "outer.append(e); outer.className = ''", "rgb(9, 9, 9) 2px 0px 4px 0px 0 0px" },
        .{ "e.remove(); outer.append(e); e.className = 'box'", "rgb(1, 2, 3) 2px 0px 4px 0px 0 0px" },
        // The attribute goes and comes back.
        .{ "e.removeAttribute('style'); cs.left", "rgb(1, 2, 3) 2px 0px 4px 0px 0 0px" },
        // A selector that names it, in the subject alone.
        .{ "document.styleSheets[0].insertRule('.box[style*=\"left: 1\"] { margin-left: 11px }', 0)", "rgb(1, 2, 3) 11px 0px 4px 0px 0 0px" },
        .{ "document.styleSheets[0].deleteRule(0)", "rgb(1, 2, 3) 2px 0px 4px 0px 0 0px" },
        // The element before it, by its own attribute.
        .{ "document.styleSheets[0].insertRule('[style*=\"top\"] + .box { margin-left: 12px }', 0); e.previousSibling.style.top = '1px'", "rgb(1, 2, 3) 12px 0px 4px 0px 0 0px" },
        .{ "document.styleSheets[0].deleteRule(0); e.previousSibling.removeAttribute('style')", "rgb(1, 2, 3) 2px 0px 4px 0px 0 0px" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        var script: [320]u8 = undefined;
        try page.run(step[0]);
        for ([_]usize{ 10, 11, 12 }) |left| {
            var want: [128]u8 = undefined;
            // What a rule that names the attribute says of a value it does not match.
            try expectText(page, try std.fmt.bufPrint(&script, "move({d})", .{left}), try std.fmt.bufPrint(&want, "{d}px {s}", .{ left, step[1] }));
        }
    }
    // Another element's loop between two of the first one's reads.
    try expectText(page, "for (let i = 0; i < 5; i++) { e.style.left = i + 'px'; cs.left; other.style.left = (9 - i) + 'px'; getComputedStyle(other).left; } [cs.left, cs.paddingTop, getComputedStyle(other).left, getComputedStyle(other).paddingTop, getComputedStyle(e, '::before').color].join(' ')", "4px 4px 5px 0px rgb(7, 7, 7)");
}

test "whatever can change which rules match an element is matched again: its names, what is around it, its state, a container's style, the sheets, a selector that names its style attribute" {
    try helpers.onFreshThread(changes);
}

fn anotherAtItsAddress() !void {
    const page = try open();
    defer page.close();
    // Elements of other rules made where the kept rules' element was.
    try page.run(
        \\for (let round = 0; round < 20; round++) {
        \\  let gone = document.createElement('p');
        \\  gone.className = 'box'; document.body.append(gone);
        \\  for (let i = 0; i < 4; i++) { gone.style.left = i + 'px'; getComputedStyle(gone).left; }
        \\  gone.remove(); gone = null;
        \\  collectNow();
        \\  for (let k = 0; k < 40; k++) {
        \\    const p = document.createElement('p');
        \\    document.body.append(p);
        \\    getComputedStyle(p).left;
        \\    p.style.left = '1px';
        \\    if (getComputedStyle(p).color !== 'rgb(0, 0, 0)') throw new Error('round ' + round + ': ' + getComputedStyle(p).color);
        \\    p.style.left = '2px';
        \\    if (getComputedStyle(p).marginLeft !== '0px') throw new Error('round ' + round + ': ' + getComputedStyle(p).marginLeft);
        \\    p.remove();
        \\  }
        \\}
    );
}

test "an element made where the last one was takes none of its rules" {
    try helpers.onFreshThread(anotherAtItsAddress);
}
