//! Lane sel667 (GitHub #672, [ruling sel667-3] B3a): a DOM query and a style
//! resolution read each element's data through one element_data.NodeReader
//! for the call - the scope's Browser found once - so every element the call
//! visits must be of that Browser. An element adopted from an iframe's
//! document into its parent's is: another document, the same Browser. These
//! tests match it in both documents through matches(), closest(),
//! querySelectorAll(), getComputedStyle and innerText's walk; Debug builds
//! check at every read that the element is of the reader's Browser and that
//! the read is the checked hook's (element_data.checkOfNode).
const std = @import("std");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

fn waitFor(page: helpers.Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const answer = try page.evaluate(source);
        defer std.testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "true")) return;
        _ = try page.browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

fn adoptedFromAFrame() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.a .b { color: rgb(200, 0, 0) } .b { background-color: rgb(1, 2, 3) }</style>';
        \\const f = document.createElement('iframe');
        \\f.srcdoc = '<style>.a > .b { color: rgb(0, 0, 200) }</style><div class="a"><p class="b" id="p">x</p><span class="c">y</span></div>';
        \\document.body.append(f);
    );
    try waitFor(page, "String(document.querySelector('iframe').contentDocument?.getElementById('p') != null)");
    try page.run(
        \\const fd = document.querySelector('iframe').contentDocument;
        \\const p = fd.getElementById('p');
        \\const check = (ok, what) => { if (!ok) throw new Error(what); };
        \\// In the frame's own document.
        \\check(p.matches('.a .b') && p.matches('div > p.b') && !p.matches('.c'), 'matches in the frame');
        \\check(p.closest('.a') === p.parentNode && p.closest('section') === null, 'closest in the frame');
        \\check(fd.querySelectorAll('.a .b').length === 1 && fd.querySelectorAll('.a *').length === 2, 'querySelectorAll in the frame');
        \\check(getComputedStyle(p).color === 'rgb(0, 0, 200)', 'the frame sheet styles p: ' + getComputedStyle(p).color);
        \\fd.body.innerText;
        \\// Adopted into the parent's document: another document, the same Browser.
        \\const div = document.adoptNode(p.parentNode);
        \\document.body.append(div);
        \\check(p.ownerDocument === document, 'adopted');
        \\check(p.matches('.a .b') && p.matches('div > p.b') && !p.matches('.c'), 'matches after the adoption');
        \\check(p.closest('.a') === div && p.closest('body') === document.body, 'closest after the adoption');
        \\check(document.querySelectorAll('.a .b').length === 1 && document.querySelectorAll('body .a > *').length === 2, 'querySelectorAll after the adoption');
        \\check(getComputedStyle(p).color === 'rgb(200, 0, 0)', 'the parent sheet styles p: ' + getComputedStyle(p).color);
        \\check(getComputedStyle(p).backgroundColor === 'rgb(1, 2, 3)', '.b after the adoption');
        \\document.body.innerText;
        \\// And a class changed between two matches.
        \\p.className = 'z';
        \\check(!p.matches('.a .b') && p.matches('.a .z'), 'a class changed between matches');
        \\check(getComputedStyle(p).color !== 'rgb(200, 0, 0)', 'a class changed between styles');
    );
}

test "an element adopted from a frame's document into its parent's matches and styles in both" {
    try helpers.onFreshThread(adoptedFromAFrame);
}
