//! Shadow trees, and frames, in one another past the numbers at which a walk outward from a node stopped: 64, 256 and 1,024
//! (GitHub #842). Past them each gave the answer it had reached, with no error: an event told a listener of an element inside
//! a shadow tree it cannot see into, moveBefore() refused a move within one document, a policy violation was reported at the
//! document, and the outer documents stayed out of fullscreen.

const std = @import("std");
const html = @import("html");
const deep_page = @import("sel667_deep_page.zig");

/// Shadow trees in one another under `parent`: their roots, the outermost first.
const trees =
    \\globalThis.trees = (parent, count) => {
    \\  const roots = [];
    \\  for (let at = parent; roots.length < count; roots.push(at)) at = at.appendChild(document.createElement('div')).attachShadow({ mode: 'open' });
    \\  return roots;
    \\};
    \\
;

test "an event's relatedTarget is the host a listener can see, through 1,200 shadow trees" {
    try deep_page.run(trees ++
        \\const roots = trees(document.body, 1200);
        \\const inner = roots[1199].appendChild(document.createElement('b'));
        \\const ask = (parent, relatedTarget) => {
        \\  const at = parent.appendChild(document.createElement('i'));
        \\  let got;
        \\  at.addEventListener('ask', (e) => { got = e.relatedTarget; });
        \\  at.dispatchEvent(new MouseEvent('ask', { relatedTarget }));
        \\  return got;
        \\};
        \\equal(ask(document.body, inner) === roots[0].host, true);
        \\equal(ask(roots[0], inner) === roots[1].host, true);
        \\equal(ask(roots[799], inner) === roots[800].host, true);
        \\equal(ask(roots[1198], inner) === roots[1199].host, true);
        \\equal(ask(roots[1199], inner) === inner, true);
        \\// Out of a tree, and into one beside it.
        \\const near = roots[299].appendChild(document.createElement('b'));
        \\equal(ask(roots[1199], near) === near, true);
        \\const beside = trees(document.body, 400);
        \\equal(ask(beside[399], inner) === roots[0].host, true);
        \\equal(ask(roots[1199], beside[399].firstChild) === beside[0].host, true);
        \\equal(ask(trees(roots[599], 400)[399], inner) === roots[600].host, true);
        \\// In no document.
        \\const apart = trees(document.createElement('div'), 400);
        \\equal(ask(document.body, apart[399].appendChild(document.createElement('b'))) === apart[0].host, true);
    );
}

test "moveBefore() moves a node of the document into the innermost of 1,200 shadow trees, and out" {
    try deep_page.run(trees ++
        \\const roots = trees(document.body, 1200);
        \\const moved = document.body.appendChild(document.createElement('b'));
        \\roots[1199].moveBefore(moved, null);
        \\equal(moved.getRootNode() === roots[1199], true);
        \\equal(moved.getRootNode({ composed: true }) === document, true);
        \\document.body.moveBefore(moved, null);
        \\equal(moved.parentNode === document.body, true);
        \\let thrown = '';
        \\try { trees(document.createElement('div'), 1200)[1199].moveBefore(moved, null); } catch (e) { thrown = e.name; }
        \\equal(thrown, 'HierarchyRequestError');
    );
}

test "a policy violation 100 shadow trees deep is reported at its element" {
    try deep_page.on(struct {
        fn steps(page: deep_page.Page) anyerror!void {
            try page.run(trees ++
                \\document.head.appendChild(Object.assign(document.createElement('meta'), { httpEquiv: 'Content-Security-Policy', content: "style-src 'none'" }));
                \\globalThis.roots = trees(document.body, 100);
                \\globalThis.heard = [];
                \\for (const root of [roots[99], roots[0], document]) root.addEventListener('securitypolicyviolation', (e) => heard.push(e.target));
                \\globalThis.blocked = document.createElement('style');
                \\blocked.textContent = 'b { color: red }';
                \\roots[99].appendChild(blocked);
            );
            try page.settle();
            try page.run("equal(heard.map((target) => [blocked, roots[1].host, roots[0].host].indexOf(target)), [0, 1, 2]);");
        }
    }.steps);
}

test "an element 70 frames deep goes fullscreen with every frame around it, and leaves with them" {
    try deep_page.on(struct {
        fn steps(page: deep_page.Page) anyerror!void {
            try page.run(
                \\globalThis.documents = [document];
                \\while (documents.length <= 70) {
                \\  const last = documents.at(-1);
                \\  documents.push(last.body.appendChild(last.createElement('iframe')).contentDocument);
                \\}
                \\globalThis.inFullscreen = () => documents.filter((one) => one.fullscreenElement !== null).length;
            );
            try page.settle();
            html.user_activation.notifyActivation(page.browser.current_context.?.document_instance.?);
            try page.run(
                \\globalThis.answer = null;
                \\const last = documents.at(-1);
                \\last.body.appendChild(last.createElement('div')).requestFullscreen().then(() => { answer = 'entered'; }, (error) => { answer = String(error); });
            );
            try page.settle();
            try page.run("equal([answer, inFullscreen()], ['entered', 71]);");
            try page.run("documents.at(-1).exitFullscreen().then(() => { answer = 'left'; }, (error) => { answer = String(error); });");
            try page.settle();
            try page.run("equal([answer, inFullscreen()], ['left', 0]);");
        }
    }.steps);
}
