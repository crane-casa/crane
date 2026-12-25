//! The low level members of spatial navigation (CSS Spatial Navigation 1, 5.2 and 8.4; GitHub #223): the focusable areas in an element, the box that
//! a search stays in, and what is next in a direction. A page saw two of them, and they said `undefined` and `null` whatever was there. No browser
//! has the members: the answers are the draft's own, worked out from the boxes below.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// `at(id, left, top, width, height)` is a button there; `names` the ids of what an expression gives; `row` one line of the answer.
const setup =
    \\document.head.append(Object.assign(document.createElement('style'), { textContent:
    \\  '* { margin: 0; padding: 0; border: 0 } body { position: relative; height: 600px } button, .at { position: absolute }' }));
    \\const place = (element, id, left, top, width, height, style = '') => { element.id = id; element.style.cssText = `position: absolute; left: ${left}px; top: ${top}px; width: ${width}px; height: ${height}px; ${style}`; return element; };
    \\const at = (id, left, top, width = 40, height = 20, style = '', into = document.body) => into.appendChild(place(document.createElement('button'), id, left, top, width, height, style));
    \\const block = (id, left, top, width, height, style = '', into = document.body) => into.appendChild(place(document.createElement('div'), id, left, top, width, height, style));
    \\const named = (node) => node === null ? 'null' : node === undefined ? 'undefined' : node.id || node.nodeName;
    \\const names = (nodes) => Array.isArray(nodes) ? nodes.map(named).join(' ') : 'no list: ' + named(nodes);
    \\const around = (element, options) => ['up', 'down', 'left', 'right'].map((way) => named(element.spatialNavigationSearch(way, options))).join(' ');
    \\const row = (label, value) => { let said; try { said = value(); } catch (error) { said = `${error.name}: ${error.message}`; } return `${label}: ${said}`; };
;

fn told(script: []const u8, expected: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run(script);
    const said = try page.evaluate("told.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

fn aroundAGrid() !void {
    try told(
        \\'abcdefghi'.split('').forEach((id, i) => at(id, 100 * (i % 3), 100 * Math.floor(i / 3)));
        \\globalThis.told = [
        \\  row('from the middle', () => around(e)),
        \\  row('from a corner', () => around(a)),
        \\  row('from the other corner', () => around(i)),
        \\  row('among two', () => around(e, { candidates: [a, i] })),
        \\  row('one that is not there', () => around(e, { candidates: [h] })),
        \\  row('none', () => around(e, { candidates: [] })),
        \\  row('itself', () => around(e, { candidates: [e] })),
        \\  row('two as far: the first of the document', () => named(e.spatialNavigationSearch('up', { candidates: [c, a] }))),
        \\  row('null for both', () => around(e, { candidates: null, container: null })),
        \\  row('no direction', () => named(e.spatialNavigationSearch('north'))),
        \\];
    ,
        \\from the middle: b h d f
        \\from a corner: null d null b
        \\from the other corner: f null h null
        \\among two: a i a i
        \\one that is not there: null h null null
        \\none: null null null null
        \\itself: null null null null
        \\two as far: the first of the document: a
        \\null for both: b h d f
        \\no direction: TypeError: Failed to execute 'spatialNavigationSearch' on 'Element': The provided value 'north' is not a valid enum value of type SpatialNavigationDirection.
    );
}

fn asFarAsItIs() !void {
    try told(
        \\// From a button in the middle: near and far, in line and beside it.
        \\at('from', 200, 200);
        \\at('touches', 200, 220);
        \\at('near_beside', 260, 240);
        \\at('far_in_line', 400, 200);
        \\at('near_above_the_line', 250, 170);
        \\at('left_low', 100, 230); at('left_lower', 150, 300);
        \\at('up_wide', 0, 120, 600, 10);
        \\globalThis.told = [
        \\  row('all', () => around(from)),
        \\  row('down, past the one that touches', () => named(from.spatialNavigationSearch('down', { candidates: [near_beside, left_lower] }))),
        \\  row('right', () => named(from.spatialNavigationSearch('right', { candidates: [near_beside, near_above_the_line] }))),
        \\];
        \\document.body.textContent = '';
        \\// Two in one place, as far as each other: the one that is seen.
        \\at('below', 0, 0); at('under', 0, 100); at('over', 0, 100);
        \\told.push(row('the upper one', () => named(below.spatialNavigationSearch('down'))));
        \\under.style.zIndex = 1;
        \\told.push(row('and the other', () => named(below.spatialNavigationSearch('down'))));
    ,
        \\all: up_wide touches left_low far_in_line
        \\down, past the one that touches: near_beside
        \\right: near_above_the_line
        \\the upper one: over
        \\and the other: under
    );
}

fn insideOfIt() !void {
    try told(
        \\const box = block('box', 100, 100, 200, 200);
        \\box.tabIndex = 0;
        \\at('first', 10, 10, 40, 20, '', box); at('second', 100, 50, 40, 20, '', box); at('last', 60, 150, 40, 20, '', box);
        \\at('above', 150, 0); at('beneath', 150, 400);
        \\// Half in it, from its right side on.
        \\at('half', 280, 180, 60, 20);
        \\globalThis.told = [
        \\  row('into it', () => around(box)),
        \\  row('and out of it', () => around(first)),
        \\  row('from the last', () => around(last)),
        \\];
        \\document.body.textContent = '';
        \\// One around the other in the same place: in, and not out again.
        \\const outer = block('outer', 0, 0, 40, 20); outer.tabIndex = 0;
        \\at('inner', 0, 0, 40, 20, '', outer); at('next', 0, 50);
        \\told.push(row('to the one in it', () => named(outer.spatialNavigationSearch('down'))), row('and on', () => named(inner.spatialNavigationSearch('down'))));
    ,
        \\into it: last first second first
        \\and out of it: above last null second
        \\from the last: second beneath first half
        \\to the one in it: inner
        \\and on: next
    );
}

fn scrolled() !void {
    try told(
        \\at('above', 0, 0);
        \\const box = block('box', 0, 100, 300, 100, 'overflow: auto');
        \\at('one', 0, 0, 40, 20, '', box); at('two', 0, 70, 40, 20, '', box); at('three', 0, 200, 40, 20, '', box); at('four', 0, 500, 40, 20, '', box);
        \\at('beneath', 0, 300); at('far', 0, 3000);
        \\const line = document.body.appendChild(document.createElement('div')); line.style.cssText = 'position: absolute; left: 200px; top: 0; overflow: hidden; width: 100px; height: 20px'; line.id = 'line';
        \\const word = line.appendChild(document.createElement('a')); word.id = 'word'; word.href = '#'; word.textContent = 'word';
        \\const lone = document.createElement('button'); lone.id = 'lone';
        \\globalThis.told = [
        \\  row('containers', () => names([one, box, above, word, document.body, document.documentElement, lone].map((e) => e.getSpatialNavigationContainer()))),
        \\  row('in the box', () => names(box.focusableAreas())),
        \\  row('visible', () => names(box.focusableAreas({ mode: 'visible' }))),
        \\  row('all', () => names(box.focusableAreas({ mode: 'all' }))),
        \\  row('in the page', () => names(document.body.focusableAreas())),
        \\  row('of the page', () => names(document.documentElement.focusableAreas({ mode: 'all' }))),
        \\  row('in a button', () => names(one.focusableAreas())),
        \\  row('from the first', () => around(one)),
        \\  row('from the second', () => around(two)),
        \\  row('from the second, in the page', () => around(two, { container: document })),
        \\  row('from above, in the box', () => around(above, { container: box })),
        \\  row('from above, in the box around the first', () => around(above, { container: one })),
        \\  row('from above', () => around(above)),
        \\  row('one that is not in it', () => around(above, { container: box, candidates: [beneath, two] })),
        \\];
        \\box.scrollTop = 150;
        \\told.push(row('scrolled', () => names(box.focusableAreas())), row('from the second there', () => around(two)));
        \\box.scrollTop = 0; box.style.scrollPaddingTop = '30px';
        \\told.push(row('under what is laid over its top', () => names(box.focusableAreas())));
    ,
        \\containers: box #document #document line #document #document #document
        \\in the box: one two
        \\visible: one two
        \\all: one two three four
        \\in the page: above box one two beneath word
        \\of the page: above box one two three four beneath far word
        \\in a button: 
        \\from the first: null two null null
        \\from the second: one null null null
        \\from the second, in the page: one beneath null word
        \\from above, in the box: null one null null
        \\from above, in the box around the first: null one null null
        \\from above: null one null word
        \\one that is not in it: null two null null
        \\scrolled: three
        \\from the second there: null three null null
        \\under what is laid over its top: two
    );
}

fn whatIsAnArea() !void {
    try told(
        \\document.body.innerHTML = '<a id=link href="#">link</a> <a id=no_link>no link</a> <input id=field> <input id=off disabled> <input id=hidden type=hidden> <button id=gone style="display: none">1</button>' +
        \\  '<button id=unseen style="visibility: hidden">1</button><p id=stop tabindex=0>1</p><p id=skipped tabindex=-1>1</p><div inert><button id=still>1</button></div>' +
        \\  '<div id=host></div><p style="width: 60px; font: 20px monospace"><a id=broken href="#">over two lines</a></p>';
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<button id=inside>1</button><div id=scroller style="overflow: auto; height: 20px"><slot></slot></div>';
        \\host.innerHTML = '<button id=slotted>1</button>';
        \\const inside = host.shadowRoot.getElementById('inside');
        \\globalThis.told = [
        \\  row('of the page', () => names(document.body.focusableAreas())),
        \\  row('all of the page', () => names(document.body.focusableAreas({ mode: 'all' }))),
        \\  row('a new list each time', () => document.body.focusableAreas() === document.body.focusableAreas()),
        \\  row('of the shadow tree', () => names([inside, slotted].map((e) => e.getSpatialNavigationContainer()))),
        \\  row('lengths', () => [Element.prototype.focusableAreas.length, Element.prototype.spatialNavigationSearch.length, Element.prototype.getSpatialNavigationContainer.length]),
        \\  row('no such mode', () => document.body.focusableAreas({ mode: 'some' })),
        \\];
    ,
        \\of the page: link field stop slotted broken
        \\all of the page: link field stop slotted broken
        \\a new list each time: false
        \\of the shadow tree: #document #document
        \\lengths: 0,1,0
        \\no such mode: TypeError: Failed to execute 'focusableAreas' on 'Element': Failed to read the 'mode' property from 'FocusableAreasOption': The provided value 'some' is not a valid enum value of type FocusableAreaSearchMode.
    );
}

test "parse2_spatial_navigation: what is next to an element of a grid in each direction (GitHub #223)" {
    try helpers.onFreshThread(aroundAGrid);
}

test "parse2_spatial_navigation: the nearest, with what is beside the line farther than it is, and of two in one place the upper (GitHub #223)" {
    try helpers.onFreshThread(asFarAsItIs);
}

test "parse2_spatial_navigation: from an element into what is in it, and out again (GitHub #223)" {
    try helpers.onFreshThread(insideOfIt);
}

test "parse2_spatial_navigation: a search stays in its scroll container, and sees what that shows (GitHub #223)" {
    try helpers.onFreshThread(scrolled);
}

test "parse2_spatial_navigation: which elements are areas to go to (GitHub #223)" {
    try helpers.onFreshThread(whatIsAnArea);
}
