//! Who tells the layout of what moves its boxes and is no change of theirs: each case with a
//! read of a style between the change and the question, which brings the styles up to date and
//! leaves the layout to hear of it on its own (GitHub #1053).
//!
//! The layout reads every style again when the engine's generation moves
//! (StyleEngine.layoutGeneration), except for the two causes that are told element by element:
//! the top layer and what :focus-visible asks (dom/style/designations.zig). Whoever moves one
//! of those two for another reason has to say so itself, as a switch of designMode does.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const browser_mod = @import("browser");
const interfaces = @import("interfaces");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\globalThis.box = (id = 'box') => Math.round(document.getElementById(id).getBoundingClientRect().height);
    \\// What a change leaves: the box's height, with the style of the box read first.
    \\globalThis.after = change => { change(); getComputedStyle(document.getElementById('box')).color; return box(); };
;

fn opened(comptime css: []const u8, comptime body: []const u8) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run("document.head.innerHTML = `<style id=sheet>* { margin: 0; border: 0; padding: 0; font: 10px sans-serif } #box { height: 5px } " ++ css ++ "</style>`; document.body.innerHTML = `" ++ body ++ "`; " ++ setup);
    return page;
}

fn expect(page: helpers.Page, question: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{question});
    const got = try page.evaluate(question);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// The rule `selector { height: 30px }`, or the sheet `css`, takes hold with `on` and lets go with `off`.
const Case = struct { selector: []const u8 = "", css: []const u8 = "", body: []const u8 = "<p id=box></p>", on: []const u8, off: []const u8 };

const cases = [_]Case{
    // A document's design mode: every element is editable.
    .{ .selector = "#box:read-write", .on = "document.designMode = 'on'", .off = "document.designMode = 'off'" },
    .{ .selector = "div:has(b:read-write) + #box", .body = "<div><b>x</b></div><p id=box></p>", .on = "document.designMode = 'on'", .off = "document.designMode = 'off'" },
    .{ .selector = "#box:not(:read-only)", .body = "<div id=host><p id=box></p></div>", .on = "host.contentEditable = 'true'", .off = "host.contentEditable = 'false'" },
    // A direction and a language, which are inherited in the tree.
    .{ .selector = "#box:dir(rtl)", .body = "<div id=host><p id=box></p></div>", .on = "host.dir = 'rtl'", .off = "host.dir = ''" },
    .{ .selector = "#box:dir(rtl)", .body = "<div id=host dir=auto><b id=words>words</b><p id=box></p></div>", .on = "words.firstChild.data = '\\u05d0'", .off = "words.firstChild.data = 'a'" },
    .{ .selector = "#box:lang(fr)", .body = "<div id=host><p id=box></p></div>", .on = "host.lang = 'fr'", .off = "host.lang = 'en'" },
    // What a control has from what is around it.
    .{ .selector = "#box:disabled", .body = "<fieldset id=set><input id=box></fieldset>", .on = "set.disabled = true", .off = "set.disabled = false" },
    .{ .selector = "input:checked + #box", .body = "<input type=checkbox id=check><p id=box></p>", .on = "check.checked = true", .off = "check.checked = false" },
    .{ .selector = "input:placeholder-shown + #box", .body = "<input id=field placeholder=p value=v><p id=box></p>", .on = "field.value = ''", .off = "field.value = 'v'" },
    .{ .selector = "form:invalid + #box", .body = "<form><input id=field value=v required></form><p id=box></p>", .on = "field.value = ''", .off = "field.value = 'v'" },
    // The sheets.
    .{ .css = "#box { height: 30px }", .on = "sheet2.disabled = false", .off = "sheet2.disabled = true" },
    .{ .css = "#box { height: 30px }", .on = "sheet2.media = 'all'", .off = "sheet2.media = 'print'" },
    // The top layer, by script.
    .{ .selector = ":root:has(#pop:popover-open) #box", .body = "<div id=pop popover></div><p id=box></p>", .on = "pop.showPopover()", .off = "pop.hidePopover()" },
    .{ .selector = ":root:has(dialog:modal) #box", .body = "<dialog id=dialog></dialog><p id=box></p>", .on = "dialog.showModal()", .off = "dialog.close()" },
    .{ .selector = "dialog:open + #box", .body = "<dialog id=dialog></dialog><p id=box></p>", .on = "dialog.show()", .off = "dialog.close()" },
    .{ .selector = "details:open + #box", .body = "<details id=details></details><p id=box></p>", .on = "details.open = true", .off = "details.open = false" },
};

fn each() !void {
    inline for (cases) |case| {
        errdefer std.debug.print("{s}{s}, by {s}\n", .{ case.selector, case.css, case.on });
        const page = try opened(if (case.selector.len == 0) "" else case.selector ++ " { height: 30px }", if (case.css.len == 0) case.body else case.body ++ "<style id=sheet2>" ++ case.css ++ "</style>");
        defer page.close();
        // The second sheet holds when the page is opened.
        if (case.css.len != 0) try page.run(case.off);
        try expect(page, "box()", "5");
        for (0..2) |_| {
            try expect(page, "after(() => { " ++ case.on ++ " })", "30");
            try expect(page, "after(() => { " ++ case.off ++ " })", "5");
        }
    }
}

test "what an element has from the document, from above it or from the sheets moves its box at once, a style read before or not" {
    try helpers.onFreshThread(each);
}

fn byTheHost() !void {
    const page = try opened("@media (max-width: 500px) { #box { height: 30px } } @media (prefers-color-scheme: dark) { #box { height: 40px } } #wide { width: 10vw; height: 1px }", "<p id=box></p><p id=wide></p>");
    defer page.close();
    const tab = page.browser.hostTraversableId() orelse return error.NoTab;
    const navigables = dom.browser_state.existingNavigablesIn(page.browser.scope) orelse return error.NoNavigables;
    const top = navigables.byId(tab) orelse return error.NoTab;
    const read = "(getComputedStyle(document.getElementById('box')).color, box() + ' ' + wide.getBoundingClientRect().width)";
    try browser_mod.viewport.setWindowBounds(page.browser.scope, tab, .{ .width = 1000, .height = 700 });
    try expect(page, read, "5 100");
    try browser_mod.viewport.setWindowBounds(page.browser.scope, tab, .{ .width = 400, .height = 700 });
    try expect(page, read, "30 40");
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try expect(page, read, "40 40");
    top.host_overrides.setMedia(1, null);
    try expect(page, read, "30 40");
}

test "a window's size and the media that the host emulates move the boxes that they choose" {
    try helpers.onFreshThread(byTheHost);
}

fn fullscreen() !void {
    const page = try opened("div:fullscreen + #box { height: 30px } #full { height: 7px }", "<div id=full></div><p id=box></p>");
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("full"))).?;
    const state = (try dom.top_layer.ofDocument(document, true)).?;
    const read = "(getComputedStyle(document.getElementById('box')).color, box() + ' ' + (box('full') > 100))";
    for (0..2) |_| {
        _ = try state.addFullscreen(element);
        try expect(page, read, "30 true");
        _ = state.removeFullscreen(element);
        try expect(page, read, "5 false");
    }
}

test "an element that comes to the whole screen has its boxes at once, and so has what a rule reaches from it" {
    try helpers.onFreshThread(fullscreen);
}

test "an empty editing host has the line of its caret while the document is in design mode, a style read before or not" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            const page = try opened("", "<p id=box></p>");
            defer page.close();
            try page.run("document.body.replaceChildren(); globalThis.line = () => (getComputedStyle(document.documentElement).color, document.documentElement.getBoundingClientRect().height > 0); document.documentElement.replaceChildren();");
            try expect(page, "line()", "false");
            try expect(page, "document.designMode = 'on', line()", "true");
            try expect(page, "document.designMode = 'off', line()", "false");
        }
    }.run);
}
