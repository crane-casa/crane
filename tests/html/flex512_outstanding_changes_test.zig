//! Which transitions begin when an animation moves a value that others inherit: none. The element's own values are as they were, and what an animation says is said
//! anew in each frame (CSS Transitions 2 3, "before-change style"). So Firefox 162 has it; Chrome 160 begins one for each. In Crane it hung on what had happened
//! before: an element that had got another opacity some time ago, which nothing below it inherits, left that change outstanding for what is below, and the next frame
//! of an animation above began a transition there (found by random pages, GitHub #1983).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn jumps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.a::before { content: "x"; transition: color 100s } .b { transition: color 100s } .o { opacity: 0.5 }</style>';
        \\const read = (e) => (getComputedStyle(e, '::before').color, getComputedStyle(e).color, document.body.clientHeight);
        \\for (const laid_out of [false, true]) for (const before of ['nothing', 'the element', 'the one above it']) for (const end of ['cancel', 'keyframes']) {
        \\  document.body.innerHTML = '<div><section><p class="a b">text</p></section></div>';
        \\  const div = document.querySelector('div'), section = div.firstChild, p = section.firstChild; read(p); if (laid_out) p.getBoundingClientRect();
        \\  const animation = div.animate({ color: ['rgb(9, 9, 9)', 'rgb(9, 9, 9)'] }, 1e9); read(p);
        \\  if (before === 'the element') p.classList.add('o'); else if (before !== 'nothing') section.classList.add('o');
        \\  read(p);
        \\  if (end === 'cancel') animation.cancel(); else animation.effect.setKeyframes({ color: ['rgb(99, 9, 9)', 'rgb(99, 9, 9)'] });
        \\  read(p);
        \\  const begun = document.getAnimations().filter((t) => t !== animation).map((t) => t.transitionProperty + (t.effect.pseudoElement ?? '')).join();
        \\  if (begun) throw new Error([laid_out, before, end].join(', ') + ': ' + begun);
        \\  // A change of what the element itself has begins them as ever, and in its ::before, which inherits it (so in Chrome 160, Firefox 162 and Safari 27.3; GitHub #2652).
        \\  p.style.color = 'rgb(1, 2, 3)'; read(p);
        \\  const own = document.getAnimations().filter((t) => t !== animation).map((t) => t.transitionProperty + (t.effect.pseudoElement ?? '')).sort().join();
        \\  if (own !== 'color,color::before') throw new Error([laid_out, before, end].join(', ') + ': its own: ' + own);
        \\}
    );
}

test "an animation that moves an inherited value begins no transition, whatever changed before" {
    try helpers.onFreshThread(jumps);
}
