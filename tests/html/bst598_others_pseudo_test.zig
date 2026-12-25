//! Lane bst598 (GitHub #1256): what is known of a `::before`, an `::after` and a `::marker` that a rule of another tree than the element's own makes.
//!
//! Such a rule names the element through its shadow tree (`:host::before`), through the slot that it is in (`::slotted(b)::after`) or as a part
//! (`x-c::part(t)::before`). A shadow host, an element in a slot and a part were taken for ones that have all three, and the styles of two or three
//! pseudo-elements that nothing shows were made with each style of theirs: 24 percent of the instructions that a change of theme takes on a news site's
//! page of 3,773 shadow trees. Which of the three the rules of a sheet are for says the sheet (dom.style.sheet Contents.Facts).
//!
//! - Counted: only the pseudo-elements that a rule is for have a style after a change of theme.
//! - Made: each kind of rule that can make one makes its box, whenever the rule comes, and it goes with the rule. (The heights are what Chrome 160 and
//!   Firefox 162 answer.) A Debug build fails where script reads the style of a `::before` or `::after` with content that the element's own style did
//!   not foresee (engine.zig `resolvePseudoStyle`).
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many styles of pseudo-elements the elements of the page keep, those of shadow trees too.
fn keptPseudoStyles(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    var nodes: dom.tree_helpers.ShadowIncludingWalk = .init(dom.instance_bridge.getNodeBase(document) orelse return error.NoNode);
    var count: usize = 0;
    while (nodes.next()) |node| if (node.node_type == dom.NodeBase.ELEMENT_NODE) if (dom.style.element_style.existingOfNode(node)) |state| {
        count += state.pseudo.items.len;
    };
    return count;
}

fn expect(page: helpers.Page, script: []const u8, want: []const u8) !void {
    const got = try page.evaluate(script);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("{s}\n", .{script});
        return err;
    };
}

/// `make(count, tree, light, attributes)`: that many hosts, each with a tree of that text and that text beside it. `theme(value)` gives the root
/// another colour and measures the page. `at(i, selector)`: an element of the `i`th tree.
const tools =
    \\globalThis.hosts = document.createElement('div'); document.body.append(hosts);
    \\globalThis.make = (count, tree, light = '', attributes = '') => { hosts.innerHTML = `<x-c ${attributes}>${light}</x-c>`.repeat(count);
    \\  for (const host of hosts.children) host.attachShadow({ mode: 'open' }).innerHTML = tree; return document.body.offsetHeight; };
    \\globalThis.theme = (value) => { document.documentElement.style.setProperty('--ink', value); return document.body.offsetHeight; };
    \\globalThis.at = (i, selector) => hosts.children[i].shadowRoot.querySelector(selector);
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(tools);
    return page;
}

fn onlyWhatARuleMakes() !void {
    const page = try open();
    defer page.close();
    // The document has an animation, so an update of the styles comes before the layout, and rules for all three pseudo-elements, as has each tree.
    try page.run(
        \\const sheet = document.createElement('style'); sheet.textContent = '@keyframes k { from { top: 0 } } .never { animation: k 1s } .q::before, .q::after, .q::marker { content: "q" }'; document.head.append(sheet);
        \\make(40, '<style>:host { display: block; color: var(--ink) } p { color: var(--ink) } .t::before { content: "t" } .u::after, .u::marker { content: "u" } :host p::after { top: 0 }</style><p part="a">one</p><p class="t">two</p><slot></slot>', '<b>light</b>');
    );
    try expect(page, "theme('rgb(1, 2, 3)'); [getComputedStyle(hosts.children[7]).color, getComputedStyle(at(9, 'p')).color, getComputedStyle(hosts.children[11].firstChild).color].join()", "rgb(1, 2, 3),rgb(1, 2, 3),rgb(1, 2, 3)");
    // The `::before` of 40 paragraphs. (`:host p::after` has no content, and makes no box.)
    try std.testing.expectEqual(@as(usize, 40), try keptPseudoStyles(page));
}

test "a host, an element in a slot and a part have styles of the pseudo-elements that a rule is for" {
    try helpers.onFreshThread(onlyWhatARuleMakes);
}

/// `read` is `want` when the hosts are made, and `then` when `change` has run, and after a change of theme.
const Made = struct {
    name: []const u8,
    outer: []const u8 = "",
    tree: []const u8,
    light: []const u8 = "",
    attributes: []const u8 = "",
    read: []const u8 = "hosts.children[1].offsetHeight",
    want: []const u8,
    change: []const u8 = "",
    then: ?[]const u8 = null,
};

const made = [_]Made{
    .{ .name = "of a host", .tree = "<style>:host { display: block } :host::before { content: ''; display: block; height: 10px }</style>", .want = "10" },
    .{ .name = "of a host with a class", .tree = "<style>:host { display: block } :host(.a)::after { content: ''; display: block; height: 11px } :host(.b)::before { content: ''; display: block; height: 100px }</style>", .attributes = "class=a", .want = "11", .change = "hosts.children[1].className = 'b'", .then = "100" },
    .{ .name = "of a host in a list", .tree = "<style>:host { display: block } :is(:host, .x)::before { content: ''; display: block; height: 12px }</style>", .want = "12" },
    .{ .name = "of a host that is not another", .tree = "<style>:host { display: block } :host:not(:host(.a))::before { content: ''; display: block; height: 13px }</style>", .want = "13", .change = "hosts.children[1].className = 'a'", .then = "0" },
    .{ .name = "of a nested rule", .tree = "<style>:host { display: block; &::before { content: ''; display: block; height: 14px } }</style>", .want = "14" },
    .{ .name = "of a host, in capitals", .tree = "<style>:host { display: block } :HOST::BEFORE { content: ''; display: block; height: 15px }</style>", .want = "15" },
    .{ .name = "of a host, in the old spelling", .tree = "<style>:host { display: block } :host:after { content: ''; display: block; height: 16px }</style>", .want = "16" },
    .{ .name = "in a query", .tree = "<style>:host { display: block } @media (min-width: 1px) { @supports (top: 0) { :host::before { content: ''; display: block; height: 17px } } }</style>", .want = "17" },
    .{ .name = "in a layer", .tree = "<style>:host { display: block } @layer a { :host::before { content: ''; display: block; height: 18px } }</style>", .want = "18" },
    .{ .name = "in a scope", .tree = "<style>:host { display: block } @scope (:host) { :scope::before { content: ''; display: block; height: 19px } }</style>", .want = "19" },
    .{ .name = "of an element in a slot", .tree = "<style>:host { display: block } ::slotted(b)::before { content: ''; display: block; height: 20px }</style><slot></slot>", .light = "<b style='display: block'></b>", .read = "hosts.children[1].firstChild.offsetHeight", .want = "20" },
    .{ .name = "of an element that comes into a slot", .tree = "<style>:host { display: block } ::slotted(b)::after { content: ''; display: block; height: 21px }</style><slot name=n></slot>", .light = "<b style='display: block'></b>", .read = "hosts.children[1].firstChild.offsetHeight", .want = "0", .change = "hosts.children[1].firstChild.slot = 'n'", .then = "21" },
    .{ .name = "of an element in a slot that is in another", .tree = "<x-in><slot></slot></x-in>", .light = "<b style='display: block'></b>", .read = "hosts.children[1].firstChild.offsetHeight", .want = "0", .change = "for (const host of hosts.children) host.shadowRoot.firstChild.attachShadow({ mode: 'open' }).innerHTML = '<style>:host { display: block } ::slotted(b)::before { content: \"\"; display: block; height: 7px } ::slotted(*)::after { content: \"\"; display: block; height: 22px }</style><slot></slot>'", .then = "29" },
    .{ .name = "of a part", .outer = "x-c::part(t)::before { content: ''; display: block; height: 23px }", .tree = "<p part=t style='margin: 0'></p>", .read = "at(1, 'p').offsetHeight", .want = "23", .change = "at(1, 'p').part = 'u'", .then = "0" },
    .{ .name = "of a part that another tree hands on", .outer = "x-c::part(v)::after { content: ''; display: block; height: 24px }", .tree = "<x-in exportparts='t: v'></x-in>", .read = "at(1, 'x-in').shadowRoot?.querySelector('p').offsetHeight ?? 'none'", .want = "none", .change = "for (const host of hosts.children) host.shadowRoot.firstChild.attachShadow({ mode: 'open' }).innerHTML = '<p part=t style=\"margin: 0\"></p>'", .then = "24" },
    .{ .name = "of a rule that comes later", .tree = "<style>:host { display: block }</style>", .want = "0", .change = "at(1, 'style').sheet.insertRule(':host::before { content: \"\"; display: block; height: 25px }', 1)", .then = "25" },
    .{ .name = "of a rule that goes", .tree = "<style>:host { display: block } :host::before { content: ''; display: block; height: 26px }</style>", .want = "26", .change = "at(1, 'style').sheet.deleteRule(1)", .then = "0" },
    .{ .name = "of a sheet that a tree adopts", .tree = "<style>:host { display: block }</style><slot></slot>", .light = "<b style='display: block'></b>", .want = "0", .change = "{ const s = new CSSStyleSheet(); s.replaceSync('::slotted(b)::after { content: \"\"; display: block; height: 27px }'); hosts.children[1].shadowRoot.adoptedStyleSheets = [s]; }", .then = "27" },
    .{ .name = "of a sheet of the document's that comes later", .tree = "<p part=t style='margin: 0'></p>", .read = "at(1, 'p').offsetHeight", .want = "0", .change = "{ const s = document.createElement('style'); s.textContent = 'x-c::part(t)::before { content: \"\"; display: block; height: 28px }'; document.head.append(s); }", .then = "28" },
    .{ .name = "of two trees", .outer = "x-c::part(t)::before { content: ''; display: block; height: 1px }", .tree = "<style>p::after { content: ''; display: block; height: 2px }</style><p part=t style='margin: 0'></p>", .read = "at(1, 'p').offsetHeight", .want = "3" },
    .{ .name = "of a host in a slot", .outer = "x-c { display: block } b::before { content: ''; display: block; height: 3px }", .tree = "<style>::slotted(b)::after { content: ''; display: block; height: 4px }</style><slot></slot>", .light = "<b style='display: block'></b>", .read = "hosts.children[1].firstChild.offsetHeight", .want = "7", .change = "{ const b = document.createElement('div'); b.style.display = 'block'; b.attachShadow({ mode: 'open' }).innerHTML = '<style>:host::before { content: \"\"; display: block; height: 5px }</style>'; hosts.children[1].replaceChildren(b); at(1, 'style').textContent = '::slotted(div)::after { content: \"\"; display: block; height: 6px }'; }", .then = "11" },
    .{ .name = "a marker of a host", .tree = "<style>:host { display: list-item; list-style: inside none } :host::marker { content: 'mark' }</style>", .read = "getComputedStyle(hosts.children[1], '::marker').content", .want = "\"mark\"" },
};

fn eachIsMade() !void {
    for (&made) |*case| {
        const page = try open();
        defer page.close();
        errdefer std.debug.print("case: {s}\n", .{case.name});
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(std.testing.allocator);
        try script.print(std.testing.allocator,
            \\{{ const sheet = document.createElement('style'); sheet.textContent = `{s}`; document.head.append(sheet); }}
            \\make(3, `{s}`, `{s}`, `{s}`);
            \\globalThis.read = () => String({s});
            \\// What a pseudo-element's style says, whether the layout asked for it or not.
            \\globalThis.each = (root = document) => {{ for (const e of root.querySelectorAll('*')) {{ for (const p of ['::before', '::after', '::marker']) getComputedStyle(e, p).content; if (e.shadowRoot) each(e.shadowRoot); }} }};
        , .{ case.outer, case.tree, case.light, case.attributes, case.read });
        try page.run(script.items);
        // Each is asked before a change of theme and after it.
        const first = try std.fmt.allocPrint(std.testing.allocator, "{s} {s}", .{ case.want, case.want });
        defer std.testing.allocator.free(first);
        try expect(page, "globalThis.first = read(); theme('red'); each(); first + ' ' + read()", first);
        const change = try std.fmt.allocPrint(std.testing.allocator, "{s}; first = read(); theme('blue'); each(); first + ' ' + read()", .{case.change});
        defer std.testing.allocator.free(change);
        const then = case.then orelse case.want;
        const second = try std.fmt.allocPrint(std.testing.allocator, "{s} {s}", .{ then, then });
        defer std.testing.allocator.free(second);
        try expect(page, change, second);
    }
}

test "a pseudo-element that a rule of another tree makes has its box, whenever the rule comes" {
    try helpers.onFreshThread(eachIsMade);
}
