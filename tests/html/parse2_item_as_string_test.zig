//! parse2 (GitHub #237): DataTransferItem.getAsString() calls back in the modes of the drag data store that let script read
//! the data, and never in the protected mode.
//!
//! HTML 6.11.3.2, getAsString() step 2: "If the DataTransferItem object is not in the read/write mode or the read-only mode,
//! return. The callback is never invoked." While something is dragged over a page the store is protected (6.11.4 step 13),
//! so that a page the pointer only passes learns the kind and the type of what is dragged and not its data. It is
//! read/write in dragstart and read-only in drop, and an item kept past its event is in no mode at all.
//! (tests/wpt/crane/survey1-308-members.html has a store that script made: a text, a file, a null callback.)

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

const markup =
    \\document.body.innerHTML = '<span id=src draggable=true>src</span><div id=over>over</div><div id=host>host</div>';
    \\globalThis.asked = []; globalThis.got = []; globalThis.kept = [];
    \\globalThis.ask = (e) => {
    \\  const item = e.dataTransfer.items[0];
    \\  if (!asked.includes(e.type)) asked.push(e.type + ' ' + item.kind + ' ' + item.type);
    \\  item.getAsString((data) => got.push(e.type + ' ' + data));
    \\  kept.push(item);
    \\};
    \\src.ondragstart = (e) => { e.dataTransfer.setData('text/plain', 'XY'); ask(e); };
    \\for (const node of [over, host]) { node.ondragenter = node.ondragover = (e) => { e.preventDefault(); ask(e); }; node.ondragleave = ask; }
    \\host.ondrop = (e) => { e.preventDefault(); ask(e); };
;

fn asksInEachMode() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    var pointer = user_input.Pointer{};
    user_input.pointerMove(&pointer, try element(page, "#src"), .{});
    user_input.pointerDown(&pointer, 0, .{});
    user_input.pointerMove(&pointer, try element(page, "#over"), .{});
    user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    user_input.pointerUp(&pointer, 0, .{});
    user_input.pointerGone(&pointer);
    // The callbacks' tasks.
    for (0..3) |_| try page.turn();
    // Every event was asked for a text it could name, and the events of a drag that goes on told nothing of it.
    try harness.expectEval(page, "[...new Set(asked)].sort().join()", "dragenter string text/plain,dragleave string text/plain,dragover string text/plain,dragstart string text/plain,drop string text/plain");
    try harness.expectEval(page, "got.join()", "dragstart XY,drop XY");
    // An item kept past its event, whichever it was.
    try page.run("got.length = 0; for (const item of kept) item.getAsString((data) => got.push(data));");
    for (0..3) |_| try page.turn();
    try harness.expectEval(page, "kept.length > 4 && got.length", "0");
}

test "getAsString() calls back in dragstart and in drop, and never for what is dragged over a page" {
    try helpers.onFreshThread(asksInEachMode);
}
