//! Lane bst598 (GitHub #1086): the way of an update of the styles to the elements whose styles it makes again.
//!
//! A change marks the element whose style it invalidates and all that is around it, and the next update goes from mark to mark
//! (dom.style.engine `collectMarked`). It took up each child of what is marked, to ask of it whether it has a mark: one changed row in a
//! list of 400 was 400 rows taken up, and their texts, and of each it was asked whether the row stands in a closed details.
//!
//! Held here: how many nodes the way takes up, which is that of the marks and not of what stands beside them; and that all that is marked
//! has its style, wherever it is - below a shadow root, in a slot, in a details that is opened later. (An update goes this way in a page
//! that declares a transition, whose styles are all made at once; in another one a read makes the styles that it asks for.)
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn walkedOf(page: helpers.Page) !usize {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return (engine.rare orelse return error.NoRareState).marks_walked;
}

/// `change`, and a read of the page's geometry: the nodes that the update took up.
fn walkedFor(page: helpers.Page, comptime change: []const u8) !usize {
    const before = try walkedOf(page);
    try page.run(change ++ "; void document.body.offsetHeight;");
    return try walkedOf(page) - before;
}

fn longList() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: 'p, b, i { display: block; height: 10px } .on { height: 30px } p:nth-child(3n) { margin: 0 } em { transition: color 1s }' }));
        \\document.body.innerHTML = '<div id="list">' + 'text<p><b></b>text<b></b></p>'.repeat(400) + '</div>';
        \\const list = document.getElementById('list'), rows = list.children; void list.offsetHeight;
        \\globalThis.height = (row, wanted) => { if (rows[row].offsetHeight !== wanted) throw new Error(`row ${row}: ${rows[row].offsetHeight}, not ${wanted}`); };
        \\rows[1].firstChild.className = 'on'; height(1, 10); void document.body.offsetHeight;
    );
    // The document, its element, the body, the list, a row, and what is in the row. Nothing is marked where a last child went.
    for ([_][2]usize{
        .{ 6, try walkedFor(page, "rows[7].firstChild.classList.add('on')") },
        .{ 6, try walkedFor(page, "rows[300].lastChild.classList.toggle('on')") },
        .{ 6, try walkedFor(page, "rows[20].append(document.createElement('i'))") },
        .{ 0, try walkedFor(page, "rows[20].lastChild.remove()") },
        .{ 5, try walkedFor(page, "rows[399].style.color = 'red'") },
    }, 0..) |found, index| {
        if (found[1] < found[0] or found[1] > 8) std.debug.print("change {d}: {d} nodes on the way to one row\n", .{ index, found[1] });
        try testing.expect(found[1] >= found[0] and found[1] <= 8);
    }
}

test "bst598 marks: the way to one row of a long list does not take up the rows beside it" {
    try helpers.onFreshThread(longList);
}

fn wherever() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: 'section, details, p, summary { display: block; margin: 0; height: auto } p { height: 10px } p.on { height: 30px } summary { height: 20px } em { transition: color 1s }' }));
        \\document.body.innerHTML = '<section id="box"><p></p><!-- --><x-host id="host"><p id="slotted"></p></x-host><details id="shut"><p id="first"></p><summary><p id="shown"></p></summary><summary><p id="second"></p></summary><!-- --><p id="last"></p></details><p id="after"></p></section>';
        \\const by = (id) => document.getElementById(id), box = by('box'), shut = by('shut');
        \\const root = by('host').attachShadow({ mode: 'open' }); root.innerHTML = '<style>p { height: 10px; margin: 0 } p.on { height: 30px }</style><p id="inner"></p><slot></slot>';
        \\by('host').style.display = 'block';
        \\const inner = root.getElementById('inner');
        \\const say = (what, got, wanted) => { if (got !== wanted) throw new Error(`${what}: ${got}, not ${wanted}`); };
        \\say('at first', box.offsetHeight, 10 + 20 + 20 + 10);
        \\inner.className = 'on'; say('below a shadow root', box.offsetHeight, 80);
        \\by('slotted').className = 'on'; say('in a slot', box.offsetHeight, 100);
        \\by('shown').className = 'on'; say('in the summary', by('shown').offsetHeight, 30); say('the box around it', box.offsetHeight, 100);
        \\// In the closed details nothing takes room; what was marked there has its style when the details is opened.
        \\by('first').className = 'on'; by('second').className = 'on'; by('last').className = 'on'; say('in the closed details', box.offsetHeight, 100);
        \\shut.append(Object.assign(document.createElement('p'), { className: 'on' })); say('come into it', box.offsetHeight, 100);
        \\by('after').className = 'on'; say('beside it', box.offsetHeight, 120);
        \\shut.open = true; say('opened', box.offsetHeight, 120 + 30 + 20 + 30 + 30);
        \\by('last').className = ''; say('changed while open', box.offsetHeight, 210);
        \\shut.open = false; by('last').className = 'on'; say('closed', box.offsetHeight, 120);
        \\shut.querySelector('summary').remove(); say('the next summary leads', box.offsetHeight, 120); say('and is shown', by('second').offsetHeight, 30);
        \\shut.open = true; say('opened again', box.offsetHeight, 210);
    );
}

test "bst598 marks: what is marked has its style wherever it stands" {
    try helpers.onFreshThread(wherever);
}
