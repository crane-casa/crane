//! node650 (GitHub #650): what making an Event and an element takes from
//! the Browser's heap, and the behaviour the cheaper paths must keep.
//!
//! Measured at main 1054354ee (Linux, release crane, branch stacks;
//! wpt-results/lanes/node650/measure/): every block a platform object takes
//! from Crane's hardened heap costs about 800-950 instructions over its life
//! (allocate, free, zero on free, verify on reissue, the task quarantine).
//! `new Event('x')` took five blocks - its slot, its State, its internal
//! state (dom.event_dispatch.EventState, a block of its own), a copy of its
//! type, and the argument's conversion - 4.7 k of its 16.4 k instructions.
//! Blink and WebKit keep an event's type as an atom and its flags in the
//! event object itself (Event::type_ an AtomicString, m_type an AtomString);
//! Gecko's WidgetEvent is a second object, but its type an atom.
//!
//! The kept-block counts below are per object KEPT (the objects stay reachable,
//! so nothing is freed in between): the blocks an object holds for its life.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

/// Every block the Browser's heap holds now, in every partition (what a
/// free gave back, quarantined or cached, is not held).
fn liveBlocks(page: helpers.Page) !usize {
    const heap_engine = page.browser.scope.existingHeapEngine() orelse return error.NoEngine;
    const s = heap_engine.stats();
    return s.node.live_blocks + s.satellite.live_blocks + s.objects.live_blocks + s.general_objects.live_blocks + s.bytes.live_blocks;
}

/// The heap blocks each object `make(n)` makes and keeps, by two counts:
/// `make(100)` then `make(1100)`, so what the first calls set up once (the
/// wrapper cache's first chunk, the array's growth) is not counted.
fn keptBlocksPerObject(page: helpers.Page, comptime maker: []const u8) !f64 {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); };");
    try page.run("make(100)");
    const before = try liveBlocks(page);
    try page.run("make(1000)");
    const after = try liveBlocks(page);
    try page.run("keep.length = 0");
    return @as(f64, @floatFromInt(after -| before)) / 1000.0;
}

/// Script's completion as a string, compared with `expected`.
fn expectScript(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) {
        std.debug.print("script: {s}\nexpected: {s}\ngot: {s}\n", .{ source, expected, got });
        return error.TestExpectedEqual;
    }
}

fn eventKeepsTwoBlocks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const per_event = try keptBlocksPerObject(page, "new Event('x')");
    std.debug.print("node650: new Event('x') keeps {d:.2} heap blocks\n", .{per_event});
    // Its slot and its State: the type is in the State (a type of 23 bytes or
    // less that is not a listed type), and so is the internal state.
    try testing.expect(per_event <= 2.1);
    // A listed type has no copy either, and a long one has exactly one.
    const listed = try keptBlocksPerObject(page, "new Event('click')");
    try testing.expect(listed <= 2.1);
    const long = try keptBlocksPerObject(page, "new Event('a-type-longer-than-twenty-three-bytes')");
    std.debug.print("node650: a long-typed Event keeps {d:.2} heap blocks\n", .{long});
    try testing.expect(long <= 3.1);
    // A subclass keeps Event's state in its State too: at most its own
    // state block more than an Event.
    const custom = try keptBlocksPerObject(page, "new CustomEvent('x')");
    std.debug.print("node650: new CustomEvent('x') keeps {d:.2} heap blocks\n", .{custom});
    try testing.expect(custom <= per_event + 1.1);
}

test "node650: new Event('x') keeps two heap blocks, its slot and its State" {
    try helpers.onFreshThread(eventKeepsTwoBlocks);
}

fn elementKeepsTwoBlocks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const per_element = try keptBlocksPerObject(page, "document.createElement('div')");
    std.debug.print("node650: createElement('div') keeps {d:.2} heap blocks\n", .{per_element});
    try testing.expect(per_element <= 2.1);
}

test "node650: createElement('div') keeps two heap blocks, its slot and its State" {
    try helpers.onFreshThread(elementKeepsTwoBlocks);
}

fn eventTypes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // DOM 2.2: "initialize event's type attribute to type" - any string, kept
    // exactly: short and long, listed and unlisted, empty, non-ASCII, a lone
    // surrogate (a DOMString is any sequence of code units).
    try expectScript(page, "x", "new Event('x').type");
    try expectScript(page, "", "new Event('').type");
    try expectScript(page, "click", "new Event('click').type");
    try expectScript(page, "abcdefghijklmnopqrstuvw", "new Event('abcdefghijklmnopqrstuvw').type");
    try expectScript(page, "abcdefghijklmnopqrstuvwx", "new Event('abcdefghijklmnopqrstuvwx').type");
    try expectScript(page, "true", "const t = 'é'.repeat(12) + 'ünïcödé'; new Event(t).type === t");
    try expectScript(page, "true", "const s = 'a\\uD800b'; new Event(s).type === s");
    try expectScript(page, "true", "const l = 'y'.repeat(300); new Event(l).type === l");
    // initEvent sets the type again (DOM 2.2 "initialize"), from short to
    // long and back; a dispatched event's listeners see it.
    try expectScript(page, "long-type-name-for-the-init-event-test,s,s",
        \\const e = document.createEvent('Event');
        \\e.initEvent('long-type-name-for-the-init-event-test', true, true);
        \\const first = e.type;
        \\e.initEvent('s', false, false);
        \\let seen = '';
        \\document.body.addEventListener('s', (ev) => { seen = ev.type; });
        \\document.body.dispatchEvent(e);
        \\[first, e.type, seen].join();
    );
    // A dispatched event keeps its type, its flags and its target.
    try expectScript(page, "custom-name,true,true,BODY",
        \\const e2 = new Event('custom-name', { bubbles: true, cancelable: true });
        \\let got = '';
        \\document.documentElement.addEventListener('custom-name', (ev) => { got = [ev.type, ev.bubbles, ev.cancelable, ev.target.tagName].join(); });
        \\document.body.dispatchEvent(e2);
        \\got;
    );
}

test "node650: an event's type is kept exactly, whatever its length, and initEvent sets it again" {
    try helpers.onFreshThread(eventTypes);
}

fn eventStateAndTime() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // DOM 2.2 inner event creation step 3: timeStamp is the relative high
    // resolution coarse time of the event's creation, on its relevant
    // global's clock: positive, on the 2^-3 ms grid, and in creation order
    // (tests/dom/node650_hr_time_test.zig pins the arithmetic's values).
    try expectScript(page, "true",
        \\{
        \\  const a = new Event('a').timeStamp;
        \\  const b = new CustomEvent('b').timeStamp;
        \\  const c = new Event('c').timeStamp;
        \\  a > 0 && a <= b && b <= c && (a * 8) === Math.floor(a * 8);
        \\}
    );
    // The flags live as long as the event: preventDefault, stopPropagation,
    // the dispatch flag's InvalidStateError.
    try expectScript(page, "true,true,InvalidStateError",
        \\const e = new Event('t', { cancelable: true });
        \\let err = '';
        \\document.body.addEventListener('t', (ev) => {
        \\  ev.preventDefault();
        \\  try { document.body.dispatchEvent(ev); } catch (x) { err = x.name; }
        \\});
        \\const dispatched = !document.body.dispatchEvent(e);
        \\[dispatched, e.defaultPrevented, err].join();
    );
    // Subclasses: their own members and Event's.
    try expectScript(page, "7,5,a,true",
        \\const c = new CustomEvent('c', { detail: { k: 7 }, bubbles: true });
        \\const m = new MouseEvent('click', { clientX: 5 });
        \\const k = new KeyboardEvent('keydown', { key: 'a' });
        \\[c.detail.k, m.clientX, k.key, c.bubbles].join();
    );
    // Many events made and dropped: the Browser's end checks nothing leaked.
    try page.run(
        \\for (let i = 0; i < 5000; i++) { const e = new Event(i & 1 ? 'x' : 'a-type-longer-than-twenty-three-bytes'); e.preventDefault(); }
        \\TestUtils.gc();
    );
}

test "node650: an event's flags, time stamp and subclass members are unchanged" {
    try helpers.onFreshThread(eventStateAndTime);
}

fn createElementCases() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // DOM 4.5 createElement steps 1-2: lowercased in an HTML document,
    // validated, in the HTML namespace.
    try expectScript(page, "div,DIV,true,http://www.w3.org/1999/xhtml", "const d = document.createElement('DIV'); [d.localName, d.tagName, d instanceof HTMLDivElement, d.namespaceURI].join()");
    try expectScript(page, "div,true", "const d2 = document.createElement('div'); [d2.localName, d2 instanceof HTMLDivElement].join()");
    try expectScript(page, "true,foo", "const u = document.createElement('foo'); [u instanceof HTMLUnknownElement, u.localName].join()");
    try expectScript(page, "true", "document.createElement('svg') instanceof HTMLUnknownElement");
    // An XML document keeps the case, in no namespace.
    try expectScript(page, "DIV,null", "const xd = document.implementation.createDocument(null, 'r').createElement('DIV'); [xd.localName, String(xd.namespaceURI)].join()");
    // Invalid names throw.
    try expectScript(page, "InvalidCharacterError,InvalidCharacterError", "[(() => { try { document.createElement('1a'); } catch (e) { return e.name; } })(), (() => { try { document.createElement(''); } catch (e) { return e.name; } })()].join()");
    // A valid custom element name: undefined until defined, then constructed.
    try expectScript(page, "false,true,1,true",
        \\const before = document.createElement('x-y');
        \\const undefinedFirst = before.matches(':defined');
        \\let made = 0;
        \\class XY extends HTMLElement { constructor() { super(); made++; } }
        \\customElements.define('x-y', XY);
        \\const after = document.createElement('x-y');
        \\[undefinedFirst, after instanceof XY, made, after.matches(':defined')].join();
    );
    // A customized built-in through { is }, and a known name with options.
    try expectScript(page, "true,x-btn",
        \\class XBtn extends HTMLButtonElement {}
        \\customElements.define('x-btn', XBtn, { extends: 'button' });
        \\const b = document.createElement('button', { is: 'x-btn' });
        \\[b instanceof XBtn, b.getAttribute('is') === null ? 'x-btn' : 'attr'].join();
    );
    try expectScript(page, "true", "document.createElement('p', {}) instanceof HTMLParagraphElement");
}

test "node650: createElement keeps DOM's steps: case, namespace, validation, custom elements" {
    try helpers.onFreshThread(createElementCases);
}

test "node650: createElement's known-tag path takes an already-lowercase HTML element name, and nothing else" {
    const known = html.custom_element_creation.knownHtmlTag;
    // A name an HTML document needs no lowering for, of an HTML element.
    try testing.expect(known("div") != null);
    try testing.expect(known("span") != null);
    try testing.expect(known("button") != null);
    // Anything else takes DOM's full steps: uppercase (lowered there),
    // unknown names, custom element names, names of other namespaces only.
    try testing.expect(known("DIV") == null);
    try testing.expect(known("Div") == null);
    try testing.expect(known("foo") == null);
    try testing.expect(known("x-y") == null);
    try testing.expect(known("") == null);
    try testing.expect(known("1a") == null);
}
