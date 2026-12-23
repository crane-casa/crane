//! parse2 (GitHub #871): what a page reads of a dragged item in one event does not depend on what it read in another.
//!
//! HTML 6.11.4 step 5 gives every event of a drag-and-drop operation a DataTransfer of its own for the operation's one drag
//! data store, and step 15 ends it with the event. The object that stands for an item is a list's own: "The same object
//! must be returned each time a particular item is obtained from this DataTransferItemList object" (6.11.3.1). So an event
//! never hands out the object of an earlier one, which reads as nothing: a page that looked at `items[0]` while a file was
//! dragged over it got null for the file in its drop listener.

const std = @import("std");
const html = @import("html");
const dom = @import("dom");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");

const user_input = html.user_input;

fn element(page: helpers.Page, selector: []const u8) !*runtime.Instance {
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    return (try dom.selector_matching.querySelector(document, selector)) orelse error.NoElement;
}

/// #src is dragged over #over onto #host and dropped there: dragstart, then dragenter, dragover and dragleave, then drop.
/// A drag that takes long has more dragover events, so no test counts them.
fn drag(page: helpers.Page) !void {
    var pointer = user_input.Pointer{};
    user_input.pointerMove(&pointer, try element(page, "#src"), .{});
    user_input.pointerDown(&pointer, 0, .{});
    user_input.pointerMove(&pointer, try element(page, "#over"), .{});
    user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    user_input.pointerUp(&pointer, 0, .{});
    user_input.pointerGone(&pointer);
    try page.turn();
}

/// A page where `look(event)` runs in every event but dragstart, which is the test's (`src.ondragstart`), and `notes` holds
/// what was noted, each thing once.
const page_of_targets =
    \\document.body.innerHTML = '<span id=src draggable=true>src</span><div id=over>over</div><div id=host>host</div>';
    \\globalThis.notes = new Set();
    \\globalThis.look = () => {};
    \\globalThis.read = (item) => item.kind + ':' + item.type;
    \\for (const node of [over, host]) {
    \\  node.ondragenter = node.ondragover = (e) => { e.preventDefault(); look(e); };
    \\  node.ondragleave = (e) => look(e);
    \\  node.ondrop = (e) => { e.preventDefault(); look(e); };
    \\}
;

fn everyEventHasItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_targets);
    try page.run(
        \\globalThis.earlier = [];
        \\look = (e) => {
        \\  const items = e.dataTransfer.items, item = items[0];
        \\  const whose = earlier.includes(item) ? 'an earlier event\'s' : 'its own';
        \\  notes.add([e.type, items.length, read(item), whose, item === items[0], earlier.some((kept) => kept !== item && read(kept) !== ':')].join(' '));
        \\  earlier.push(item);
        \\};
        \\src.ondragstart = (e) => { e.dataTransfer.setData('text/plain', 'XY'); look(e); };
    );
    try drag(page);
    // Each event: one item, which it can name, by an object of its own that is the same as often as it is asked for, while
    // none of the earlier events' says anything any more.
    try harness.expectEval(page, "[...notes].sort().join()", "dragenter 1 string:text/plain its own true false," ++
        "dragleave 1 string:text/plain its own true false,dragover 1 string:text/plain its own true false," ++
        "dragstart 1 string:text/plain its own true false,drop 1 string:text/plain its own true false");
    try harness.expectEval(page, "earlier.length > 4 && earlier.map(read).every((it) => it === ':')", "true");
}

test "each event of a drag has an object of its own for an item, and the same one each time it is asked" {
    try helpers.onFreshThread(everyEventHasItsOwn);
}

fn aFileReachesTheDrop() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_targets);
    try page.run(
        \\globalThis.file = new File(['abc'], 'a.txt', { type: 'text/plain' });
        \\look = (e) => {
        \\  const item = e.dataTransfer.items[0], given = item.getAsFile();
        \\  notes.add([e.type, read(item), given === file ? 'the file' : String(given), e.dataTransfer.files.length].join(' '));
        \\};
        \\src.ondragstart = (e) => { e.dataTransfer.items.add(file); look(e); };
    );
    try drag(page);
    // The page the pointer passes learns that it is a file, and of which type; the page it is dropped on is given it.
    try harness.expectEval(page, "[...notes].sort().join()", "dragenter file:text/plain null 0,dragleave file:text/plain null 0," ++
        "dragover file:text/plain null 0,dragstart file:text/plain the file 1,drop file:text/plain the file 1");
}

test "a dropped file is there for a page that looked at it while it was dragged" {
    try helpers.onFreshThread(aFileReachesTheDrop);
}

fn aRemovedItemIsGone() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_targets);
    try page.run(
        \\globalThis.held = [];
        \\look = (e) => notes.add([e.type, [...e.dataTransfer.items].map(read).join('+'), held.map(read).join('+')].join(' '));
        \\src.ondragstart = (e) => {
        \\  const items = e.dataTransfer.items;
        \\  for (const type of ['text/plain', 'text/html', 'text/x-own']) held.push(items.add('data', type));
        \\  items.remove(1);
        \\  look(e);
        \\};
    );
    try drag(page);
    // The one removed is in no later event, though script holds its object, and what is left kept its place.
    try harness.expectEval(page, "[...notes].sort().join()", "dragenter string:text/plain+string:text/x-own :+:+:," ++
        "dragleave string:text/plain+string:text/x-own :+:+:,dragover string:text/plain+string:text/x-own :+:+:," ++
        "dragstart string:text/plain+string:text/x-own string:text/plain+:+string:text/x-own," ++
        "drop string:text/plain+string:text/x-own :+:+:");
    // clear(), and one item after it.
    try page.run(
        \\notes.clear(); held.length = 0;
        \\src.ondragstart = (e) => {
        \\  const items = e.dataTransfer.items;
        \\  held.push(items.add('data', 'text/plain'), items.add(new File(['abc'], 'a.txt', { type: 'text/plain' })), items[0]);
        \\  items.clear();
        \\  held.push(items.add('data', 'text/x-own'));
        \\  look(e);
        \\};
    );
    try drag(page);
    try harness.expectEval(page, "[...notes].sort().join()", "dragenter string:text/x-own :+:+:+:,dragleave string:text/x-own :+:+:+:," ++
        "dragover string:text/x-own :+:+:+:,dragstart string:text/x-own :+:+:+string:text/x-own,drop string:text/x-own :+:+:+:");
}

test "an item removed in dragstart is in no later event, whoever holds its object" {
    try helpers.onFreshThread(aRemovedItemIsGone);
}

fn nothingIsKept() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_targets);
    try page.run(
        \\globalThis.refs = []; globalThis.dropped = null;
        \\look = (e) => {
        \\  const transfer = e.dataTransfer, items = transfer.items;
        \\  refs.push(...[transfer, items, items[0]].map((object) => ({ type: e.type, ref: new WeakRef(object) })));
        \\  if (e.type === 'drop') dropped = items[0];
        \\};
        \\src.ondragstart = (e) => { e.dataTransfer.setData('text/plain', 'XY'); look(e); };
    );
    try drag(page);
    // An item keeps the DataTransfer it came from, and that its list: no more than its own event's three.
    try page.run("collectNow();");
    try page.turn();
    try harness.expectEval(page, "refs.length > 14 && refs.filter((it) => it.ref.deref()).map((it) => it.type).join()", "drop,drop,drop");
    try page.run("dropped = null;");
    try page.turn();
    try page.run("collectNow();");
    try harness.expectEval(page, "refs.filter((it) => it.ref.deref()).length", "0");
}

test "an item a page keeps holds its own event's DataTransfer and nothing of the drag's other events" {
    try helpers.onFreshThread(nothingIsKept);
}
