//! What the entry of an IntersectionObserver says of the time, which is that of the frame in the observer's own page, and of a root that does not see the target (GitHub #2500).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn expectNothing(page: helpers.Page) !void {
    try loop_settle.settle(page.browser);
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
    const left = try page.evaluate("String(left)");
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("0", left);
}

fn intersected() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; globalThis.left = 2; document.body.innerHTML = '<div id=root style="overflow: scroll; width: 100px; height: 100px"><div id=target style="height: 50px">t</div></div><iframe id=f></iframe>';
        \\const all = (r) => [r.x, r.y, r.width, r.height].join(); let frame = 0; requestAnimationFrame((now) => { frame = now; });
        \\const io = new IntersectionObserver((entries) => { const e = entries[0]; if (io.step !== 1) { io.step = 1;
        \\  if (e.time !== frame) wrong.push(`the time of its frame: ${e.time} and ${frame}`); if (e.rootBounds.width !== 100) wrong.push('the root: ' + all(e.rootBounds)); target.remove(); left--;
        // Taken out of the root.
        \\  } else { if (e.isIntersecting || all(e.rootBounds) !== '0,0,0,0') wrong.push('taken out: ' + all(e.rootBounds)); left--; io.disconnect(); } }, { root }); io.observe(target);
    );
    try expectNothing(page);
    // In a frame of the root, and by an observer of that frame: the time is the one of the page whose observer it is.
    try page.run(
        \\left = 2; const inner = f.contentDocument.body.appendChild(f.contentDocument.createElement('p')); inner.textContent = 'inner';
        \\const other = new IntersectionObserver(([e]) => { if (e.isIntersecting || all(e.rootBounds) !== '0,0,0,0') wrong.push('in a frame: ' + all(e.rootBounds)); other.disconnect(); left--; }, { root: document }); other.observe(inner);
        \\let theirs = 0; f.contentWindow.requestAnimationFrame((now) => { theirs = now; }); const own = new f.contentWindow.IntersectionObserver(([e]) => { if (e.time !== theirs) wrong.push(`in its page: ${e.time} and ${theirs}`); own.disconnect(); left--; }); own.observe(inner);
    );
    try expectNothing(page);
}

test "the entry of an IntersectionObserver has the time of its frame, and no bounds of a root that does not see the target (GitHub #2500)" {
    try helpers.onFreshThread(intersected);
}
