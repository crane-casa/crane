//! A media element that is made in one document and put in another delays the load event of the one it is in (HTML 13.2.7, "the end", step 8). A template's contents are in a document of their own, so
//! `template.content.cloneNode(true)`, as pages are made by components, makes such ones: their page waited for the end of a delay that the other document was told of, and never had its load event.
//! WPT: html/semantics/embedded-content/the-video-element/video-poster-clone-template.html, which Chrome 160, Firefox 162 and Safari 27.2 pass.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn loads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.L = [];
        \\const frame = (name, script) => { const f = document.createElement('iframe'); f.onload = () => L.push(name); f.srcdoc = `<body><script>${script}<\/script>`; document.body.append(f); return f; };
        \\const made = `const t = document.createElement('template'); t.innerHTML = '<video src="data:video/mp4,none"></video><audio src="data:audio/mp4,none"></audio>'; const c = t.content.cloneNode(true);`;
        \\frame('put in', made + 'document.body.append(c);');
        \\frame('left out', made);
        \\frame('taken out', `const v = document.createElement('video'); v.src = 'data:video/mp4,none'; document.implementation.createHTMLDocument('').adoptNode(v);`);
        \\frame('later', made + 'setTimeout(() => document.body.append(c));');
    );
    try page.settle();
    const said = try page.evaluate("L.sort().join(', ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("later, left out, put in, taken out", said);
}

test "a video out of a template delays the load event of the page that it is put in, and no longer than it takes" {
    try helpers.onFreshThread(loads);
}
