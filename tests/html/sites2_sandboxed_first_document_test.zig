//! GitHub #2572: the first, empty document of a sandboxed frame is of an opaque origin, and so its container's `contentDocument` is null, as it is once the frame has
//! loaded anything. A script that walks into the frames of a page went into this one and ended with a SecurityError at the document's window.
//!
//! Chrome 160, Firefox 162 and Safari 27.3 have it so in each of these documents.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn hidden() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const frame = (D, set) => { const f = D.createElement('iframe'); set?.(f); D.body.append(f); return f; };
        \\const plain = frame(document), written = frame(document); written.contentDocument.open(); written.contentDocument.write('<body>'); written.contentDocument.close();
        \\const made = { 'from script': (D) => frame(D, (f) => f.setAttribute('sandbox', '')), 'from markup': (D) => { const d = D.createElement('div'); d.innerHTML = '<iframe sandbox="allow-scripts"></iframe>'; D.body.append(d); return d.firstChild; },
        \\  'allow-same-origin': (D) => frame(D, (f) => f.sandbox = 'allow-same-origin'), 'sandboxed later': (D) => { const f = frame(D); f.sandbox = ''; return f; }, 'plain': (D) => frame(D) };
        \\const wrong = []; for (const [where, D] of [['the page', document], ['a frame', plain.contentDocument], ['a written frame', written.contentDocument]]) for (const [how, make] of Object.entries(made)) {
        \\  const f = make(D), opaque = how.startsWith('from'); if ((f.contentDocument === null) !== opaque) wrong.push(`${how}, in ${where}: ${f.contentDocument}`);
        \\  let window; try { window = String(f.contentWindow.document === f.contentDocument); } catch (e) { window = e.name; } if (window !== (opaque ? 'SecurityError' : 'true')) wrong.push(`${how}, in ${where}, its window: ${window}`);
        \\}
        \\if (wrong.length) throw new Error(wrong.join('\n'));
    );
}

test "contentDocument of a sandboxed frame is null from the first, in the page and in a frame of it" {
    try helpers.onFreshThread(hidden);
}
