//! A frame is as large as its container's box, whoever changed that: what is in the frame has its places for the new size when it is asked for them next, and not only when
//! the frame itself was asked (GitHub #1930). A rule of the page around it is the change that no element tells of.
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// For each change: how wide a paragraph in the frame is and how high a box of `100vh`, before it and after it; the frame's window, the style of the paragraph and
/// its rectangles then; the frame itself, and the paragraph once more.
const page_script =
    \\const said = [];
    \\const rows = {
    \\  'insertRule': (s) => s.sheet.insertRule('#f { width: 160px }', 1),
    \\  'a declaration': (s) => { s.sheet.cssRules[0].style.width = '160px'; },
    \\  'cssText': (s) => { s.sheet.cssRules[0].style.cssText = 'width: 160px; height: 200px; border: 0'; },
    \\  'a selector': (s) => { s.sheet.cssRules[2].selectorText = '#f'; },
    \\  'deleteRule': (s) => s.sheet.deleteRule(0),
    \\  'media of the element': (s) => { s.nextSibling.media = 'all'; },
    \\  'a media rule': (s) => { s.sheet.cssRules[3].media.mediaText = 'all'; },
    \\  'adoptedStyleSheets': (s) => { const c = new CSSStyleSheet(); c.replaceSync('#f { width: 160px }'); document.adoptedStyleSheets = [c]; },
    \\  'replaceSync': () => mine.replaceSync('#f { width: 160px }'),
    \\  'disabled': (s) => { s.nextSibling.nextSibling.sheet.disabled = false; },
    \\  'what is around it': (s) => { s.sheet.cssRules[1].style.width = '160px'; f.style.width = '100%'; f.offsetWidth; s.sheet.cssRules[1].style.width = '120px'; },
    \\  'its height': (s) => { s.sheet.cssRules[0].style.height = '80px'; },
    \\  'display: none': (s) => s.sheet.insertRule('#f { display: none }', 4),
    \\  'a class': () => { f.className = 'n'; },
    \\  'the attribute': () => { f.style.width = '160px'; },
    \\};
    \\const mine = new CSSStyleSheet();
    \\for (const deep of [1, 2]) for (const [name, change] of Object.entries(rows)) {
    \\  mine.replaceSync(''); document.adoptedStyleSheets = [mine];
    \\  document.head.innerHTML = '<style>iframe { width: 600px; height: 200px; border: 0 } #w { width: 700px } #x { width: 160px } @media print { #f { width: 160px } } .n { width: 160px }</style><style media=print>#f { width: 160px }</style><style>#f { width: 160px }</style>';
    \\  const s = document.head.firstChild; s.nextSibling.nextSibling.sheet.disabled = true;
    \\  document.body.innerHTML = '<div id=w><iframe id=f></iframe></div>';
    \\  let inner = f.contentDocument;
    \\  for (let k = 1; k < deep; k++) { inner.body.innerHTML = '<style>body { margin: 0 } iframe { width: 100%; height: 100%; border: 0; display: block }</style><iframe></iframe>'; inner = inner.querySelector('iframe').contentDocument; }
    \\  inner.body.innerHTML = '<style>body { margin: 0 } #v { height: 100vh }</style><p id=p>one</p><div id=v></div>';
    \\  const p = inner.getElementById('p'), v = inner.getElementById('v');
    \\  const row = [p.offsetWidth, v.offsetHeight]; change(s); row.push(p.offsetWidth, v.offsetHeight, inner.defaultView.innerWidth, inner.defaultView.getComputedStyle(p).width, p.getClientRects().length, f.offsetWidth, p.offsetWidth);
    \\  said.push((deep - 1 ? 'a frame of a frame, ' : '') + name + ': ' + row.join(' '));
    \\}
;

/// Chrome 160, Firefox 162 and Safari 27.3 say the same, but where the frame has no box: a window without one is 0 by 0 px and what is in it has no style, as in Firefox.
/// (In Chrome the window keeps its size, in Safari all of it does.)
const answers =
    \\insertRule: 600 200 160 200 160 160px 1 160 160
    \\a declaration: 600 200 160 200 160 160px 1 160 160
    \\cssText: 600 200 160 200 160 160px 1 160 160
    \\a selector: 600 200 160 200 160 160px 1 160 160
    \\deleteRule: 600 200 300 150 300 300px 1 304 300
    \\media of the element: 600 200 160 200 160 160px 1 160 160
    \\a media rule: 600 200 160 200 160 160px 1 160 160
    \\adoptedStyleSheets: 600 200 160 200 160 160px 1 160 160
    \\replaceSync: 600 200 160 200 160 160px 1 160 160
    \\disabled: 600 200 160 200 160 160px 1 160 160
    \\what is around it: 600 200 120 200 120 120px 1 120 120
    \\its height: 600 200 600 80 600 600px 1 600 600
    \\display: none: 600 200 0 0 0  0 0 0
    \\a class: 600 200 160 200 160 160px 1 160 160
    \\the attribute: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, insertRule: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, a declaration: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, cssText: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, a selector: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, deleteRule: 600 200 300 150 300 300px 1 304 300
    \\a frame of a frame, media of the element: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, a media rule: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, adoptedStyleSheets: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, replaceSync: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, disabled: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, what is around it: 600 200 120 200 120 120px 1 120 120
    \\a frame of a frame, its height: 600 200 600 80 600 600px 1 600 600
    \\a frame of a frame, display: none: 600 200 0 0 0  0 0 0
    \\a frame of a frame, a class: 600 200 160 200 160 160px 1 160 160
    \\a frame of a frame, the attribute: 600 200 160 200 160 160px 1 160 160
;

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { " ++ page_script ++ " return said.join('\\n'); })()");
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings(answers, said);
}

test "what is in a frame stands for the size that a rule of the page around it gives the frame now" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(sizes);
}
