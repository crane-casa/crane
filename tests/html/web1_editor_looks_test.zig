//! Whether a link can have the focus asks for the editor around it (HTML 6.6.2), of each link of a page: a page that nobody edits answers that with no walk, however deep its links are
//! (GitHub #2637). And it stays right when an editor comes and goes, by every way that one comes by.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const html = @import("html");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const links = 50;
const depth = 20;
const page_of_links = std.fmt.comptimePrint(
    \\document.body.innerHTML = '<div>'.repeat({d}) + '<p><a href="/x">x</a></p>'.repeat({d}) + '</div>'.repeat({d});
    \\globalThis.links = [...document.querySelectorAll('a')];
    \\globalThis.can = (link) => {{ link.focus(); const has = document.activeElement === link; link.blur(); return has; }};
, .{ depth, links, depth });

fn elementOf(page: helpers.Page, source: []const u8) !*runtime.Instance {
    const held = try page.browser.evaluateScript(source);
    defer held.release();
    return engine.convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse error.NoElement;
}

/// How many elements the question for all links of the page looks at, which can have the focus but for `without` of them.
fn looks(page: helpers.Page, without: usize) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const before = dom.tree_ordered_map.queryStats(document).editor_looks;
    var refused: usize = 0;
    for (0..links) |i| {
        var buffer: [32]u8 = undefined;
        if (!html.focus.isFocusableArea(try elementOf(page, try std.fmt.bufPrint(&buffer, "links[{d}]", .{i})))) refused += 1;
    }
    try testing.expectEqual(without, refused);
    return dom.tree_ordered_map.queryStats(document).editor_looks - before;
}

fn counted() !void {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_links);
    try testing.expectEqual(0, try looks(page, 0));
    // With an editor around one of them, which is asked for two elements; the others for those around them, and for none twice.
    try page.run("links[7].parentNode.contentEditable = true;");
    const now = try looks(page, 1);
    errdefer std.debug.print("{d} looks for {d} links\n", .{ now, links });
    try testing.expect(now >= links and now <= links * (depth + 6));
}

test "a page that nobody edits is not walked for an editor around each link (GitHub #2637)" {
    try helpers.onFreshThread(counted);
}

/// Each leaves `link`, in a new document.
const ways = [_][]const u8{
    "const p = links[0].parentNode; p.setAttribute('contenteditable', ''); globalThis.link = links[0];",
    "links[0].parentNode.contentEditable = 'plaintext-only'; globalThis.link = links[0];",
    "const name = document.createAttribute('contenteditable'); name.value = 'true'; links[0].parentNode.setAttributeNode(name); globalThis.link = links[0];",
    "links[0].parentNode.toggleAttribute('contenteditable'); globalThis.link = links[0];",
    "const d = document.body.appendChild(document.createElement('div')); d.innerHTML = '<p contenteditable><b><a href=/y>y</a></b></p>'; globalThis.link = d.querySelector('a');",
    "document.body.insertAdjacentHTML('beforeend', '<p contenteditable=true><a href=/y id=y>y</a></p>'); globalThis.link = document.getElementById('y');",
    // From another document: adopted, and copied.
    "const other = document.implementation.createHTMLDocument(''); other.body.innerHTML = '<p contenteditable><a href=/y>y</a></p>'; globalThis.link = document.body.appendChild(other.body.firstChild).firstChild;",
    "const other = document.implementation.createHTMLDocument(''); other.body.innerHTML = '<p contenteditable><a href=/y>y</a></p>'; globalThis.link = document.body.appendChild(document.importNode(other.body.firstChild, true)).firstChild;",
    "const other = new DOMParser().parseFromString('<p contenteditable><a href=/y>y</a></p>', 'text/html'); globalThis.link = document.body.appendChild(other.body.firstChild).firstChild;",
    "const t = document.createElement('template'); t.innerHTML = '<p contenteditable><a href=/y>y</a></p>'; globalThis.link = document.body.appendChild(t.content.cloneNode(true).firstChild).firstChild;",
    "const t = document.createElement('template'); t.innerHTML = '<p contenteditable><a href=/y>y</a></p>'; globalThis.link = document.body.appendChild(document.importNode(t.content, true).firstChild).firstChild;",
    "document.open(); document.write('<p contenteditable><a href=/y>y</a></p>'); document.close(); globalThis.link = document.querySelector('a');",
    "document.designMode = 'on'; globalThis.link = links[0];",
};

fn everyWay() !void {
    for (ways) |way| {
        errdefer std.debug.print("{s}\n", .{way});
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(page_of_links);
        try testing.expect(html.focus.isFocusableArea(try elementOf(page, "links[0]")));
        try page.run(way);
        try testing.expect(!html.focus.isFocusableArea(try elementOf(page, "link")));
        try page.run("document.designMode = 'off'; for (const p of document.querySelectorAll('[contenteditable]')) p.removeAttribute('contenteditable');");
        try testing.expect(html.focus.isFocusableArea(try elementOf(page, "link")));
    }
}

test "a link in an editor is no focusable area, whatever way the editor came, and is one again when that goes" {
    try helpers.onFreshThread(everyWay);
}

fn around() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div contenteditable><a href=/a id=in>a</a><p contenteditable=false><a href=/b id=out>b</a><i contenteditable><a href=/c id=again>c</a></i></p>' +
        \\  '<a href=/d id=own contenteditable>d</a><svg><a href=/e id=drawn><text>e</text></a></svg><p contenteditable=nonsense><a href=/f id=inherits>f</a></p></div><a href=/g id=beside>g</a>';
        \\const host = document.body.appendChild(document.createElement('div')); host.contentEditable = true;
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<a href=/h>h</a>'; globalThis.shadowed = host.shadowRoot.firstChild;
    );
    for ([_]struct { []const u8, bool }{
        .{ "document.getElementById('in')", false },    .{ "document.getElementById('out')", true },   .{ "document.getElementById('again')", false },
        .{ "document.getElementById('own')", true },    .{ "document.getElementById('drawn')", true }, .{ "document.getElementById('inherits')", false },
        .{ "document.getElementById('beside')", true }, .{ "shadowed", true },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqual(case[1], html.focus.isFocusableArea(try elementOf(page, case[0])));
    }
}

test "an editor ends where contenteditable=false stands, at a shadow tree and in a drawing" {
    try helpers.onFreshThread(around);
}
