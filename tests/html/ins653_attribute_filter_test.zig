//! ins653 D14 ([ruling ins653-20], [ruling ins653-21]): a generic insertion step that reads an
//! element's attributes runs only for an element that has one (dom.node_steps
//! `Filter.attributes`), and must never miss an element that has one, however the attribute came
//! to be there.
//!
//! - Every route an attribute takes to an element inserts through a step of the test's own behind
//!   that filter, with the Debug audit on: the audit calls the step for the elements the filter
//!   skipped too, and fails the test if one of them had an attribute.
//! - A style resource a SHEET rule names loads for an element with no attribute (it never came
//!   from the insertion step), and one an attribute names loads when the element is inserted.
//! - A nonce lives in the element's rare data, not in its attributes: hidden at insertion, the
//!   slot kept, for one set only by the property and for a clone.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
/// The server that never answers (tests/html/unanswered_listener.zig): a
/// refused port fails its fetch at once, as in the browsers.
const Unanswered = @import("unanswered_listener.zig").Unanswered;

/// A step behind the filter, which acts on a connected element that has an attribute as the
/// checked reader tells it (the audit runs it for the nodes the filter skipped, connected or not).
const Attributed = struct {
    var seen: usize = 0;

    fn step(node: *dom.NodeBase) bool {
        if (!node.is_connected) return false;
        const instance = node.registeredInstance() orelse return false;
        const data = dom.element_data.of(instance) orelse return false;
        if (data.getAttributeCount() == 0) return false;
        seen += 1;
        return true;
    }
};

/// A step behind a filter that names its attributes (`Filter.named`, lane ins653 D19), which acts on
/// a connected element with one of them as the checked reader spells it: a name an attribute has by
/// a route that gave it another id would be missed by the filter and found by the audit.
const Named = struct {
    var seen: usize = 0;

    fn step(node: *dom.NodeBase) bool {
        if (!node.is_connected) return false;
        const instance = node.registeredInstance() orelse return false;
        const data = dom.element_data.of(instance) orelse return false;
        var attributes = data.attributeIterator();
        while (attributes.next()) |attribute| {
            if (attribute.namespace_uri != null) continue;
            const id = dom.attribute_names.staticLocalId(attribute.local_name) orelse continue;
            if (!route_names.has(id)) continue;
            seen += 1;
            return true;
        }
        return false;
    }
};

/// `named`: the attribute's name is one of `route_names`, in no namespace.
const Route = struct { name: []const u8, make: []const u8, named: bool = true };

/// The names a second step's filter names: what `routes` give an element, by any of them.
const route_names: dom.attribute_names.NameSet = .of(&.{ "title", "hidden", "class", "id", "autofocus", "style", "lang" });

/// Each `make` gives ONE detached element with an attribute, by its own route.
const routes = [_]Route{
    .{ .name = "setAttribute", .make = "(() => { const e = document.createElement('div'); e.setAttribute('title', 'x'); return e; })()" },
    .{ .name = "toggleAttribute", .make = "(() => { const e = document.createElement('div'); e.toggleAttribute('hidden'); return e; })()" },
    .{ .name = "setAttributeNS", .make = "(() => { const e = document.createElement('div'); e.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', 'x'); return e; })()", .named = false },
    .{ .name = "setAttributeNode", .make = "(() => { const e = document.createElement('div'); const a = document.createAttribute('data-a'); a.value = '1'; e.setAttributeNode(a); return e; })()", .named = false },
    .{ .name = "className", .make = "(() => { const e = document.createElement('div'); e.className = 'a'; return e; })()" },
    .{ .name = "classList", .make = "(() => { const e = document.createElement('div'); e.classList.add('a'); return e; })()" },
    .{ .name = "id", .make = "(() => { const e = document.createElement('div'); e.id = 'a'; return e; })()" },
    .{ .name = "dataset", .make = "(() => { const e = document.createElement('div'); e.dataset.a = '1'; return e; })()", .named = false },
    .{ .name = "a reflected boolean", .make = "(() => { const e = document.createElement('input'); e.autofocus = true; return e; })()" },
    .{ .name = "element.style's property", .make = "(() => { const e = document.createElement('div'); e.style.color = 'red'; return e; })()" },
    .{ .name = "element.style's cssText", .make = "(() => { const e = document.createElement('div'); e.style.cssText = 'color: red'; return e; })()" },
    .{ .name = "setProperty", .make = "(() => { const e = document.createElement('div'); e.style.setProperty('--a', '1'); return e; })()" },
    .{ .name = "attributeStyleMap", .make = "(() => { const e = document.createElement('div'); e.attributeStyleMap.set('width', CSS.px(1)); return e; })()" },
    .{ .name = "innerHTML's class", .make = "(() => { const e = document.createElement('div'); e.innerHTML = '<p class=a></p>'; return e.firstChild; })()" },
    .{ .name = "innerHTML's id", .make = "(() => { const e = document.createElement('div'); e.innerHTML = '<p id=a>text</p>'; return e.firstChild; })()" },
    .{ .name = "innerHTML the fast parser refuses", .make = "(() => { const e = document.createElement('div'); e.innerHTML = '<svg><path class=a></path></svg>'; return e.firstChild.firstChild; })()" },
    .{ .name = "DOMParser", .make = "new DOMParser().parseFromString('<p class=a></p>', 'text/html').body.firstChild" },
    .{ .name = "XML", .make = "new DOMParser().parseFromString('<r a=\"1\"/>', 'text/xml').documentElement", .named = false },
    .{ .name = "a template's content", .make = "(() => { const t = document.createElement('template'); t.innerHTML = '<p id=a></p>'; return t.content.firstChild; })()" },
    .{ .name = "cloneNode", .make = "(() => { const e = document.createElement('div'); e.className = 'a'; return e.cloneNode(true); })()" },
    .{ .name = "importNode", .make = "(() => { const t = document.createElement('template'); t.innerHTML = '<p class=a></p>'; return document.importNode(t.content.firstChild, true); })()" },
    .{ .name = "createContextualFragment", .make = "document.createRange().createContextualFragment('<p class=a></p>').firstChild" },
    .{ .name = "createElement's is", .make = "(() => { const e = document.createElement('div', { is: 'x-a' }); e.lang = 'en'; return e; })()" },
};

fn everyRoute() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerInsertion(.{ .run = &Attributed.step, .filter = .{ .elements = true, .connected = true, .attributes = true } });
    dom.node_steps.registerInsertion(.{ .run = &Named.step, .filter = .{ .elements = true, .connected = true, .named = route_names } });

    // An element with none: the step is not for it, and the audit finds nothing it missed.
    Attributed.seen = 0;
    try page.run("document.body.append(document.createElement('div'), document.createElement('span'))");
    try testing.expectEqual(@as(usize, 0), Attributed.seen);

    for (routes) |route| {
        var source_buf: [512]u8 = undefined;
        const source = try std.fmt.bufPrint(&source_buf, "globalThis.made = {s}; made.remove()", .{route.make});
        try page.run(source);
        // The insertion alone: DOMParser's parser has inserted the element in its own document, which is a
        // connected tree too.
        Attributed.seen = 0;
        Named.seen = 0;
        try page.run("document.body.append(made)");
        testing.expectEqual(@as(usize, if (route.named) 1 else 0), Named.seen) catch |err| {
            std.debug.print("an attribute from {s}: the step that names it ran {d} times\n", .{ route.name, Named.seen });
            return err;
        };
        testing.expectEqual(@as(usize, 1), Attributed.seen) catch |err| {
            std.debug.print("an attribute from {s}: the step ran {d} times\n", .{ route.name, Attributed.seen });
            return err;
        };
        try page.run("made.remove()");
    }

    // The document parser's own insertions, into a connected tree: the body and the p have one.
    Attributed.seen = 0;
    Named.seen = 0;
    const context = page.browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body class=a><p id=b>text</p><div>text</div></body>", .{ .base_url = "about:blank" });
    try testing.expectEqual(@as(usize, 2), Attributed.seen);
    try testing.expectEqual(@as(usize, 2), Named.seen);
}

test "an insertion step for elements with an attribute misses none, whatever route the attribute took" {
    try helpers.onFreshThread(everyRoute);
}

/// Load a page whose base URL never answers, run `script`, and return how many fetches its
/// rendering opportunities left in flight.
fn inFlightAfter(script: []const u8) !usize {
    var unanswered: Unanswered = undefined;
    try unanswered.open();
    // After the Browser, whose fetches end with it.
    defer unanswered.close();
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    var base_buf: [64]u8 = undefined;
    const base_url = try std.fmt.bufPrint(&base_buf, "{s}/page.html", .{try unanswered.origin()});
    try page.loadHTML("<!doctype html><link rel=\"icon\" href=\"data:,\"><body></body>", .{ .base_url = base_url });
    const result = try browser.evaluateScript(script);
    result.release();
    var turns: usize = 0;
    while (turns < 5) : (turns += 1) _ = try browser.runEventLoopBlocking(20);
    const count = browser.agent_host.fetches.inFlight();
    const stopped = try browser.evaluateScript("window.stop(); true");
    stopped.release();
    try testing.expectEqual(@as(usize, 0), browser.agent_host.fetches.inFlight());
    return count;
}

/// The element goes in a rendering opportunity after the one that saw the sheet alone.
const sheet_first =
    \\const style = document.createElement('style');
    \\style.textContent = 'section { background-image: url(/sheet.png) }';
    \\document.head.append(style);
    \\requestAnimationFrame(() => requestAnimationFrame(() => { document.body.append(
;

fn sheetRule() !void {
    // The sheet alone: nothing it matches, nothing fetched.
    try testing.expectEqual(@as(usize, 0), try inFlightAfter(sheet_first ++ "document.createElement('div')); })); true"));
    // A section with no attribute, inserted later: its rule's image loads.
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(sheet_first ++ "document.createElement('section')); })); true"));
}

test "a sheet rule's image loads for an inserted element that has no attribute" {
    try helpers.onFreshThread(sheetRule);
}

fn attributeResources() !void {
    // Each set while detached, so only the insertion can tell the document.
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(
        \\const div = document.createElement('div');
        \\div.style.backgroundImage = 'url(/inline.png)';
        \\document.body.append(div);
        \\true
    ));
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(
        \\const table = document.createElement('table');
        \\table.setAttribute('background', '/hint.png');
        \\document.body.append(table);
        \\true
    ));
    // Deep in the inserted subtree, beside elements with none.
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(
        \\const root = document.createElement('div');
        \\root.append(document.createElement('p'));
        \\root.lastChild.append(document.createElement('b'), document.createElement('i'));
        \\root.lastChild.lastChild.style.backgroundImage = 'url(/deep.png)';
        \\document.body.append(root);
        \\true
    ));
}

test "an inserted element's own attribute's image loads" {
    try helpers.onFreshThread(attributeResources);
}

const fe_image =
    \\const ns = 'http://www.w3.org/2000/svg';
    \\const svg = document.createElementNS(ns, 'svg');
    \\const filter = svg.appendChild(document.createElementNS(ns, 'filter'));
    \\const image = filter.appendChild(document.createElementNS(ns, 'feImage'));
;

fn feImage() !void {
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(fe_image ++ "image.setAttribute('href', '/a.png'); document.body.append(svg); true"));
    try testing.expectEqual(@as(usize, 1), try inFlightAfter(fe_image ++ "image.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', '/a.png'); document.body.append(svg); true"));
    try testing.expectEqual(@as(usize, 0), try inFlightAfter(fe_image ++ "document.body.append(svg); true"));
    // An HTML element of that name is no filter primitive.
    try testing.expectEqual(@as(usize, 0), try inFlightAfter(
        \\const html = document.createElementNS('http://www.w3.org/1999/xhtml', 'feImage');
        \\html.setAttribute('href', '/a.png');
        \\document.body.append(html);
        \\true
    ));
}

test "an inserted feImage's own insertion steps fetch the image its href names" {
    try helpers.onFreshThread(feImage);
}

fn expectText(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const text = try page.evaluate(source);
    defer testing.allocator.free(text);
    testing.expectEqualStrings(expected, text) catch |err| {
        std.debug.print("{s}\n", .{source});
        return err;
    };
}

fn nonces() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    // A policy the response's header delivered: nonce hiding applies (HTML 2.5.6).
    const container = dom.policy_containers.of(document) orelse return error.NoPolicyContainer;
    container.csp_list.contains_header_policy = true;
    try page.run(
        \\globalThis.show = (e) => `${e.getAttribute('nonce')}|${e.nonce}`;
        \\globalThis.make = (html) => html ? document.createElement('div') : document.createElementNS('http://www.w3.org/2000/svg', 'g');
        \\globalThis.inserted = (e) => { document.body.append(e); const s = show(e); e.remove(); return s; };
    );
    // Both halves: an HTML element hides in its post-connection steps, an SVG one in its insertion steps.
    inline for (.{ "true", "false" }) |html| {
        // By its attribute: hidden, and the slot kept.
        try expectText(page, "(() => { const e = make(" ++ html ++ "); e.setAttribute('nonce', 'abc'); return inserted(e); })()", "|abc");
        // By the property alone: no attribute before or after, and the slot kept.
        try expectText(page, "(() => { const e = make(" ++ html ++ "); e.nonce = 'abc'; return inserted(e); })()", "null|abc");
        // A clone of each, and of an element whose nonce was hidden already.
        try expectText(page, "(() => { const e = make(" ++ html ++ "); e.setAttribute('nonce', 'abc'); return inserted(e.cloneNode()); })()", "|abc");
        try expectText(page, "(() => { const e = make(" ++ html ++ "); e.nonce = 'abc'; return inserted(e.cloneNode()); })()", "null|abc");
        try expectText(page, "(() => { const e = make(" ++ html ++ "); e.setAttribute('nonce', 'abc'); inserted(e); return inserted(e.cloneNode()); })()", "|abc");
        // No nonce at all: nothing made for it.
        try expectText(page, "inserted(make(" ++ html ++ ").cloneNode())", "null|");
    }
}

test "a nonce is hidden and kept for an element that has it by the property alone, and for a clone" {
    try helpers.onFreshThread(nonces);
}
