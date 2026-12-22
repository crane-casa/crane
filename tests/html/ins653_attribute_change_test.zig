//! ins653 D16 ([ruling ins653-27]): what a page sees of the attribute change steps, by the routes
//! that reach them: a namespace keeps an attribute from the steps of its local name, SVG's
//! xlink:href keeps its own, a form attribute resets a plain control's owner on a page with no
//! custom element, and an image's step, which runs script, leaves the steps after it a page that
//! changed. The standard each rests on is cited at its test.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expectScript(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const found = try page.evaluate(source);
    defer testing.allocator.free(found);
    testing.expectEqualStrings(expected, found) catch |err| {
        std.debug.print("from: {s}\n", .{source});
        return err;
    };
}

test "id, class, style and slot in a namespace are other attributes" {
    const page = try helpers.Page.open();
    defer page.close();
    // DOM 4.9's id, class and slot steps and HTML 3.2.6.5's style steps are for no namespace.
    try page.run(
        \\globalThis.host = document.createElement('div');
        \\document.body.append(host);
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<slot name=a></slot><slot></slot>';
        \\globalThis.el = document.createElement('p');
        \\host.append(el);
        \\for (const name of ['id', 'class', 'style', 'slot']) el.setAttributeNS('urn:x', 'p:' + name, name == 'style' ? 'color: red' : 'a');
    );
    try expectScript(page, ",0,,true,true", "[el.id, el.classList.length, el.style.color, el.assignedSlot === host.shadowRoot.lastChild, document.getElementById('a') === null].join()");
    // With both, the one in no namespace is the element's; removing the other changes nothing.
    try page.run("el.id = 'b'; el.className = 'c'; el.style.color = 'blue'; el.slot = 'a'; for (const name of ['id', 'class', 'style', 'slot']) el.removeAttributeNS('urn:x', name);");
    try expectScript(page, "b,c,blue,true,true", "[el.id, el.className, el.style.color, el.assignedSlot === host.shadowRoot.firstChild, document.getElementById('b') === el].join()");
}

test "xlink:href on an SVG element runs the steps of its href, under any prefix" {
    const page = try helpers.Page.open();
    defer page.close();
    // SVG 2 5.5.1 and 16.1.2: a use element's shadow tree follows its href or xlink:href.
    try page.run(
        \\document.body.innerHTML = '<svg><g id=a><rect id=r></rect></g><g id=b><circle></circle><circle></circle></g><use id=u></use></svg>';
        \\globalThis.use = document.getElementById('u');
        \\globalThis.xlink = 'http://www.w3.org/1999/xlink';
        \\use.setAttributeNS(xlink, 'xlink:href', '#a');
    );
    try page.settle();
    try expectScript(page, "#a", "use.href.baseVal");
    try page.run("use.setAttributeNS(xlink, 'other:href', '#b')");
    try expectScript(page, "#b", "use.href.baseVal");
    // A link's URL, by the parser's own name and by an attribute in no namespace.
    try page.run("document.body.insertAdjacentHTML('beforeend', '<svg><a id=l xlink:href=\"/x\"></a></svg>')");
    try expectScript(page, "/x", "document.getElementById('l').href.baseVal");
    try page.run("document.getElementById('l').setAttribute('href', '/y')");
    try expectScript(page, "/y", "document.getElementById('l').href.baseVal");
}

test "a form attribute resets a plain control's form owner on a page with no custom element" {
    const page = try helpers.Page.open();
    defer page.close();
    // HTML 13.2.6.1: the parser associates a control of a table with the form it left behind; HTML
    // 4.10.18.3: "When a listed form-associated element's form attribute is set, changed, or
    // removed, then the user agent must reset the form owner of that element".
    const context = page.browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body><form id=f></form><table><form id=g><tr><td><input id=i></td></tr></form></table></body>", .{ .base_url = "about:blank" });
    try expectScript(page, "g", "document.getElementById('i').form.id");
    try page.run("document.getElementById('i').setAttribute('form', 'f')");
    try expectScript(page, "f", "document.getElementById('i').form.id");
    try page.run("document.getElementById('i').removeAttribute('form')");
    try expectScript(page, "null", "String(document.getElementById('i').form)");
}

test "a form's past names follow a plain control's form attribute and the ID it names" {
    const page = try helpers.Page.open();
    defer page.close();
    // HTML 4.10.3, the past names map: "If an element listed in a form element's past names map
    // changes form owner, then its entries must be removed from that map."
    try page.run(
        \\document.body.innerHTML = '<form id=f></form><input name=old form=f id=i>';
        \\globalThis.form = document.getElementById('f'), globalThis.input = document.getElementById('i');
        \\globalThis.found = form.old === input; input.name = 'new';
    );
    try expectScript(page, "true,true", "[found, form.old === input].join()");
    // The form's own ID stops being the one the control names.
    try page.run("form.id = 'other'");
    try expectScript(page, "undefined", "String(form.old)");
    try page.run("input.setAttribute('form', 'other'); input.name = 'third'; globalThis.found = form.third === input; input.name = 'fourth'");
    try expectScript(page, "true,true", "[found, form.third === input].join()");
    try page.run("input.setAttribute('form', 'none')");
    try expectScript(page, "undefined", "String(form.third)");
}

test "script an image's own step runs may move the image, and the steps after it see where it went" {
    const page = try helpers.Page.open();
    defer page.close();
    // The src step fires load or error for a data: image; its handler moves the image into another
    // document, takes the attribute away and names it, and the page stays consistent.
    try page.run(
        \\globalThis.other = document.implementation.createHTMLDocument('');
        \\globalThis.fired = 0;
        \\globalThis.img = document.createElement('img');
        \\img.onload = img.onerror = () => { fired++; img.onload = img.onerror = null; other.body.append(img); img.removeAttribute('src'); img.id = 'moved'; };
        \\document.body.append(img);
        \\img.setAttribute('src', 'data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==');
        \\img.setAttribute('src', 'data:,x');
    );
    try page.settle();
    try expectScript(page, "1,true,true,true", "[fired, img.ownerDocument === other, other.getElementById('moved') === img, document.getElementById('moved') === null].join()");
}
