//! Lane ins653 (GitHub #653): a change of one attribute that nothing is told of - no observer, no custom element, no step
//! of the attribute's own - is made by the binding's direct path (engines/v8 direct_members.zig; the list is codegen's):
//! `element.id = ..`, `className`, `title`, `setAttribute` and `removeAttribute`.
//!
//! The direct path only leaves work out, so the first test counts that it engaged, once a call and outside the
//! DOM-algorithm bracket, and the next that it did not where something is to be told: there the generic callback runs from
//! its first step, and what it does is seen by the page. Every question the direct path asks (src/webidl/impls/Element.zig,
//! `tellsNobody`) has a case of its own in that list. The last test compares: thousands of mixed writes on two documents, one
//! of which never takes the direct path, and then everything a page can read of the two.
//!
//! A value that is an object - `new String('a')` - is converted by the generic callback, and is the same text: that is how
//! a test asks for the generic path.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Statements of one or more writes, how many, and what the page reads of them.
const Direct = struct { []const u8, i64 };

const direct_writes = [_]Direct{
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.id = v; if (el.id === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.className = v; if (el.className === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.title = v; if (el.getAttribute('title') === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.slot = v; if (el.getAttribute('slot') === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.setAttribute('slot', v); if (el.slot === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.setAttribute('id', v); if (el.id === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.setAttribute('class', v); if (el.className === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.setAttribute('data-x', v); if (el.getAttribute('data-x') === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; el.setAttribute('aria-label', v); if (el.getAttribute('aria-label') === v) k++;", 1 },
    // The value it had, and none.
    .{ "el.id = 'same'; if (el.id === 'same') k++;", 1 },
    .{ "el.id = ''; if (el.id === '' && el.hasAttribute('id')) k++;", 1 },
    // A new value each time; one longer than the table of short texts holds; one that is not ASCII.
    .{ "el.id = 'row-' + i; if (el.id === 'row-' + i) k++;", 1 },
    .{ "el.setAttribute('data-x', 'a value of more than thirty-two bytes, number ' + i); if (el.hasAttribute('data-x')) k++;", 1 },
    .{ "el.className = '\\u00e9t\\u00e9 ' + i; if (el.className === '\\u00e9t\\u00e9 ' + i) k++;", 1 },
    // One String as the name and as the value.
    .{ "el.setAttribute('title', 'title'); if (el.getAttribute('title') === 'title') k++;", 1 },
    // An attribute that comes and goes.
    .{ "el.setAttribute('data-y', 'y'); el.removeAttribute('data-y'); if (!el.hasAttribute('data-y')) k++;", 2 },
    .{ "el.id = 'aa'; el.removeAttribute('id'); if (el.id === '') k++;", 2 },
    .{ "el.className = 'aa'; el.removeAttribute('class'); if (el.className === '') k++;", 2 },
    // Of an element in no document, and of one that is no HTML element.
    .{ "const v = i & 1 ? 'aa' : 'bb'; inner.id = v; if (inner.id === v) k++;", 1 },
    .{ "const v = i & 1 ? 'aa' : 'bb'; circle.setAttribute('id', v); if (circle.id === v) k++;", 1 },
    // Of an element whose type has change steps, for other attributes (dom.attribute_change_steps.TypeSteps).
    .{ "const v = i & 1 ? 'aa' : 'bb'; for (const e of typed) e.className = v; if (typed.every((e) => e.className === v)) k++;", typed_elements.len },
    .{ "for (const e of typed) e.setAttribute('data-x', 'x' + i); if (typed.every((e) => e.getAttribute('data-x') === 'x' + i)) k++;", typed_elements.len },
    .{ "input.setAttribute('value', 'v' + i); if (input.getAttribute('value') === 'v' + i) k++;", 1 },
    // Of a copy that shares its source's list: the source keeps its own.
    .{ "const v = 'c' + i; copies[i].setAttribute('data-c', v); if (copies[i].getAttribute('data-c') === v && el.getAttribute('data-c') === 'source') k++;", 1 },
};

/// One of each type with attribute change steps of its own, but the animation elements', which take every attribute.
const typed_elements = [_][]const u8{
    "audio", "base",   "button",   "canvas", "details", "dialog", "embed", "iframe", "img",   "input", "link",
    "meta",  "object", "optgroup", "option", "script",  "select", "slot",  "source", "style", "track", "video",
};
const typed_list = blk: {
    var list: []const u8 = "";
    for (typed_elements) |name| list = list ++ "'" ++ name ++ "', ";
    break :blk "[" ++ list ++ "]";
};

test "a write that nothing is told of is made by the direct path, once a call, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.circle = doc.createElementNS('http://www.w3.org/2000/svg', 'circle');
        \\doc.body.append(circle);
        \\el.setAttribute('data-c', 'source');
        \\globalThis.copies = Array.from({ length: 100 }, () => el.cloneNode(false));
        \\'ok'
    );
    try fixture.expectOk("globalThis.typed = " ++ typed_list ++ ".map((name) => doc.body.appendChild(doc.createElement(name))); globalThis.input = typed.find((e) => e.localName === 'input'); 'ok'");
    var failed = false;
    inline for (direct_writes) |case| failed = !try isDirect(&fixture, case) or failed;
    // Observers that want no record of these writes: of an ancestor's own attributes, of another name, of children alone.
    try fixture.expectOk(
        \\globalThis.watch = new MutationObserver(() => {});
        \\watch.observe(doc.documentElement, { attributes: true });
        \\watch.observe(doc.body, { attributes: true, attributeFilter: ['data-z'], subtree: true });
        \\watch.observe(doc, { childList: true, characterData: true, subtree: true });
        \\'ok'
    );
    inline for (direct_writes) |case| failed = !try isDirect(&fixture, case) or failed;
    try fixture.expectOk("watch.takeRecords().length === 0 ? 'ok' : 'told'");
    try testing.expect(!failed);
}

test "an attribute that comes and goes finds its name again: no record is made or freed for it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const document = fixture.browser.current_context.?.document_instance.?;
    const scope = runtime.BrowserScope.ofInstance(document);
    // Three names in turn, as a component's state goes on and off.
    const turn = "for (const n of ['data-open', 'data-busy', 'data-turn']) { el.setAttribute(n, 'y'); el.removeAttribute(n); } if (el.attributes.length === 2) k++;";
    try fixture.expectOk(comptime loopOf(turn));
    const made_and_freed = dom.attribute_names.changesOf(scope);
    try testing.expect(made_and_freed != 0);
    try fixture.expectOk(comptime loopOf(turn));
    try testing.expectEqual(made_and_freed, dom.attribute_names.changesOf(scope));
}

/// Whether the writes of `case` did what they should have, each a direct one outside the bracket: said, when not.
fn isDirect(fixture: *Fixture, comptime case: Direct) !bool {
    const before = try fixture.counter("direct_writes");
    const entries = try fixture.bindingEntries();
    try fixture.expectOk(comptime loopOf(case[0]));
    const made = try fixture.counter("direct_writes") - before;
    const bracketed = try fixture.bindingEntries() - entries;
    if (made == case[1] * 100 and bracketed == 0) return true;
    std.debug.print("{d} direct writes and {d} calls in the bracket: {s}\n", .{ made, bracketed, case[0] });
    return false;
}

test "a direct write to an element that a use element shows is shown by it after the next task" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\doc.body.insertAdjacentHTML('beforeend', '<svg><g id=g><circle class=c /></g><use href=#g /></svg>');
        \\globalThis.shown = doc.querySelector('circle'); globalThis.use = doc.querySelector('use');
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    const document = fixture.browser.current_context.?.document_instance.?;
    const use = (try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("use"))) orelse return error.NoUse;
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk("shown.setAttribute('class', 'drawn'); el.id = 'elsewhere'; shown.className.baseVal === 'drawn' ? 'ok' : 'not written'");
    try testing.expectEqual(before + 2, try fixture.counter("direct_writes"));
    try loop_settle.settle(fixture.browser);
    const shadow = dom.shadow_hosts.rootForHost(use) orelse return error.NoUseTree;
    var copies = dom.tree_helpers.ShadowIncludingWalk.init(dom.instance_bridge.getNodeBase(shadow).?);
    const drawn = while (copies.next()) |node| {
        if (node.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        const attributes = dom.element_data.ofElement(node);
        if (std.mem.eql(u8, attributes.name.local_name, "circle")) break attributes.classValue();
    } else return error.NoCopy;
    try testing.expectEqualStrings("drawn", drawn);
}

/// A write the generic callback must make, and what the page sees of it.
const Generic = struct {
    /// The question that says so.
    what: []const u8,
    /// Run once before it.
    setup: []const u8 = "",
    /// The write, run 100 times. It adds to `k` when what it should have done was done, and is no direct one.
    write: []const u8,
};

/// In one page: nothing of these stays with the document.
const generic_writes = [_]Generic{
    // The arguments.
    .{ .what = "a name to lowercase", .write = "el.setAttribute('DATA-U', 'u' + i); if (el.attributes['data-u'].value === 'u' + i) k++;" },
    .{ .what = "a name to lowercase, of an attribute that goes", .setup = "", .write = "el.setAttribute(new String('data-u'), 'u'); el.removeAttribute('DATA-U'); if (el.attributes['data-u'] === undefined) k++;" },
    .{ .what = "a name no attribute can have", .write = "try { el.setAttribute('a b', ''); } catch (e) { if (e.name === 'InvalidCharacterError') k++; }" },
    .{ .what = "a name no attribute can have, though this one has it", .setup = "globalThis.odd = new DOMParser().parseFromString('<p =a=1>', 'text/html').querySelector('p');", .write = "try { odd.setAttribute('=a', '2'); } catch (e) { if (e.name === 'InvalidCharacterError' && odd.attributes[0].name === '=a' && odd.attributes[0].value === '1') k++; }" },
    .{ .what = "an empty name", .write = "try { el.setAttribute('', ''); } catch (e) { if (e.name === 'InvalidCharacterError') k++; }" },
    .{ .what = "a value that is an object", .write = "el.setAttribute('data-n', { toString: () => 'n' + i }); if (el.attributes['data-n'].value === 'n' + i) k++;" },
    .{ .what = "a value whose conversion runs script", .write = "let ran = 0; el.id = { toString() { ran++; return 'made'; } }; if (ran === 1 && el.attributes.id.value === 'made') k++;" },
    .{ .what = "a name whose conversion runs script", .write = "el.setAttribute({ toString: () => 'data-o' }, 'o'); if (el.attributes['data-o'].value === 'o') k++;" },
    .{ .what = "null, whose text is a value", .write = "el.title = null; if (el.attributes.title.value === 'null') k++;" },
    .{ .what = "a value that throws", .write = "try { el.id = Symbol(); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "too few arguments", .write = "try { el.setAttribute('data-x'); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "a value longer than the tables keep", .write = "el.id = 'x'.repeat(300); if (el.attributes.id.value.length === 300) k++;" },
    // The receiver.
    .{ .what = "no element", .write = "try { Element.prototype.setAttribute.call(text, 'id', 'x'); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "no object of the DOM", .write = "try { Object.getOwnPropertyDescriptor(Element.prototype, 'id').set.call({}, 'x'); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "an element with no title", .setup = "globalThis.foreign = doc.createElementNS('urn:x', 'y');", .write = "try { Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'title').set.call(foreign, 'x'); } catch (e) { if (e instanceof TypeError) k++; }" },
    // The attribute's own steps.
    .{ .what = "style", .write = "el.setAttribute('style', i & 1 ? 'color: red' : 'color: blue'); if (el.style.color === (i & 1 ? 'red' : 'blue')) k++;" },
    .{ .what = "an event handler", .write = "globalThis.clicked = 0; el.setAttribute('onclick', 'clicked = ' + (i + 1)); el.click(); if (clicked === i + 1) k++;" },
    .{ .what = "name", .write = "el.setAttribute('name', 'n' + i); if (el.attributes.name.value === 'n' + i) k++;" },
    .{ .what = "an attribute that names elements", .write = "el.ariaLabelledByElements = [span]; el.setAttribute('aria-labelledby', 'none'); if (el.ariaLabelledByElements.length === 0) k++;" },
    .{ .what = "background, a style resource", .write = "el.setAttribute('background', ''); if (el.attributes.background.value === '') k++;" },
    .{ .what = "nonce, whose step every element has", .write = "el.setAttribute('nonce', 'n' + i); if (el.nonce === 'n' + i) k++;" },
    .{ .what = "popover, whose change hides it", .setup = "globalThis.pop = doc.createElement('div'); pop.popover = 'auto'; doc.body.append(pop);", .write = "pop.showPopover(); pop.removeAttribute('popover'); const hidden = !pop.matches(new String(':popover-open')); pop.popover = 'auto'; if (hidden) k++;" },
    .{ .what = "headingoffset, a fact of the document", .write = "el.setAttribute('headingoffset', '1'); if (el.attributes.headingoffset.value === '1') k++;" },
    .{ .what = "an attribute in a namespace that has the name", .setup = "globalThis.spaced = doc.createElement('b'); spaced.setAttributeNS('urn:1', 'data-s', 'a');", .write = "spaced.setAttribute('data-s', 'b' + i); if (spaced.attributes.length === 1 && spaced.attributes[0].namespaceURI === 'urn:1' && spaced.attributes[0].value === 'b' + i) k++;" },
    // The element type's.
    .{ .what = "an input's type", .setup = "globalThis.input = doc.createElement('input'); doc.body.append(input);", .write = "input.setAttribute('type', i & 1 ? 'text' : 'checkbox'); if (input.type === (i & 1 ? 'text' : 'checkbox')) k++;" },
    .{ .what = "an input's checked", .write = "input.setAttribute('checked', ''); const was = input.checked; input.removeAttribute('checked'); if (was && !input.checked) k++;" },
    .{ .what = "a select's multiple", .setup = "globalThis.select = doc.createElement('select'); select.innerHTML = '<option>1<option>2'; doc.body.append(select);", .write = "select.setAttribute('multiple', ''); for (const o of select.options) o.selected = true; const both = select.selectedOptions.length; select.removeAttribute('multiple'); if (both === 2 && select.selectedOptions.length === 1) k++;" },
    .{ .what = "a dialog's open", .setup = "globalThis.dialog = doc.createElement('dialog'); doc.body.append(dialog);", .write = "dialog.setAttribute('open', ''); dialog.removeAttribute('open'); if (!dialog.open) k++;" },
    // An element the document has named properties of: the engine is told.
    .{ .what = "a form's ID", .setup = "globalThis.form = doc.createElement('form'); form.name = 'formed'; doc.body.append(form);", .write = "form.setAttribute('id', 'f' + i); if (window['f' + i] === form && document.formed === form) k++;" },
    // An Attr node handed out for the attribute.
    .{ .what = "an Attr node of the attribute", .setup = "el.setAttribute('data-a', ''); globalThis.attr = el.getAttributeNode('data-a');", .write = "el.setAttribute('data-a', 'a' + i); if (attr.value === 'a' + i && attr.ownerElement === el) k++;" },
    .{ .what = "an Attr node of the attribute that goes", .write = "el.setAttributeNode(doc.createAttribute('data-b')); const node = el.getAttributeNode('data-b'); node.value = 'b' + i; el.removeAttribute('data-b'); if (node.ownerElement === null && node.value === 'b' + i) k++;" },
};

test "a write that something is told of is the generic callback's, whose steps all run" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var failed = false;
    inline for (generic_writes) |case| {
        if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
        failed = !try isGeneric(&fixture, case.what, comptime loopOf(case.write)) or failed;
    }
    try testing.expect(!failed);
}

/// Whether the writes of `source` did what they should have, and none was a direct one: said, when not, with `what`.
fn isGeneric(fixture: *Fixture, what: []const u8, source: []const u8) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(source) catch |err| {
        std.debug.print("{s}: {s}\n", .{ what, @errorName(err) });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    if (made != 0) std.debug.print("{s}: {d} direct writes\n", .{ what, made });
    return made == 0;
}

/// Each in a page of its own: the document keeps the fact.
const generic_documents = [_]Generic{
    .{
        .what = "an observer in the document",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(doc, { attributes: true, subtree: true, attributeOldValue: true });",
        .write = "el.id = 'o' + i; const [r] = watch.takeRecords(); if (r.target === el && r.attributeName === 'id' && r.oldValue === (i ? 'o' + (i - 1) : 'a')) k++;",
    },
    .{
        .what = "a custom element",
        .setup = "globalThis.heard = []; customElements.define('x-e', class extends HTMLElement { static observedAttributes = ['id', 'title', 'data-x']; attributeChangedCallback(...a) { heard.push(a.join()); } }); globalThis.custom = doc.createElement('x-e'); doc.body.append(custom);",
        .write = "heard.length = 0; custom.id = 'i'; custom.setAttribute('data-x', 'x'); custom.title = 't'; custom.removeAttribute('data-x'); custom.removeAttribute('id'); custom.removeAttribute('title'); if (heard.join(' ') === 'id,,i, data-x,,x, title,,t, data-x,x,, id,i,, title,t,,') k++;",
    },
    .{
        .what = "an observer of the element's children's names",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(el, { attributes: true, attributeFilter: ['id', 'title'], subtree: true });",
        .write = "span.id = 'o' + i; span.setAttribute('title', 'o'); span.removeAttribute('title'); const r = watch.takeRecords(); if (r.length === 3 && r.every((x) => x.target === span)) k++;",
    },
    .{
        .what = "a form owner the document keeps",
        .setup = "customElements.define('x-f', class extends HTMLElement { static formAssociated = true; constructor() { super(); this.i = this.attachInternals(); } }); doc.body.insertAdjacentHTML('beforeend', '<div id=owner></div><x-f form=owned></x-f><form id=owned></form>'); globalThis.owner = doc.getElementById('owner'); globalThis.control = doc.querySelector('x-f');",
        .write = "owner.id = i & 1 ? 'owned' : 'owner'; if (control.i.form === (i & 1 ? null : doc.querySelector('form'))) k++;",
    },
    .{
        // In a document that a parser is at work on, with no body yet: one that is there waits for nothing.
        .what = "a link that waits for an element",
        .setup = "doc.open(); doc.write('<!doctype html><link rel=expect href=#awaited blocking=render>'); globalThis.awaited = doc.documentElement.appendChild(doc.createElement('p'));",
        .write = "awaited.id = i & 1 ? 'awaited' : 'other'; if (doc.getElementById('awaited') === (i & 1 ? awaited : null)) k++;",
    },
};

test "a document in which something is told of a change gives the write to the generic callback" {
    if (!counts) return error.SkipZigTest;
    var failed = false;
    inline for (generic_documents) |case| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(comptime case.setup ++ " 'ok'");
        failed = !try isGeneric(&fixture, case.what, comptime loopOf(case.write)) or failed;
    }
    try testing.expect(!failed);
}

/// A DevTools agent of the page's Browser, and what its probes heard: of each change of an attribute its name and its new
/// value, of a styled element's style attribute that the inline style is another.
const Agent = struct {
    heard: std.ArrayListUnmanaged(u8) = .empty,
    sink: *dom.inspector_probes.Sink = undefined,
    before: dom.inspector_probes.Sink = undefined,

    fn begin(self: *Agent, fixture: *Fixture) !void {
        const document = fixture.browser.current_context.?.document_instance.?;
        self.sink = try runtime.BrowserScope.ofInstance(document).table(.inspector_probes, dom.inspector_probes.Sink);
        self.before = self.sink.*;
        self.sink.set(self, &vtable);
        dom.inspector_probes.agentEnabled();
    }

    fn end(self: *Agent) void {
        dom.inspector_probes.agentDisabled();
        self.sink.* = self.before;
        self.heard.deinit(testing.allocator);
    }

    fn modified(context: *anyopaque, _: *runtime.Instance, name: dom.inspector_probes.AttributeName, value: ?[]const u8) void {
        const self: *Agent = @ptrCast(@alignCast(context));
        self.heard.print(testing.allocator, "{s}{s}{s} ", .{ name.local_name, if (value == null) " gone" else "=", value orelse "" }) catch @panic("heard");
    }
    fn invalidated(context: *anyopaque, _: *runtime.Instance) void {
        const self: *Agent = @ptrCast(@alignCast(context));
        self.heard.appendSlice(testing.allocator, "style! ") catch @panic("heard");
    }

    /// The statements below call no other probe.
    const vtable: dom.inspector_probes.VTable = blk: {
        var v: dom.inspector_probes.VTable = undefined;
        v.did_modify_dom_attr = modified;
        v.did_invalidate_style_attr = invalidated;
        break :blk v;
    };
};

test "DevTools hears of a direct write as of the generic callback's, and a direct write pays what the agent's teardown queue owes" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var before = try fixture.counter("direct_writes");
    try fixture.expectOk("globalThis.text = (s) => new String(s); el.id = 'first'; 'ok'");
    try testing.expectEqual(before + 1, try fixture.counter("direct_writes"));
    before += 1;
    // A String object is one the direct writer leaves to the generic callback.
    var said: [2][]u8 = undefined;
    for (&said, [_][]const u8{ "", "text" }) |*to, as| {
        var agent: Agent = .{};
        try agent.begin(&fixture);
        defer agent.end();
        var source: [400]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "el.id = {0s}('probed'); el.id = {0s}('probed'); el.setAttribute('data-x', {0s}('1')); el.setAttribute('data-x', {0s}('2')); el.setAttribute('style', {0s}('top: 1px')); el.removeAttribute({0s}('data-x')); el.removeAttribute({0s}('style')); el.id = {0s}('first'); 'ok'", .{as}));
        to.* = try testing.allocator.dupe(u8, agent.heard.items);
    }
    defer for (said) |text| testing.allocator.free(text);
    try testing.expectEqualStrings(said[1], said[0]);
    try testing.expectEqualStrings("id=probed data-x=1 data-x=2 style! style=top: 1px data-x gone style! style gone id=first ", said[0]);
    // The style attribute has steps of its own, which a direct write leaves to the generic callback.
    try testing.expectEqual(before + 6, try fixture.counter("direct_writes"));
    before += 6;

    // A direct write's own exit pays, as every binding's does: a hook that the report runs sees the write done.
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    const document = fixture.browser.current_context.?.document_instance.?;
    const written = (try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("#first"))) orelse return error.NoElement;
    var paid: Paid = .{ .element = dom.instance_bridge.getNodeBase(written).? };
    const report_steps = queue.report_steps;
    defer queue.report_steps = report_steps;
    queue.report_steps = .{ .run = Paid.report, .data = &paid };
    queue.oweReport();
    try fixture.expectOk("el.id = 'paid'; el.id = 'again'; el.id === 'again' ? 'ok' : el.id");
    try testing.expectEqual(before + 2, try fixture.counter("direct_writes"));
    try testing.expectEqual(1, paid.times);
    try testing.expectEqualStrings("paid", paid.id[0..paid.len]);
    try testing.expect(!queue.owed.any());
}

/// What the element's ID was when the queue's report ran.
const Paid = struct {
    element: *dom.NodeBase,
    times: usize = 0,
    id: [16]u8 = undefined,
    len: usize = 0,

    fn report(data: ?*anyopaque) void {
        const self: *Paid = @ptrCast(@alignCast(data.?));
        const id = dom.element_data.ofElement(self.element).idValue();
        self.times += 1;
        self.len = @min(id.len, self.id.len);
        @memcpy(self.id[0..self.len], id[0..self.len]);
    }
};

/// What `children` answers by a name script asked it for before is kept until an ID or a name under it changes (NodeBase.
/// ChildFacts.names_known). `held` is that list; each case leaves the names as the next one finds them.
const named_children = [_]Direct{
    .{ "p.id = i & 1 ? 'one' : 'other'; if (held.one === (i & 1 ? p : undefined) && held.other === (i & 1 ? undefined : p) && held.namedItem('one') === (i & 1 ? p : null)) k++;", 1 },
    .{ "p.setAttribute('id', i & 1 ? 'one' : 'other'); if (held.one === (i & 1 ? p : undefined) && held.other === (i & 1 ? undefined : p)) k++;", 1 },
    .{ "p.removeAttribute('id'); const gone = held.one === undefined && held.namedItem('one') === null; p.id = 'one'; if (gone && held.one === p) k++;", 2 },
};

/// The same for the name attribute, of an element that is no named element of its document and of one that is: whichever path
/// writes it.
const named_by_name = [_][]const u8{
    "a.name = i & 1 ? 'two' : 'more'; if (held.two === (i & 1 ? a : undefined) && held.more === (i & 1 ? undefined : a)) k++;",
    "a.setAttribute('name', i & 1 ? 'two' : 'more'); if (held.two === (i & 1 ? a : undefined) && held.more === (i & 1 ? undefined : a)) k++;",
    "a.removeAttribute('name'); const gone = held.two === undefined && held.more === undefined; a.setAttribute('name', 'two'); if (gone && held.two === a) k++;",
    "f.name = i & 1 ? 'three' : 'most'; if (held.three === (i & 1 ? f : undefined) && held.most === (i & 1 ? undefined : f)) k++;",
    "f.removeAttribute('name'); const gone = held.three === undefined && held.most === undefined; f.setAttribute('name', 'three'); if (gone && held.three === f) k++;",
};

test "a direct write of an ID, and any write of a name, is seen by the parent's children, asked for the old one before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.box = doc.body.appendChild(doc.createElement('div')); box.innerHTML = '<p id=one></p><a name=two></a><form name=three></form><i></i>';
        \\globalThis.held = box.children; globalThis.p = held[0]; globalThis.a = held[1]; globalThis.f = held[2];
        \\held.one === p && held.two === a && held.three === f && held.none === undefined ? 'ok' : 'the names at first'
    );
    inline for (named_children) |case| {
        const before = if (counts) try fixture.counter("direct_writes") else 0;
        try fixture.expectOk(comptime loopOf(case[0]));
        if (counts) try testing.expectEqual(before + case[1] * 100, try fixture.counter("direct_writes"));
    }
    inline for (named_by_name) |source| try fixture.expectOk(comptime loopOf(source));
}

test "what a page can read after thousands of mixed writes is what the generic path leaves" {
    // Two documents, the same writes in the same order: in the second each text is a String object, which the generic
    // callback converts. The tree changes between them are the same calls on both. Then everything that hangs from an
    // attribute is read of the two: the trees, queries of every kind, live collections made before the first write, the
    // named properties, computed styles, and - an observer comes in the last part - its records.
    var fixture = try Fixture.start();
    defer fixture.stop();
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk(
        \\(() => {
        \\const css = '#r1 { color: rgb(1, 0, 0) } .k1 { margin-left: 1px } .k2.k3 { margin-left: 2px } [data-x] { padding-left: 3px } [data-x="v1"] > * { padding-top: 4px } [title~="t2"] + p { color: rgb(0, 2, 0) } .k4 p:first-child { margin-top: 5px } p:has(> .k5) { padding-right: 6px } [lang|=en] { padding-bottom: 7px }';
        \\const make = () => {
        \\  const d = document.body.appendChild(document.createElement('iframe')).contentDocument;
        \\  d.head.appendChild(d.createElement('style')).textContent = css;
        \\  for (let i = 0; i < 12; i++) { const p = d.body.appendChild(d.createElement(i % 3 ? 'p' : 'div')); for (let j = 0; j < i % 4; j++) p.appendChild(d.createElement(['p', 'input', 'b'][j])); }
        \\  return d;
        \\};
        \\const docs = [make(), make()], given = [(s) => s, (s) => new String(s)];
        \\const all = docs.map((d) => [...d.body.querySelectorAll('*')]);
        \\const live = docs.map((d, at) => [d.getElementsByClassName('k1'), d.getElementsByClassName('k2 k3'), d.getElementsByTagName('p'), d.body.children, ...all[at].slice(0, 4).map((e) => e.children)]);
        \\const bad = [];
        \\let seed = 20261222;
        \\const pick = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >> 8) % n; };
        \\const value = { id: ['r1', 'r2', 'r3', '', '\u00e91'], class: ['k1', 'k2 k3', 'k3 k2 k1', 'k4', 'k5', ''], title: ['t1', 't1 t2', ''], 'data-x': ['v1', 'v2', 'x'.repeat(40)], lang: ['en', 'en-GB', 'fr'], 'aria-label': ['a', 'b'], type: ['checkbox', 'text'], checked: ['', 'checked'] };
        \\const names = Object.keys(value);
        \\const read = (d, at) => {
        \\  const list = all[at], view = d.defaultView, place = (e) => e ? list.indexOf(e) : -1;
        \\  const out = [d.body.innerHTML];
        \\  for (const id of [...value.id, 'none']) out.push(place(d.getElementById(id)), id ? place(d.body.children[id]) : 0, id && view[id] instanceof view.Element ? place(view[id]) : -1);
        \\  for (const s of ['#r1', '.k1', '.k2.k3', '[data-x]', '[data-x="v1"]', '[title~="t2"]', '.k4 p', 'p:has(> .k5)', ':lang(en)', '#r2 > p', '[id=""]', 'p:not([class])']) out.push([...d.querySelectorAll(s)].map(place).join(), place(d.querySelector(s)));
        \\  for (const c of live[at]) out.push([...c].map(place).join());
        \\  for (const e of list) { if (!e.isConnected) continue; const s = view.getComputedStyle(e); out.push([s.color, s.marginLeft, s.marginTop, s.paddingLeft, s.paddingRight, s.paddingTop, s.paddingBottom, e.type, e.checked].join()); }
        \\  return out;
        \\};
        \\const compare = (when) => {
        \\  const [a, b] = docs.map(read);
        \\  a.forEach((x, i) => { if (x !== b[i]) bad.push(when + ' [' + i + ']: ' + x + ' for ' + b[i]); });
        \\};
        \\compare('at first');
        \\let watched = null;
        \\for (let step = 0; step < 6000 && bad.length === 0; step++) {
        \\  if (step === 5000) watched = docs.map((d) => { const m = new d.defaultView.MutationObserver(() => {}); m.observe(d, { attributes: true, subtree: true, attributeOldValue: true, childList: true }); return m; });
        \\  const e = pick(all[0].length), what = pick(20), name = names[pick(names.length)], v = value[name][pick(value[name].length)], other = pick(all[0].length);
        \\  const id = value.id[pick(value.id.length)], classes = value.class[pick(value.class.length)], title = value.title[pick(value.title.length)];
        \\  docs.forEach((d, at) => {
        \\    const element = all[at][e], as = given[at];
        \\    if (what < 5) element.setAttribute(as(name), as(v));
        \\    else if (what < 8) element.id = as(id);
        \\    else if (what < 11) element.className = as(classes);
        \\    else if (what < 13) element.title = as(title);
        \\    else if (what < 16) element.removeAttribute(as(name));
        \\    else if (what < 17) element.setAttribute(as('data-new-' + step), as('n' + step));
        \\    else if (what < 18) { const target = all[at][other]; if (!element.contains(target)) target.insertBefore(element, target.firstChild); }
        \\    else if (what < 19) element.remove();
        \\    else d.body.appendChild(element);
        \\  });
        \\  if (step % 97 === 0) compare('after ' + step);
        \\}
        \\compare('at the end');
        \\const records = (watched ?? []).map((m, at) => m.takeRecords().map((r) => [r.type, all[at].indexOf(r.target), r.attributeName, r.oldValue, r.addedNodes.length, r.removedNodes.length].join()));
        \\if (bad.length === 0) {
        \\  if (records[0].length < 500) bad.push('only ' + records[0].length + ' records');
        \\  if (records[0].length !== records[1].length) bad.push('records: ' + records.map((r) => r.length));
        \\  records[0].forEach((r, i) => { if (r !== records[1][i]) bad.push('record ' + i + ': ' + r + ' for ' + records[1][i]); });
        \\}
        \\return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
        \\})()
    );
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 2500);
}
