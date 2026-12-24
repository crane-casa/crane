//! ins653 (GitHub #1140): a page draws its icons with `<svg><use href="#name"></use></svg>`, a hundred of them easily, and every insertion, removal and attribute
//! change anywhere in it was held against each: whether the change is inside what the icon shows, and, for one that may move an ID, a check of each
//! that waits for its turn. An insertion in a page of a hundred icons cost 87 times Chrome's.
//!
//! - it engages: a change of what no icon shows asks none of them, whatever IDs come and go with it, and an ID that some name asks those alone;
//! - what an icon shows is still what SVG 2 5.5.1 says: "all mutations to the referenced document subtree are reflected in the shadow tree", and the
//!   referenced element is the first in tree order that has the ID, in the tree that the `use` element is in.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const h = @import("edges_node_holders_helpers.zig");

const Out = std.ArrayList(u8);

/// The markup of `node`, with what each `use` element in it shows in brackets. (An element with nothing in it has no end tag.)
fn print(out: *Out, node: *dom.NodeBase) !void {
    if (node.node_type == dom.NodeBase.TEXT_NODE) return out.appendSlice(testing.allocator, dom.character_data.dataOf(node.instance()).?);
    if (node.node_type != dom.NodeBase.ELEMENT_NODE) return;
    const data = dom.element_data.of(node.instance()).?;
    try out.print(testing.allocator, "<{s}", .{data.localName()});
    for (0..data.getAttributeCount()) |i| if (data.attributeAt(i)) |a| if (!std.mem.eql(u8, a.local_name, "href")) try out.print(testing.allocator, " {s}={s}", .{ a.local_name, a.value });
    try out.append(testing.allocator, '>');
    var child = node.firstChild();
    while (child) |at| : (child = at.next_sibling) try print(out, at);
    if (node.firstChild() != null) try out.print(testing.allocator, "</{s}>", .{data.localName()});
    if (std.mem.eql(u8, data.localName(), "use")) try shows(out, node.instance());
}

/// What the `use` element `icon` shows.
fn shows(out: *Out, icon: *runtime.Instance) anyerror!void {
    try out.append(testing.allocator, '[');
    if (dom.custom_elements.shadowRootOf(icon)) |shadow| {
        var child = dom.instance_bridge.getNodeBase(shadow).?.firstChild();
        while (child) |at| : (child = at.next_sibling) try print(out, at);
    }
    try out.append(testing.allocator, ']');
}

/// The element that script calls `name`.
fn elementOf(page: h.Page, name: []const u8) !*runtime.Instance {
    const held = try page.browser.evaluateScript(name);
    defer held.release();
    return engine.convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse error.NotAPlatformObject;
}

/// `script` runs, and then `icon`, a script's name for a `use` element, shows `want`.
fn expectShown(page: h.Page, script: []const u8, icon: []const u8, want: []const u8) !void {
    try page.run(script);
    try page.settle();
    var out: Out = .empty;
    defer out.deinit(testing.allocator);
    try shows(&out, try elementOf(page, icon));
    if (std.mem.eql(u8, out.items, want)) return;
    std.debug.print("after {s}\n  {s} shows {s}\n  not {s}\n", .{ script, icon, out.items, want });
    return error.OtherIcon;
}

const icons =
    \\globalThis.$ = (id) => document.getElementById(id); globalThis.svg = (name) => document.createElementNS('http://www.w3.org/2000/svg', name);
    \\document.body.innerHTML = '<svg id=sheet><defs>' + ['a', 'b', 'c', 'd', 'e'].map((n) => `<symbol id=${n}><g><path d=${n} /></g></symbol>`).join('') + '</defs></svg>' +
    \\  '<p id=row>' + Array.from({ length: 40 }, (_, k) => `<svg class=icon><use href="#${'abcde'[k % 5]}" /></svg>`).join('') + '</p><ul id=list><li>1</li><li>2</li></ul><div id=box>text</div>' +
    \\  // Of another file, which no ID of the page concerns (nobody answers there).
    \\  '<svg>' + '<use href="http://127.0.0.1:65533/icons.svg#a" />'.repeat(10) + '</svg>';
    \\globalThis.uses = [...document.querySelectorAll('use')]; globalThis.li = document.createElement('li'); globalThis.li2 = Object.assign(document.createElement('li'), { id: 'own' });
    \\globalThis.text = $('box').firstChild;
;

/// Changes of what no icon shows, most of them with an ID that none names.
const elsewhere = [_][]const u8{
    "$('list').append(li); li.remove();",
    "$('list').append(li2); li2.remove();",
    "$('list').insertBefore(li2, $('list').firstChild); $('list').append(li2); li2.remove();",
    "$('box').setAttribute('data-k', 'v');",
    "$('box').className = 'x'; $('box').className = '';",
    "text.data = 'other'; text.data = 'text';",
    "$('box').style.color = 'red'; $('box').removeAttribute('style');",
    "const box = $('box'); box.id = 'other'; box.id = 'box';",
    "$('box').innerHTML = '<b id=x1>1</b><b id=x2>2</b>'; $('box').textContent = 'text'; globalThis.text = $('box').firstChild;",
    "$('row').firstChild.setAttribute('class', 'big'); $('row').firstChild.setAttribute('class', 'icon');",
    "const s = svg('svg'); s.append(svg('rect')); s.id = 'mine'; $('box').append(s); s.firstChild.setAttribute('x', 1); s.remove();",
};

fn asksNone() !void {
    if (@import("builtin").mode != .debug) return;
    const page = try h.Page.open();
    defer page.close();
    try page.run(icons);
    try page.settle();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    var failed = false;
    inline for (elsewhere) |change| {
        const before = counts.icons_asked;
        try page.run("for (let i = 0; i < 20; i++) { " ++ change ++ " }");
        try page.settle();
        if (counts.icons_asked != before) {
            std.debug.print("{d} icons were asked about 20 times {s}\n", .{ counts.icons_asked - before, change });
            failed = true;
        }
    }
    try testing.expect(!failed);
    // An ID that eight of them name asks those.
    try page.run("$('a').remove();");
    try page.settle();
    try testing.expectEqual(@as(u64, 8), counts.icons_asked);
    try page.run("for (const u of uses) if (u.getAttribute('href') === '#a') globalThis.one = u;");
    try expectShown(page, "$('sheet').firstChild.insertAdjacentHTML('beforeend', '<symbol id=a><circle /></symbol>');", "one", "[<symbol id=a><circle></symbol>]");
}

test "a change of what no icon shows asks no icon, and an ID that some name asks those alone" {
    try h.onFreshThread(asksNone);
}

const Step = struct { []const u8, []const u8, []const u8 };

fn follow(page: h.Page, steps: []const Step) !void {
    for (steps) |step| try expectShown(page, step[0], step[1], step[2]);
}

fn followsWhatItShows() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.$ = (id) => document.getElementById(id); globalThis.svg = (name) => document.createElementNS('http://www.w3.org/2000/svg', name);
        \\document.body.innerHTML = '<svg><defs><symbol id=a><g><text>one</text><foreignObject><p>html</p></foreignObject></g></symbol><g id=b><use id=inner href="#c" /></g><path id=c /></defs></svg>' +
        \\  '<svg><use id=u href="#a" /><use id=v href="#b" /><use id=w href="#later" /></svg><div id=box></div>';
        \\globalThis.u = $('u'); globalThis.v = $('v'); globalThis.w = $('w'); globalThis.a = $('a'); globalThis.b = $('b'); globalThis.c = $('c'); globalThis.box = $('box');
    );
    try follow(page, &.{
        .{ "", "u", "[<symbol id=a><g><text>one</text></g></symbol>]" },
        .{ "", "v", "[<g id=b><use id=inner>[<path id=c>]</g>]" },
        // Its children, their data and their attributes, at any depth.
        .{ "a.querySelector('text').firstChild.data = 'two';", "u", "[<symbol id=a><g><text>two</text></g></symbol>]" },
        .{ "a.querySelector('text').setAttribute('x', 3);", "u", "[<symbol id=a><g><text x=3>two</text></g></symbol>]" },
        .{ "a.setAttribute('viewBox', '0'); a.firstChild.append(svg('path')); a.querySelector('text').remove();", "u", "[<symbol id=a viewBox=0><g><path></g></symbol>]" },
        .{ "a.querySelector('path').style.fill = 'red';", "u", "[<symbol id=a viewBox=0><g><path style=fill: red;></g></symbol>]" },
        // What is in it and no part of it: HTML's.
        .{ "a.querySelector('p').textContent = 'other'; a.firstChild.append(document.createElement('b'));", "u", "[<symbol id=a viewBox=0><g><path style=fill: red;></g></symbol>]" },
        // Through a `use` element in what it shows.
        .{ "c.setAttribute('d', 'M0');", "v", "[<g id=b><use id=inner>[<path id=c d=M0>]</g>]" },
        .{ "$('inner').setAttribute('href', '#a');", "v", "[<g id=b><use id=inner>[<symbol id=a viewBox=0><g><path style=fill: red;></g></symbol>]</g>]" },
        // An ID that nothing had comes with a subtree of HTML's, with an attribute, and goes with both.
        .{ "box.innerHTML = '<p><i><svg><rect id=later /></svg></i></p>';", "w", "[<rect id=later>]" },
        .{ "box.textContent = '';", "w", "[]" },
        .{ "b.id = 'later';", "w", "[<g id=later><use id=inner>[<symbol id=a viewBox=0><g><path style=fill: red;></g></symbol>]</g>]" },
        .{ "", "v", "[]" },
        .{ "b.removeAttribute('id');", "w", "[]" },
        .{ "b.id = 'b';", "v", "[<g id=b><use id=inner>[<symbol id=a viewBox=0><g><path style=fill: red;></g></symbol>]</g>]" },
        // The first in tree order that has it, whichever comes and goes.
        .{ "document.body.insertAdjacentHTML('afterbegin', '<svg id=first><circle id=a /></svg>');", "u", "[<circle id=a>]" },
        .{ "$('first').firstChild.setAttribute('r', 1);", "u", "[<circle id=a r=1>]" },
        .{ "a.setAttribute('viewBox', '1');", "u", "[<circle id=a r=1>]" },
        .{ "document.body.append($('first'));", "u", "[<symbol id=a viewBox=1><g><path style=fill: red;></g></symbol>]" },
        // Changed where nobody looks, between its going and its coming back.
        .{ "{ const at = a.parentNode; a.remove(); a.setAttribute('viewBox', '2'); at.append(a); }", "u", "[<symbol id=a viewBox=2><g><path style=fill: red;></g></symbol>]" },
        .{ "{ const at = a.parentNode, svgs = at.parentNode; at.remove(); a.setAttribute('viewBox', '3'); svgs.append(at); }", "u", "[<symbol id=a viewBox=3><g><path style=fill: red;></g></symbol>]" },
        .{ "a.remove();", "u", "[<circle id=a r=1>]" },
        .{ "$('first').remove();", "u", "[]" },
        // And its own reference.
        .{ "u.setAttribute('href', '#c');", "u", "[<path id=c d=M0>]" },
        .{ "c.setAttribute('d', 'M1');", "u", "[<path id=c d=M1>]" },
    });
}

test "an icon follows the subtree it shows, and the ID it names" {
    try h.onFreshThread(followsWhatItShows);
}

fn inAShadowTree() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.svg = (name) => document.createElementNS('http://www.w3.org/2000/svg', name);
        \\document.body.innerHTML = '<svg><path id=a d=outer /></svg><svg><use href="#a" /></svg><div></div><div></div>'; globalThis.outer = document.querySelector('use');
        \\globalThis.host = document.querySelector('div'); globalThis.other = host.nextSibling; globalThis.root = host.attachShadow({ mode: 'open' }); root.innerHTML = '<svg><path id=a d=inner /></svg><svg><use href="#a" /></svg>'; globalThis.own = root.querySelector('use');
    );
    try follow(page, &.{
        .{ "", "outer", "[<path id=a d=outer>]" },
        .{ "", "own", "[<path id=a d=inner>]" },
        .{ "root.getElementById('a').setAttribute('d', 'changed');", "own", "[<path id=a d=changed>]" },
        .{ "", "outer", "[<path id=a d=outer>]" },
        .{ "root.getElementById('a').id = 'z';", "own", "[]" },
        .{ "root.firstChild.innerHTML = '<rect id=a />';", "own", "[<rect id=a>]" },
        .{ "document.getElementById('a').remove();", "outer", "[]" },
        .{ "", "own", "[<rect id=a>]" },
        // Out of the page with its host, changed there, and back.
        .{ "host.remove(); root.firstChild.firstChild.setAttribute('x', 1); document.body.append(host);", "own", "[<rect id=a x=1>]" },
        // An icon that comes later, and one that is moved to another tree.
        .{ "document.body.append(own.parentNode); document.querySelector('svg').append(Object.assign(svg('line'), { id: 'a' }));", "own", "[<line id=a>]" },
        .{ "other.attachShadow({ mode: 'open' }).append(own.parentNode);", "own", "[]" },
        // What the document has under the ID is not its tree's, whatever comes and goes there.
        .{ "globalThis.symbol = Object.assign(svg('g'), { id: 'b' }); document.querySelector('svg').append(symbol); own.setAttribute('href', '#b');", "own", "[]" },
        .{ "symbol.setAttribute('x', 1); symbol.remove(); document.querySelector('svg').append(symbol);", "own", "[]" },
        .{ "own.parentNode.append(symbol);", "own", "[<g id=b x=1>]" },
        .{ "symbol.setAttribute('x', 2);", "own", "[<g id=b x=2>]" },
        .{ "document.querySelector('svg').append(symbol);", "own", "[]" },
    });
}

test "an icon in a shadow tree follows what its own tree has under the ID" {
    try h.onFreshThread(inAShadowTree);
}
