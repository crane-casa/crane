//! Lane ins653 (GitHub #653): what a page writes that is no String, and the attributes it sets as properties.
//!
//! A counter is `textContent = n`, a chart `setAttribute('x', 12.5)`, a state `setAttribute('aria-hidden', true)`: ToString of a
//! number or a boolean runs no script, so the write is as direct as a String's (engines/v8 string_caches.zig
//! primitiveArgument). An object's toString is script, and the generic callback's.
//!
//! `toggleAttribute` is one change or none, and a `textContent` that is emptied takes out one child: direct members too.
//!
//! `a.href = ...`, `label.htmlFor`, `button.disabled`, `el.tabIndex` set an attribute by the setter that every reflecting
//! property has: a direct member, which codegen writes from the IDL (dom.reflection.directSetter), for a value of the
//! property's own type. A property with steps of its own changes its attribute the direct way too where nobody is told of it
//! (dom.element_attributes set and remove).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Statements with one or more changes, and how many of them are direct.
const Case = struct { []const u8, i64 };

/// `values`: a hundred numbers and booleans, of every form Number::toString has.
const page_start =
    \\const some = [0, -0, 1, -1, 9, 10, 99, 100, -100, 65535, 2 ** 30, 2 ** 31 - 1, 2 ** 31, -(2 ** 31), 2 ** 32, 2 ** 53, 2 ** 53 + 2, 0.5, 0.1, 0.1 + 0.2, 1 / 3, -2.75, 12.5, 100.25, 1e20, 1e21, 1e22, 123456789012345680000, 1.5e300, 1e-6, 1e-7, 1.25e-7, 5e-324, 1.7976931348623157e308, NaN, Infinity, -Infinity, true, false];
    \\let seed = 1; const next = () => (seed = (seed * 48271) % 2147483647);
    \\while (some.length < 100) some.push(next() % 3 ? (next() - 1e9) / next() : next() * 10 ** (next() % 40 - 20));
    \\globalThis.values = some; globalThis.titled = doc.querySelector('title'); globalThis.comment = el.appendChild(doc.createComment('c'));
    \\globalThis.words = el.parentNode.appendChild(doc.createElement('p')).appendChild(doc.createTextNode('words')); globalThis.unheld = el.parentNode.appendChild(doc.createElement('p'));
    \\'ok'
;

const direct_values = [_]Case{
    .{ "const v = values[i]; el.setAttribute('data-n', v); if (el.getAttribute('data-n') === String(v)) k++;", 1 },
    .{ "const v = values[i]; words.data = v; if (words.data === String(v) && words.length === String(v).length) k++;", 1 },
    .{ "const v = values[i]; words.nodeValue = v; comment.data = v; if (words.data === String(v) && comment.nodeValue === String(v)) k++;", 2 },
    .{ "const v = values[i]; unheld.textContent = v; if (unheld.textContent === String(v)) k++;", 1 },
    .{ "const v = values[i]; span.textContent = v; if (span.firstChild.data === String(v)) k++;", 1 },
    .{ "const v = values[i]; el.id = v; el.className = v; el.title = v; if (el.id === String(v) && el.className === String(v) && el.title === String(v) && doc.getElementById(String(v)) === el) k++;", 3 },
    .{ "const v = values[i]; el.className = ''; el.classList.add(v); const there = el.classList.contains(String(v)); el.classList.remove(v); if (there && el.className === '') k++;", 3 },
    .{ "const v = values[i]; doc.title = v; if (titled.firstChild.data === String(v)) k++;", 1 },
    .{ "const v = values[i]; el.setAttribute('data-a', 'one'); el.setAttribute('data-b', v); if (el.getAttribute('data-a') === 'one' && el.getAttribute('data-b') === String(v)) k++;", 2 },
    // A number is a name as well as any, and each of the two has its text.
    .{ "el.setAttribute(i, -i); if (el.getAttribute('' + i) === '' + -i) k++; el.removeAttribute(i);", 2 },
    // Beside a String that is passed for the first time, whose text is kept for the call alone, on either side.
    .{ "el.setAttribute('data-x' + i, i); el.setAttribute(i, 'v' + i); if (el.getAttribute('data-x' + i) === '' + i && el.getAttribute('' + i) === 'v' + i) k++; el.removeAttribute('data-x' + i); el.removeAttribute(i);", 4 },
};

const direct_toggles = [_]Case{
    .{ "const on = el.toggleAttribute('data-on'); if (on === (i % 2 === 0) && el.hasAttribute('data-on') === on && (!on || el.getAttribute('data-on') === '')) k++;", 1 },
    .{ "if (el.toggleAttribute('data-on', true) === true && el.toggleAttribute('data-on', true) === true && el.hasAttribute('data-on') && el.toggleAttribute('data-on', false) === false && el.toggleAttribute('data-on', false) === false && !el.hasAttribute('data-on')) k++;", 4 },
    .{ "el.setAttribute('data-on', 'value'); if (el.toggleAttribute('data-on', true) && el.getAttribute('data-on') === 'value') k++; if (el.toggleAttribute('data-on', undefined)) k--;", 3 },
    .{ "if (el.toggleAttribute('hidden') === (i % 2 === 0) && el.hidden === (i % 2 === 0)) k++;", 1 },
    // One child goes, one that script holds, or there is none.
    .{ "const p = doc.createElement('p'), n = p.appendChild(doc.createElement('i')); p.textContent = ''; if (!p.firstChild && !n.parentNode) k++; p.textContent = '';", 3 },
    .{ "el.parentNode.append(unheld); unheld.textContent = 'x' + i; const n = unheld.firstChild; unheld.textContent = ''; if (!unheld.firstChild && !n.isConnected && n.data === 'x' + i) k++;", 3 },
};

/// The generic callback's, with what is direct beside it.
const generic = [_]Case{
    .{ "el.setAttribute('data-n', { toString: () => 'n' + i }); if (el.getAttribute('data-n') === 'n' + i) k++;", 0 },
    .{ "words.data = { valueOf: () => 1, toString: () => 'w' + i }; if (words.data === 'w' + i) k++;", 0 },
    .{ "words.data = BigInt(i); if (words.data === String(i)) k++;", 0 },
    .{ "el.setAttribute('data-n', null); const one = el.getAttribute('data-n') === 'null'; el.setAttribute('data-n', undefined); if (one && el.getAttribute('data-n') === 'undefined') k++;", 0 },
    .{ "unheld.textContent = null; if (!unheld.firstChild) k++;", 0 },
    .{ "try { words.data = Symbol(); } catch (e) { if (e instanceof TypeError) k++; }", 0 },
    .{ "try { el.setAttribute('a ' + i, 'x'); } catch (e) { if (e.name === 'InvalidCharacterError') k++; }", 0 },
    .{ "try { el.toggleAttribute('a b'); } catch (e) { if (e.name === 'InvalidCharacterError') k++; }", 0 },
    .{ "if (el.toggleAttribute('DATA-U') && el.hasAttribute('data-u') && !el.toggleAttribute('DATA-U')) k++;", 0 },
    .{ "const p = doc.createElement('p'); p.append(doc.createElement('i')); p.append(doc.createElement('b')); p.textContent = ''; if (!p.firstChild) k++;", 3 },
};

fn expectDirect(fixture: *Fixture, comptime cases: []const Case) !void {
    var failed = false;
    inline for (cases) |case| expectDirectCase(fixture, comptime loopOf(case[0]), case[1] * 100) catch {
        std.debug.print("  of: {s}\n", .{case[0]});
        failed = true;
    };
    try testing.expect(!failed);
}

fn expectDirectCase(fixture: *Fixture, source: []const u8, changes: i64) !void {
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk(source);
    const made = try fixture.counter("direct_writes") - before;
    if (made == changes) return;
    std.debug.print("{d} direct changes, not {d}\n", .{ made, changes });
    return error.NotDirect;
}

test "a number and a boolean are written as directly as a String, and are the text that String() gives" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectDirect(&fixture, &direct_values);
}

test "toggleAttribute and an emptied textContent are direct changes" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectDirect(&fixture, &direct_toggles);
    // An observer hears of a toggled attribute, by its name and its old value.
    try fixture.expectOk("globalThis.watch = new MutationObserver(() => {}); watch.observe(el, { attributes: true, attributeOldValue: true }); 'ok'");
    try expectDirect(&fixture, &.{
        .{ "el.toggleAttribute('data-on'); const [record] = watch.takeRecords(); if (record.attributeName === 'data-on' && record.oldValue === (i % 2 ? '' : null)) k++;", 1 },
    });
}

test "a value whose text is made by script, or that has none, and a name to lowercase are the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectDirect(&fixture, &generic);
}

const property_start =
    \\globalThis.link = el.appendChild(doc.createElement('a')); globalThis.box = el.appendChild(doc.createElement('input')); box.type = 'checkbox';
    \\globalThis.field = el.appendChild(doc.createElement('input')); globalThis.button = el.appendChild(doc.createElement('button')); globalThis.label = el.appendChild(doc.createElement('label'));
    \\const group = el.appendChild(doc.createElement('form')); group.innerHTML = '<input type=radio name=g><input type=RADIO name=g><input name=g type=radio>'; globalThis.radios = [...group.children];
    \\globalThis.cell = doc.createElement('td'); globalThis.picture = doc.createElement('img'); globalThis.circle = doc.createElementNS('http://www.w3.org/2000/svg', 'circle');
    \\'ok'
;

/// A property that reflects an attribute, set to a value of its own type: codegen writes its direct setter. `size` and `rel`
/// have setters of their own, which are counted where they write the attribute (`work_counts.quiet_attributes`).
const direct_properties = [_]Case{
    .{ "el.hidden = i % 2 === 0; if (el.hidden === (i % 2 === 0) && el.getAttribute('hidden') === (i % 2 ? null : '')) k++;", 1 },
    .{ "button.disabled = true; const there = button.getAttribute('disabled') === ''; button.disabled = true; button.disabled = false; button.disabled = false; if (there && !button.hasAttribute('disabled')) k++;", 4 },
    .{ "box.checked = i % 2 === 0; if (box.checked === (i % 2 === 0) && box.matches(':checked') === box.checked && !box.hasAttribute('checked')) k++;", 1 },
    // A radio button that is checked unchecks the others of its group.
    .{ "radios[i % 3].checked = true; if (radios.filter((r) => r.checked).length === 1 && radios[i % 3].checked) k++;", 1 },
    .{ "el.tabIndex = i - 50; if (el.tabIndex === i - 50 && el.getAttribute('tabindex') === String(i - 50)) k++;", 1 },
    .{ "circle.tabIndex = i; if (circle.getAttribute('tabindex') === '' + i) k++;", 1 },
    .{ "cell.colSpan = i + 1; cell.rowSpan = 0; if (cell.colSpan === i + 1 && cell.getAttribute('rowspan') === '0') k++;", 2 },
    .{ "field.maxLength = i; field.size = i + 1; if (field.maxLength === i && field.getAttribute('size') === String(i + 1)) k++;", 1 },
    .{ "link.href = '/page?' + i; if (link.getAttribute('href') === '/page?' + i && link.href.endsWith('/page?' + i)) k++;", 1 },
    .{ "link.target = '_blank'; link.rel = 'next'; link.target = ''; if (link.relList.contains('next') && link.getAttribute('target') === '') k++;", 2 },
    .{ "picture.alt = 'p' + i; label.htmlFor = 'f' + i; field.placeholder = '\\u00e9 ' + i; if (picture.alt === 'p' + i && label.getAttribute('for') === 'f' + i && field.getAttribute('placeholder') === '\\u00e9 ' + i) k++;", 3 },
    .{ "el.lang = 'x-' + i; el.accessKey = i; el.inert = true; el.inert = false; if (el.getAttribute('lang') === 'x-' + i && el.accessKey === '' + i && !el.inert) k++;", 4 },
};

/// Of another type, out of the property's range, or heard.
const generic_properties = [_]Case{
    .{ "el.hidden = 'until-found'; const one = el.getAttribute('hidden'); el.hidden = 0; const two = el.hasAttribute('hidden'); el.hidden = null; if (one === 'until-found' && !two && !el.hasAttribute('hidden')) k++;", 0 },
    .{ "box.checked = 1; const there = box.checked; box.checked = ''; if (there === true && box.checked === false) k++;", 0 },
    .{ "el.tabIndex = '7'; const one = el.tabIndex; el.tabIndex = 2.9; const two = el.tabIndex; el.tabIndex = { valueOf: () => i }; if (one === 7 && two === 2 && el.tabIndex === i) k++;", 0 },
    .{ "let threw = 0; try { field.maxLength = -1; } catch (e) { if (e.name === 'IndexSizeError') threw++; } try { field.size = 0; } catch (e) { if (e.name === 'IndexSizeError') threw++; } if (threw === 2) k++;", 0 },
    .{ "cell.colSpan = 2 ** 31; if (cell.getAttribute('colspan') === '1') k++; cell.colSpan = -1; if (cell.getAttribute('colspan') !== '1') k--;", 1 },
    // A USVString has no lone surrogate; a DOMString has.
    .{ "link.href = '/\\ud800'; link.rel = '\\ud800'; if (link.getAttribute('href') === '/\\ufffd' && link.getAttribute('rel') === '\\ud800') k++;", 0 },
};

test "a property that reflects an attribute is set by the direct path, to a value of its own type" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(property_start);
    try expectDirect(&fixture, &direct_properties);
    try expectDirect(&fixture, &generic_properties);
    // Somebody who is told hears of each.
    try fixture.expectOk(
        \\const link = doc.body.appendChild(doc.createElement('a')), watch = new MutationObserver(() => {}); watch.observe(link, { attributes: true });
        \\link.href = '/one'; link.href = '/one'; link.rel = 'next'; link.hidden = true; link.hidden = false; link.hidden = false; link.tabIndex = 1;
        \\const heard = watch.takeRecords().map((r) => r.attributeName).join();
        \\heard === 'href,href,rel,hidden,hidden,tabindex' ? 'ok' : heard
    );
}

/// `setAll(d)`: every writable property of every element HTML has, set to a few values in the document `d`, and what each element
/// says then. Those of every element are asked of one. Not the few that parse or load, or take an object. An element whose Attr
/// nodes script was given has no direct writes any more, so they are read by name.
const properties =
    \\globalThis.setAll = (d) => {
    \\  const out = [], w = d.defaultView, root = d.body.appendChild(d.createElement('section'));
    \\  const names = 'a abbr area audio base blockquote body br button canvas caption col data datalist del details dialog div dl embed fieldset font form frame frameset h1 hr html iframe img input ins label legend li link map marquee menu meta meter object ol optgroup option output p param pre progress q script select slot source span style table tbody td template textarea time title tr track ul video'.split(' ');
    \\  const apart = new Set(['innerHTML', 'outerHTML', 'innerText', 'outerText', 'textContent', 'nodeValue', 'src', 'srcset', 'imageSrcset', 'data', 'poster', 'srcdoc', 'srcObject', 'style', 'scrollTop', 'scrollLeft', 'currentTime', 'text', 'length', 'selectedIndex', 'files', 'valueAsDate', 'editContext', 'contentEditable', 'designMode', 'outputLanguage']);
    \\  const values = ['', 'aa', 'a B', ' 7 ', '/x/y?z', '\u00e9', '\ud800', 0, 1, -1, 12, 2 ** 31 - 1, -(2 ** 31), 2 ** 31, 1.5, true, false, null, undefined, 'aa', 'aa'];
    \\  for (const name of names) {
    \\    const connected = root.appendChild(d.createElement(name)), alone = d.createElement(name);
    \\    for (let proto = Object.getPrototypeOf(alone); proto !== w.Node.prototype; proto = Object.getPrototypeOf(proto)) {
    \\      if (name !== 'div' && (proto === w.HTMLElement.prototype || proto === w.Element.prototype)) break;
    \\      for (const [property, { set }] of Object.entries(Object.getOwnPropertyDescriptors(proto))) {
    \\        if (!set || apart.has(property) || property.startsWith('on')) continue;
    \\        for (const element of [connected, alone]) for (const value of values) {
    \\          let threw = '', now; try { element[property] = value; } catch (e) { threw = e.name; } try { now = String(element[property]); } catch (e) { now = e.name; }
    \\          out.push(name + '.' + property + ' = ' + String(value) + ': ' + threw + ' ' + element.getAttributeNames().map((a) => a + '=' + element.getAttribute(a)).join() + ' ' + now + ' ' + (d.getElementById('aa') === element));
    \\        }
    \\      }
    \\    }
    \\    connected.remove();
    \\  }
    \\  return out;
    \\};
    \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
    \\'ok'
;

test "every property of every element, set the direct way where nobody is told, leaves what the generic steps leave" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(properties);
    // A property with steps of its own changes its attribute the direct way too, from inside the generic callback.
    var made: dom.work_counts.Counts = .{};
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    {
        const counting = dom.work_counts.overrideForTest(&made);
        defer counting.restore();
        try fixture.expectOk("globalThis.direct = setAll(two[0]); 'ok'");
    }
    if (counts) {
        const written = try fixture.counter("direct_writes") - before;
        if (written < 4000 or made.quiet_attributes < 400) std.debug.print("{d} direct writes, {d} quiet attributes\n", .{ written, made.quiet_attributes });
        try testing.expect(written >= 4000 and made.quiet_attributes >= 400);
    }
    made = .{};
    {
        const stepped = dom.node_steps.overrideDirectForTest(false);
        defer stepped.restore();
        const counting = dom.work_counts.overrideForTest(&made);
        defer counting.restore();
        try fixture.expectOk("globalThis.stepped = setAll(two[1]); 'ok'");
    }
    if (counts) try testing.expectEqual(@as(u64, 0), made.quiet_attributes);
    try fixture.expectOk("direct.length === stepped.length && direct.length > 8000 && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.length + ': ' + direct.map((d, at) => [d, stepped[at]]).filter(([d, s]) => d !== s).slice(0, 4).join(' / ')");
}
