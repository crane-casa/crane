//! Three small answers of the DOM (GitHub #1924): who gets the focus back when a dialog closes, the realm of an ImageData, and the registry of what
//! insertAdjacentHTML() makes beside the child of a shadow root. (upstream: html/semantics/interactive-elements/the-dialog-element/
//! dialog-focus-previous-outside.html, webidl/current-realm.html, custom-elements/registries/Element-innerHTML.html)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings(expected, said);
}

fn slotted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<button id=before></button><div id=host><button id=inside></button><button id=beside slot=beside></button></div>';
        \\const root = host.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<dialog><slot></slot></dialog><slot name=beside></slot>';
        \\const dialog = root.querySelector('dialog');
        \\globalThis.left = (way, on) => { before.focus(); dialog[way](); on.focus(); const there = document.activeElement.id; dialog.close(); return there + ' ' + document.activeElement.id; };
    );
    try expect(page, "inside before", "left('show', inside)");
    // What another slot shows stays where it is.
    try expect(page, "beside beside", "left('show', beside)");
}

test "an element that a slot shows in a dialog loses the focus with it" {
    try helpers.onFreshThread(slotted);
}

fn realms() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.append(document.createElement('iframe'));
        \\globalThis.context = frames[0].document.createElement('canvas').getContext('2d');
        \\globalThis.whose = (o) => o instanceof frames[0].Object ? 'frame' : o instanceof Object ? 'page' : 'none';
        \\globalThis.asked = (name, ...given) => { const made = CanvasRenderingContext2D.prototype[name].call(context, ...given); return whose(made) + ' ' + whose(made.data); };
    );
    try expect(page, "frame frame", "asked('createImageData', 5, 5)");
    try expect(page, "frame frame", "asked('createImageData', new ImageData(2, 2))");
    try expect(page, "frame frame", "asked('getImageData', 0, 0, 5, 5)");
}

test "an ImageData is of the realm of its context" {
    try helpers.onFreshThread(realms);
}

fn registries() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\customElements.define('a-b', class extends HTMLElement {});
        \\globalThis.scoped = new CustomElementRegistry();
        \\globalThis.beside = (registry) => {
        \\  const around = document.createElement('div');
        \\  if (registry === null) around.setHTMLUnsafe('<div><template shadowrootmode=open shadowrootcustomelementregistry><p></p></template></div>');
        \\  else around.append(document.createElement('div'));
        \\  const root = registry === null ? around.firstChild.shadowRoot : around.firstChild.attachShadow({ mode: 'open', customElementRegistry: registry });
        \\  if (registry !== null) root.innerHTML = '<p></p>';
        \\  root.firstChild.insertAdjacentHTML('afterend', '<a-b></a-b>');
        \\  const own = root.lastChild.customElementRegistry;
        \\  return own === null ? 'null' : own === scoped ? 'scoped' : own === customElements ? 'global' : 'other';
        \\};
    );
    try expect(page, "null,scoped,global", "[beside(null), beside(scoped), beside(customElements)].join()");
}

test "insertAdjacentHTML() beside the child of a shadow root has the registry of that child" {
    try helpers.onFreshThread(registries);
}
