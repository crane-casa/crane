//! Lane bind621 (GitHub #926): `document.createElementNS(namespace, name)` for a name that HTML, SVG or MathML defines is answered from the
//! call's own words, and the element is made as the document's last one of the name was (engines/v8 direct_members.zig `tryAnswerMade`,
//! dom.prepared_elements), as `createElement(name)` is since #650. A chart makes thousands of SVG elements, a formula dozens of MathML's,
//! and some frameworks make every element so: 7,602 instructions of `createElementNS(svg, 'path')`, where Chrome 160 takes 732.
//!
//! - it engages from the second element of a name on, with the options left out or undefined;
//! - it does not where anything more is asked: a prefix, a name of script's own, one that is not valid, options, a value to convert;
//! - what it makes is what "create an element" makes, in every kind of document, and a whole element whatever is done to it next;
//! - an element that is dropped goes with all it had, and the next one in its storage is a new one.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const core = @import("html_core");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const tables = core.tag_name_intern;

/// The namespaces, and what a script asks an element to be told what it is.
const setup =
    \\globalThis.HTML = 'http://www.w3.org/1999/xhtml'; globalThis.SVG = 'http://www.w3.org/2000/svg'; globalThis.MATHML = 'http://www.w3.org/1998/Math/MathML';
    \\globalThis.kind = (e) => Object.prototype.toString.call(e).slice(8, -1);
    \\globalThis.facts = (e) => [kind(e), e.namespaceURI, e.prefix, e.localName, e.tagName, e.nodeName, e.nodeType, e.ownerDocument === e.getRootNode().ownerDocument, e.isConnected, e.parentNode, e.childNodes.length,
    \\  e.attributes.length, e.shadowRoot, e.customElementRegistry === e.ownerDocument.customElementRegistry, e.matches(':defined'), e.getRootNode() === e, new XMLSerializer().serializeToString(e), Object.keys(e).length].join('|');
    \\globalThis.nameOf = (f) => { try { f(); return 'nothing'; } catch (e) { return e.name; } };
    \\'ok'
;

/// Names whose elements are their State alone.
const plain = [_][2][]const u8{
    .{ "SVG", "svg" },     .{ "SVG", "g" },        .{ "SVG", "path" },    .{ "SVG", "rect" },  .{ "SVG", "circle" },         .{ "SVG", "line" },
    .{ "SVG", "text" },    .{ "SVG", "tspan" },    .{ "SVG", "defs" },    .{ "SVG", "title" }, .{ "SVG", "linearGradient" }, .{ "SVG", "stop" },
    .{ "SVG", "a" },       .{ "SVG", "clipPath" }, .{ "SVG", "glyph" },   .{ "HTML", "div" },  .{ "HTML", "a" },             .{ "HTML", "button" },
    .{ "MATHML", "math" }, .{ "MATHML", "mi" },    .{ "MATHML", "mrow" },
};

/// Of a hundred calls: a collection or the report of the DOM's bytes may be owed at one, which the generic callback pays.
const nearly_all = 95;

test "from its second time on, an element of a namespace and a name is made with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    inline for (plain) |name| {
        // The options are left out, or passed as undefined, as Preact passes them.
        inline for (.{ "", ", undefined" }) |options| {
            const call = "doc.createElementNS(" ++ name[0] ++ ", '" ++ name[1] ++ "'" ++ options ++ ")";
            try fixture.expectOk(call ++ "; 'ok'");
            const direct = try fixture.counter("direct_member_calls");
            const entries = try fixture.bindingEntries();
            try fixture.expectOk(comptime loopOf("if (" ++ call ++ ") k++;"));
            errdefer std.debug.print("{s}\n", .{call});
            try testing.expect(try fixture.counter("direct_member_calls") - direct >= nearly_all);
            try testing.expect(try fixture.bindingEntries() - entries <= 100 - nearly_all);
        }
    }
}

test "every name's elements are what its first one is" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    const names = comptime blk: {
        @setEvalBranchQuota(100_000);
        var text: []const u8 = "";
        for (.{ .{ "HTML", &tables.html_tag_names }, .{ "SVG", &tables.svg_tag_names }, .{ "MATHML", &tables.mathml_tag_names } }) |table| {
            text = text ++ table[0] ++ ": '";
            for (table[1]) |name| text = text ++ name ++ " ";
            text = text ++ "', ";
        }
        break :blk text;
    };
    try fixture.expectOk("globalThis.names = { " ++ names ++ "}; 'ok'");
    try fixture.expectOk(
        \\globalThis.checked = 0;
        \\globalThis.compare = (d) => { const bad = [];
        \\  for (const [space, list] of Object.entries(names)) for (const name of list.trim().split(' ')) {
        \\    // With options the call is the steps'.
        \\    const want = facts(d.createElementNS(globalThis[space], name, {})), made = [0, 1, 2].map(() => d.createElementNS(globalThis[space], name));
        \\    if (new Set(made).size !== 3) bad.push(space + ' ' + name + ' is one object');
        \\    made[1].setAttribute('id', 'x'); made[1].append('text'); made[1].expando = 1;
        \\    for (const e of [made[0], made[2], d.createElementNS(globalThis[space], name)]) if (facts(e) !== want || e.ownerDocument !== d) bad.push(space + ' ' + name + ': ' + facts(e) + ' and not ' + want);
        \\    checked++;
        \\  } return bad.length ? bad.slice(0, 5).join('\n') : 'ok'; };
        \\globalThis.xml = new DOMParser().parseFromString('<r/>', 'application/xml'); globalThis.xhtml = document.implementation.createDocument(HTML, 'html');
        \\globalThis.inert = document.implementation.createHTMLDocument(''); globalThis.other = document.body.appendChild(document.createElement('iframe')).contentDocument; 'ok'
    );
    inline for (.{ "document", "inert", "xml", "xhtml", "other" }) |document| try fixture.expectOk("compare(" ++ document ++ ")");
    // An element that HTML's names name in another document is createElement's there only where that document has their namespace.
    try fixture.expectOk("[document, inert, xhtml].every((d) => d.createElement('div').namespaceURI === HTML) && xml.createElement('div').namespaceURI === null && facts(xml.createElement('div')) === facts(xml.createElementNS(null, 'div')) ? 'ok' : facts(xml.createElement('div'))");
    const each = comptime tables.html_tag_names.len + tables.svg_tag_names.len + tables.mathml_tag_names.len;
    try fixture.expectOk(std.fmt.comptimePrint("checked === 5 * {d} ? 'ok' : 'checked ' + checked", .{each}));
}

test "a call that asks for anything more than a name of its namespace is answered as before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    // Each twice: what the first one made is no pattern for the second.
    for (0..2) |_| try fixture.expectOk(
        \\globalThis.bad = []; globalThis.is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\const parts = (e) => [kind(e), e.namespaceURI, e.prefix, e.localName].join('|'), make = (...given) => parts(doc.createElementNS(...given));
        \\is('a prefix', make(SVG, 'svg:path'), 'SVGPathElement|' + SVG + '|svg|path'); is('its tag', doc.createElementNS(SVG, 'svg:path').tagName, 'svg:path');
        \\is('a name to no lower case', make(SVG, 'PATH'), 'SVGElement|' + SVG + '||PATH'); is('of HTML', make(HTML, 'DIV'), 'HTMLUnknownElement|' + HTML + '||DIV');
        \\is('a name of another namespace', make(SVG, 'div'), 'SVGElement|' + SVG + '||div'); is('of MathML', make(MATHML, 'path'), 'MathMLElement|' + MATHML + '||path');
        \\is('a namespace of nobody', make('urn:x', 'path'), 'Element|urn:x||path'); is('none', make(null, 'path'), 'Element|||path'); is('no text', make('', 'path'), 'Element|||path');
        \\is('undefined', make(undefined, 'path'), 'Element|||path'); is('one more letter', make(SVG + '/', 'path'), 'Element|' + SVG + '/||path');
        \\is('an object', make({ toString: () => SVG }, { toString: () => 'path' }), 'SVGPathElement|' + SVG + '||path'); is('a String object', make(new String(SVG), new String('g')), 'SVGGElement|' + SVG + '||g');
        \\is('a cut string', make((SVG + '!').slice(0, -1), 'xpath'.slice(1)), 'SVGPathElement|' + SVG + '||path'); is('a joined one', make('http://www.w3.org/' + ['2000', 'svg'].join('/'), ['cir', 'cle'].join('')), 'SVGCircleElement|' + SVG + '||circle');
        \\is('options', make(SVG, 'path', {}), 'SVGPathElement|' + SVG + '||path'); is('null', make(SVG, 'path', null), 'SVGPathElement|' + SVG + '||path'); is('a string', make(HTML, 'div', 'x'), 'HTMLDivElement|' + HTML + '||div');
        \\for (const name of ['', ' ', 'a b', '1', 1, 0, null, undefined, {}, ':a', 'a:', 'a>b']) is(JSON.stringify(name), nameOf(() => doc.createElementNS(SVG, name)), [1, 0, '', ' ', 'a b', '1', ':a', 'a:', 'a>b'].includes(name) || (typeof name === 'object' && name) ? 'InvalidCharacterError' : 'nothing');
        \\is('a prefix of no namespace', nameOf(() => doc.createElementNS(null, 'x:path')), 'NamespaceError'); is('a symbol', nameOf(() => doc.createElementNS(SVG, Symbol())), 'TypeError'); is('one argument', nameOf(() => doc.createElementNS(SVG)), 'TypeError');
        \\bad.length ? bad.join('\n') : 'ok'
    );
}

test "a number is the name of no element, whatever was made before it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk("nameOf(() => doc.createElement(0)) === 'InvalidCharacterError' && nameOf(() => doc.createElementNS(0, 0)) === 'InvalidCharacterError' ? 'ok' : 'made one'");
    try fixture.expectOk("doc.createElement('a'); doc.createElement('a'); doc.createElementNS(SVG, 'a'); doc.createElementNS(SVG, 'a'); 'ok'");
    try fixture.collect();
    try fixture.expectOk("nameOf(() => doc.createElement(0)) === 'InvalidCharacterError' && nameOf(() => doc.createElementNS(0, 0)) === 'InvalidCharacterError' && nameOf(() => doc.createElementNS(SVG, 0)) === 'InvalidCharacterError' ? 'ok' : 'made one'");
}

test "a custom element of HTML's namespace, and one built in, is what its definition makes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\customElements.define('x-one', class extends HTMLElement {}); customElements.define('x-div', class XDiv extends HTMLDivElement {}, { extends: 'div' });
        \\for (let i = 0; i < 3; i++) doc.createElementNS(HTML, 'div');
        \\const one = doc.createElementNS(HTML, 'x-one'), built = doc.createElementNS(HTML, 'div', { is: 'x-div' }), foreign = doc.createElementNS(SVG, 'x-one');
        \\one.constructor.name !== HTMLElement.name && built.constructor.name === 'XDiv' && doc.createElementNS(HTML, 'div').constructor === HTMLDivElement && kind(foreign) === 'SVGElement' ? 'ok' : [one.constructor.name, built.constructor.name, kind(foreign)].join()
    );
}

test "an element that is dropped goes with all it had, and the next one is new" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\const names = ['svg', 'g', 'path', 'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon', 'text', 'tspan', 'textPath', 'defs', 'symbol', 'marker', 'clipPath', 'mask', 'pattern', 'linearGradient', 'radialGradient', 'stop', 'filter', 'feFlood', 'feGaussianBlur',
        \\  'metadata', 'desc', 'title', 'view', 'switch', 'foreignObject', 'a', 'feOffset', 'feMerge', 'feMergeNode', 'feFuncR'];
        \\const every = (e) => { let k = 0; for (let at = Object.getPrototypeOf(e); at; at = Object.getPrototypeOf(at)) for (const name of Object.getOwnPropertyNames(at)) { try { if (e[name] !== undefined) k++; } catch {} } return k; };
        \\globalThis.use = () => { let k = 0; for (const name of names) {
        \\  doc.createElementNS(SVG, name);                                          // nothing was done to it
        \\  k += every(doc.createElementNS(SVG, name));                              // every attribute of it was read
        \\  const e = doc.createElementNS(SVG, name); e.id = 'x'; e.className.baseVal = 'a b'; e.style.color = 'red'; e.dataset.a = 'b'; e.tabIndex = 1; e.addEventListener('click', () => e); e.onclick = () => e;
        \\  if (e.transform) e.transform.baseVal.appendItem(doc.createElementNS(SVG, 'svg').createSVGTransform()); if (e.points) e.setAttribute('points', '0,0 1,1');
        \\  if (e.viewBox) { e.setAttribute('viewBox', '0 0 1 1'); k += e.viewBox.baseVal.width; } if (name === 'svg') { e.currentScale = 2; e.setCurrentTime(1); }
        \\  const parent = doc.createElementNS(SVG, 'g'); parent.append(e, 'text', doc.createElementNS(SVG, name)); if (name === 'path') doc.body.append(parent); parent.remove();
        \\} return k; }; use() > 1000 ? 'ok' : 'read nothing'
    );
    for (0..3) |_| {
        try fixture.collect();
        try fixture.expectOk("use() > 1000 ? 'ok' : 'read nothing'");
        try fixture.collect();
        // What was theirs is nobody's: each made now, some of them where one of those was, has nothing.
        try fixture.expectOk("const e = Array.from({ length: 300 }, () => doc.createElementNS(SVG, 'path')), first = facts(e[0]); e.every((one) => facts(one) === first && one.onclick === null && one.style.length === 0 && one.className.baseVal === '' && one.transform.baseVal.length === 0) && e[0].attributes.length === 0 ? 'ok' : 'one had something'");
    }
}
