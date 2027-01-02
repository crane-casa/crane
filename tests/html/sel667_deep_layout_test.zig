//! Reading the geometry of a page 16,384 elements deep (GitHub #830). Layout made a box for each element with a call for each
//! level, so any of these reads ended the process: at 8,192 levels in the release build, on a main thread's stack. No box is
//! made past a written depth now (src/platform/kit/html_layout/box_tree.zig, max_depth), and an element with no box measures 0
//! by 0.

const std = @import("std");
const platform = @import("platform");
const deep_page = @import("sel667_deep_page.zig");

/// `source` on a deep page, on a main thread's stack: the testing platform lays pages out, as a headless Crane does.
fn read(comptime source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    // (A step that calls itself for a box takes half a kilobyte of this stack and more for a level: it does not reach the bottom of sixteen thousand.)
    try deep_page.runOnMainStack("LEVELS = 16384; globalThis.none = (r) => [r.x, r.y, r.width, r.height];" ++ source);
}

test "getBoundingClientRect() and getClientRects() of an element 16,384 deep answer that it has no box" {
    try read(
        \\const b = deep(document.body);
        \\b.append('text');
        \\equal(none(b.getBoundingClientRect()), [0, 0, 0, 0]);
        \\equal(b.getClientRects().length, 0);
        \\equal(document.body.getBoundingClientRect().width > 0, true);
    );
}

test "offsetWidth, clientWidth, scrollWidth, scrollHeight and offsetParent are read on a page 16,384 deep" {
    try read(
        \\const b = deep(document.body);
        \\equal([b.offsetWidth, b.offsetHeight, b.clientWidth, b.scrollWidth, b.scrollHeight, b.offsetParent], [0, 0, 0, 0, 0, null]);
        \\equal([document.body.offsetWidth > 0, document.documentElement.scrollHeight > 0], [true, true]);
    );
}

test "elementFromPoint() finds the deepest element with a box on a page 16,384 deep" {
    try read(
        \\const b = deep(document.body);
        \\let at = document.body.firstChild;
        \\for (let i = 0; i < 100; i++) at = at.firstChild;
        \\at.style.height = '20px';
        \\const hit = document.elementFromPoint(1, 1);
        \\equal([hit !== null, hit !== b, document.body.contains(hit)], [true, true, true]);
        \\equal(document.elementsFromPoint(1, 1).length >= 100, true);
    );
}

test "checkVisibility() of an element 16,384 deep is false: it has no box" {
    try read(
        \\const b = deep(document.body);
        \\equal([b.checkVisibility(), document.body.checkVisibility()], [false, true]);
    );
}

test "scrollIntoView() of an element 16,384 deep scrolls nothing" {
    try read(
        \\const b = deep(document.body);
        \\b.scrollIntoView();
        \\equal([scrollX, scrollY], [0, 0]);
    );
}

test "inline boxes, inline blocks and flex containers 16,384 deep are laid out to the depth a box can have" {
    try read(
        \\for (const [name, display] of [['span', ''], ['div', 'inline-block'], ['div', 'flex']]) {
        \\  document.body.textContent = '';
        \\  const b = deep(document.body, () => { const e = document.createElement(name); if (display) e.style.display = display; return e; });
        \\  b.append('text');
        \\  equal([name, display, b.getBoundingClientRect().width], [name, display, 0]);
        \\  equal(document.body.firstChild.getClientRects().length, 1);
        \\}
    );
}

test "a page 16,384 deep that is changed and read again, and that shrinks to a few elements" {
    try read(
        \\const b = deep(document.body);
        \\equal(b.offsetWidth, 0);
        \\const first = document.body.insertBefore(document.createElement('p'), document.body.firstChild);
        \\first.textContent = 'text';
        \\equal([first.offsetHeight > 0, b.offsetWidth], [true, 0]);
        \\b.append(document.createElement('i'), 'more');
        \\equal([b.offsetWidth, b.firstChild.getClientRects().length], [0, 0]);
        \\const chain = document.body.lastChild;
        \\chain.remove();
        \\document.body.append(b);
        \\equal([b.offsetWidth > 0, b.offsetHeight > 0], [true, true]);
        \\document.body.append(chain);
        \\equal([b.offsetWidth > 0, chain.offsetWidth > 0], [true, true]);
    );
}
