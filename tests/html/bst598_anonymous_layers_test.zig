//! Lane bst598: layers without a name.
//!
//! CSS Cascade 5 6.4.2.1: a layer without a name "gains a unique anonymous segment", and "Each occurrence of an anonymous layer
//! declaration represents a unique cascade layer". Crane numbered them inside each sheet, so the first one of a tree's second sheet was
//! taken for the first one of its first sheet, and its rules lost to a layer that was declared between the two.
//!
//! Held here: the layers without a name of each sheet of a tree are its own, in the document and in a shadow tree, in a sheet that the tree
//! has twice, in one with the text of another, below `!important`, which turns the order round, and for a named layer inside them. (Chrome
//! 160 and Firefox 162 give every color here.)
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const page_script =
    \\const say = (what, got, wanted) => { if (String(got) !== String(wanted)) throw new Error(`${what}: ${got}, not ${wanted}`); };
    \\const rgb = (n) => `rgb(${n}, 0, 0)`, rule = (n, more = '') => `p { color: ${rgb(n)}${more} }`;
;

fn expectOk(page: helpers.Page, comptime source: []const u8) !void {
    const said = try page.evaluate("(() => { try {\n" ++ page_script ++ source ++ "\nreturn 'ok'; } catch (error) { return String(error); } })()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

fn layers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\
        \\const tree = (texts, adopted = false) => {
        \\  const root = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' });
        \\  if (adopted) { root.innerHTML = '<p></p>'; root.adoptedStyleSheets = texts; } else root.innerHTML = texts.map((text) => `<style>${text}</style>`).join('') + '<p></p>';
        \\  return getComputedStyle(root.querySelector('p')).color;
        \\};
        \\const none = (inside) => `@layer { ${inside} }`, x = (inside) => `@layer x { ${inside} }`;
        \\say('three sheets', tree([none(rule(1)), x(rule(2)), none(rule(3))]), rgb(3));
        \\say('the first one again', tree([none(rule(1)), x(rule(2)), none(rule(1))]), rgb(1));
        \\say('two in one sheet', tree([none(rule(1)) + x(rule(2)) + none(rule(3))]), rgb(3));
        \\say('two in each', tree([none(rule(1)) + none(rule(2)), x(rule(3)), none(rule(4)) + none(rule(5)), x(rule(6))]), rgb(5));
        \\say('the more important one', tree([none(rule(1, '!important')), x(rule(2, '!important')), none(rule(3, '!important'))]), rgb(1));
        \\say('a name inside', tree([none('@layer y { ' + rule(1) + ' }'), x(rule(2)), none('@layer y { ' + rule(3) + ' }')]), rgb(3));
        \\say('a name inside, twice in one', tree(['@layer { @layer y { ' + rule(1) + ' } @layer z { ' + rule(2) + ' } @layer y { ' + rule(3) + ' } }']), rgb(2));
        \\const made = (text) => { const sheet = new CSSStyleSheet(); sheet.replaceSync(text); return sheet; }, two = made(none(rule(4))), y = made('@layer y { ' + rule(5) + ' }');
        \\say('one adopted twice', tree([two, y, two], true), rgb(4)); say('and once', tree([two, y], true), rgb(5));
        \\const p = document.body.appendChild(document.createElement('p'));
        \\for (const text of [none(rule(1)), x(rule(2)), none(rule(3))]) document.head.append(Object.assign(document.createElement('style'), { textContent: text }));
        \\say('in the document', getComputedStyle(p).color, rgb(3)); document.head.lastChild.remove(); say('without the last one', getComputedStyle(p).color, rgb(2));
    );
}

test "bst598 layers: one without a name is a layer of its own, in each sheet of a tree" {
    try helpers.onFreshThread(layers);
}
