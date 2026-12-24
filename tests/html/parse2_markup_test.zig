//! What innerHTML, outerHTML and getHTML() write (HTML 13.3), beside the same algorithm written in script over the DOM's own
//! members: each kind of node, each place that a character to escape can have in a block of text, trees made at random, template
//! contents and shadow roots. And that a read of it copies no name and no text on the way (GitHub #1074).
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// The fragment serialization algorithm, by the members of the nodes: `write(node)` and `inside(node)`. `made` is what a node was
/// made with that no member says: the is value of an element, a closed shadow root.
const in_script =
    \\const HTML = 'http://www.w3.org/1999/xhtml', SVG = 'http://www.w3.org/2000/svg', MATH = 'http://www.w3.org/1998/Math/MathML';
    \\const XLINK = 'http://www.w3.org/1999/xlink', XML = 'http://www.w3.org/XML/1998/namespace', XMLNS = 'http://www.w3.org/2000/xmlns/';
    \\const made = new WeakMap(), of = node => made.get(node) || {};
    \\const empty = new Set('area base basefont bgsound br col embed frame hr img input keygen link meta param source track wbr'.split(' '));
    \\const raw = new Set('style script xmp iframe noembed noframes plaintext'.split(' '));
    \\const escaped = (text, attribute) => {
    \\  text = text.replace(/&/g, '&amp;').replace(/\u00a0/g, '&nbsp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    \\  return attribute ? text.replace(/"/g, '&quot;') : text;
    \\};
    \\const attributeName = a => {
    \\  switch (a.namespaceURI) {
    \\    case null: return a.localName;
    \\    case XML: return 'xml:' + a.localName;
    \\    case XMLNS: return a.localName === 'xmlns' ? 'xmlns' : 'xmlns:' + a.localName;
    \\    case XLINK: return 'xlink:' + a.localName;
    \\    default: return a.name;
    \\  }
    \\};
    \\const isRaw = node => {
    \\  const parent = node.parentNode;
    \\  if (!parent || parent.nodeType !== 1 || parent.namespaceURI !== HTML) return false;
    \\  return raw.has(parent.localName) || parent.localName === 'noscript' && node.ownerDocument.defaultView !== null;
    \\};
    \\const write = (node, shadows) => {
    \\  switch (node.nodeType) {
    \\    case 1: {
    \\      const tag = [HTML, SVG, MATH].includes(node.namespaceURI) ? node.localName : node.tagName;
    \\      let out = '<' + tag;
    \\      if (of(node).is && !node.hasAttribute('is')) out += ' is="' + escaped(of(node).is, true) + '"';
    \\      for (const a of node.attributes) out += ' ' + attributeName(a) + '="' + escaped(a.value, true) + '"';
    \\      out += '>';
    \\      return node.namespaceURI === HTML && empty.has(node.localName) ? out : out + inside(node, shadows) + '</' + tag + '>';
    \\    }
    \\    case 3: case 4: return isRaw(node) ? node.data : escaped(node.data);
    \\    case 7: return '<?' + node.target + ' ' + node.data + '?>';
    \\    case 8: return '<!--' + node.data + '-->';
    \\    case 10: return '<!DOCTYPE ' + node.name + '>';
    \\  }
    \\};
    \\const inside = (node, shadows) => {
    \\  let out = '';
    \\  if (node.nodeType === 1 && node.namespaceURI === HTML && empty.has(node.localName)) return out;
    \\  const shadow = shadows && (node.shadowRoot || of(node).shadow);
    \\  if (shadow && shadow.serializable) {
    \\    out += '<template shadowrootmode="' + shadow.mode + '"' + (shadow.delegatesFocus ? ' shadowrootdelegatesfocus=""' : '') + ' shadowrootserializable=""' +
    \\      (shadow.slotAssignment === 'manual' ? ' shadowrootslotassignment="manual"' : '') + (shadow.clonable ? ' shadowrootclonable=""' : '') + '>' + inside(shadow, shadows) + '</template>';
    \\  }
    \\  const from = node instanceof HTMLTemplateElement ? node.content : node;
    \\  for (let child = from.firstChild; child; child = child.nextSibling) out += write(child, shadows);
    \\  return out;
    \\};
    \\/// '' for the same, else where they part.
    \\const parts = (what, got, want) => {
    \\  if (got === want) return '';
    \\  let at = 0;
    \\  while (got[at] === want[at]) at++;
    \\  return what + ' at ' + at + ' of ' + want.length + ': ' + JSON.stringify(got.slice(Math.max(0, at - 30), at + 30)) + ' is not ' + JSON.stringify(want.slice(Math.max(0, at - 30), at + 30)) + '\n';
    \\};
    \\const check = (what, node) => parts(what + ' innerHTML', node.innerHTML, inside(node)) + parts(what + ' outerHTML', node.outerHTML, write(node)) +
    \\  parts(what + ' getHTML', node.getHTML({ serializableShadowRoots: true }), inside(node, true)) + parts(what + ' getHTML alone', node.getHTML(), inside(node));
    \\
;

fn expectSame(comptime source: []const u8) !void {
    const Run = struct {
        fn run() !void {
            const page = try Page.open();
            defer page.close();
            const said = try page.evaluate("(() => {" ++ in_script ++ source ++ "})()");
            defer testing.allocator.free(said);
            try testing.expectEqualStrings("", said);
        }
    };
    try helpers.onFreshThread(Run.run);
}

test "parse2 markup: a character to escape at each place of a text and of a value" {
    // A block of text is looked at whole, and a short one by its two ends: each length up to three blocks, each place in it.
    try expectSame(
        \\const box = document.createElement('div'), filler = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMN';
        \\const add = text => { const one = document.createElement('i'); one.setAttribute('t', text); one.append(text); box.append(one); };
        \\for (let length = 0; length <= 50; length++) {
        \\  add(filler.slice(0, length));
        \\  for (let at = 0; at < length; at += length < 20 ? 1 : 3)
        \\    for (const special of ['&', '<', '>', '"', '\u00a0', '\u00a9'])
        \\      add(filler.slice(0, at) + special + filler.slice(at + 1, length));
        \\}
        \\for (const special of ['&', '<', '>', '"', '\u00a0', '\u00a9', '\u00c2', '\u0420', '\u6f22', '\ud83d\ude00', '\ud800'])
        \\  for (let count = 1; count <= 40; count++) add(special.repeat(count)), add('x' + special.repeat(count) + 'y');
        \\return check('blocks', box);
    );
}

test "parse2 markup: every kind of node, and every kind of name" {
    try expectSame(
        \\let said = '';
        \\const box = document.createElement('div'), xml = new DOMParser().parseFromString('<x><![CDATA[a < b & c]]></x>', 'application/xml');
        \\// Each tag of HTML's, alone, with an attribute, with a text and an element under it that only script can put there.
        \\for (const tag of [...empty, ...raw, 'noscript', 'template', 'textarea', 'title', 'pre', 'listing', 'div', 'a', 'x-y', 'details', 'select', 'option', 'math', 'svg'])
        \\  for (const space of [HTML, SVG, MATH, 'urn:x', null]) {
        \\    const one = document.createElementNS(space, tag), two = one.cloneNode();
        \\    two.setAttribute('a', '"&<>\u00a0');
        \\    two.append('t & <u>', document.createElement('b'), document.createComment(' c & < '), 'v');
        \\    const three = document.createElementNS(space, space === null ? tag : 'p:' + tag);
        \\    three.append('w & "', two.cloneNode(true));
        \\    box.append(one, two, three);
        \\    said += check(tag + ' in ' + space, two) + check('p:' + tag + ' in ' + space, three);
        \\  }
        \\// Names of attributes.
        \\const one = document.createElement('p');
        \\for (const [space, name] of [[null, 'plain'], [XML, 'xml:lang'], [XML, 'q:base'], [XMLNS, 'xmlns'], [XMLNS, 'xmlns:q'], [XLINK, 'xlink:href'], [XLINK, 'title'], ['urn:y', 'y:z'], ['urn:y', 'bare']])
        \\  one.setAttributeNS(space, name, name + ' "&"');
        \\one.id = 'i'; one.className = 'c d'; one.setAttribute('data-long-name-of-an-attribute', 'v'); one.setAttribute('empty', '');
        \\one.style.color = 'red'; one.style.setProperty('background-image', 'url("a&b")');
        \\box.append(one, document.createProcessingInstruction('t', 'd & <'), document.adoptNode(xml.documentElement.firstChild), document.createComment('--'));
        \\// A style that script wrote and nobody has read, on an element with nothing else.
        \\const styled = document.createElement('b'); styled.style.width = '1px'; box.append(styled);
        \\// The is value: an attribute of its own, unless there is one.
        \\for (const value of ['x-is', 'x-"&']) for (const has of [false, true]) {
        \\  const two = document.createElement('p', { is: value }); made.set(two, { is: value });
        \\  if (has) two.setAttribute('is', 'other'); else two.setAttributeNS('urn:y', 'y:is', 'n');
        \\  box.append(two);
        \\}
        \\const page = document.implementation.createHTMLDocument('t'), copy = document.importNode(box, true), copies = copy.querySelectorAll('p');
        \\box.querySelectorAll('p').forEach((p, i) => made.has(p) && made.set(copies[i], made.get(p)));
        \\page.body.append(copy);
        \\return said + check('box', box) + check('document element', page.documentElement);
    );
}

test "parse2 markup: trees made at random" {
    try expectSame(
        \\let seed = 1074;
        \\const pick = n => (seed = Math.imul(seed, 1103515245) + 12345 & 0x7fffffff) % n, one = list => list[pick(list.length)];
        \\const bits = ['', 'a', ' ', '\n', '&', '<', '>', '"', "'", '\u00a0', '\u00e9', '\u00ab', '\u6f22', '\ud83d\ude00', '\ud800', '-->', '</b>', 'plain words of a page, ', 'eightlet', 'sixteen letters!'];
        \\const text = () => { let out = ''; for (let i = pick(6); i > 0; i--) out += one(bits); return out; };
        \\const tags = ['div', 'span', 'p', 'a', 'li', 'b', 'i', 'td', 'br', 'img', 'input', 'style', 'script', 'textarea', 'noscript', 'template', 'x-element', 'button', 'section'];
        \\const grow = (parent, depth) => {
        \\  for (let i = pick(6); i > 0; i--) {
        \\    const kind = pick(10);
        \\    if (kind < 3) { parent.append(text()); continue; }
        \\    if (kind === 3) { parent.append(document.createComment(text())); continue; }
        \\    const child = kind === 4 ? document.createElementNS(one([SVG, MATH, 'urn:z']), one(['g', 'q:path', 'title'])) : document.createElement(one(tags));
        \\    for (let j = pick(4); j > 0; j--) child.setAttribute(one(['id', 'class', 'data-n', 'href', 'title', 'a-rather-long-attribute-name']), text());
        \\    if (kind === 5 && ['div', 'span', 'p', 'section', 'x-element'].includes(child.localName) && child.namespaceURI === HTML) {
        \\      const shadow = child.attachShadow({ mode: one(['open', 'closed']), serializable: pick(3) > 0, delegatesFocus: pick(2) > 0, clonable: pick(2) > 0, slotAssignment: one(['named', 'manual']) });
        \\      made.set(child, { shadow });
        \\      if (depth > 0) grow(shadow, depth - 1);
        \\    }
        \\    if (depth > 0) grow(child instanceof HTMLTemplateElement ? child.content : child, depth - 1);
        \\    parent.append(child);
        \\  }
        \\};
        \\let said = '', length = 0;
        \\for (let tree = 0; tree < 40 && said === ''; tree++) {
        \\  const box = document.createElement('div');
        \\  while (!box.firstChild) grow(box, 5);
        \\  if (tree % 2) document.body.append(box);
        \\  said += check('tree ' + tree, box);
        \\  length += box.innerHTML.length;
        \\}
        \\return said || (length > 20000 ? '' : 'the trees are too small: ' + length);
    );
}

test "parse2 markup: a read copies no name and no text on the way to its answer" {
    interfaces.process_hooks.startHooksForTest();
    var counting = testing.FailingAllocator.init(testing.allocator, .{});
    runtime.initializeRuntime(counting.allocator());
    defer runtime.deinitializeRuntime();
    var context = try runtime.ContextData.init(counting.allocator(), .{});
    defer context.deinit();
    const document = try interfaces.Document.call_constructor(&context);
    defer interfaces.Document.deinit(document);
    try dom.document_internals.setDocumentType(document, .html);
    const make = struct {
        fn make(of: *runtime.Instance, tag: []const u8) !*runtime.Instance {
            return interfaces.Document.call_createElementNS(of, runtime.DOMString.initInterned("http://www.w3.org/1999/xhtml"), runtime.DOMString.initInterned(tag), .{ .was_passed = false, .value = undefined });
        }
    }.make;
    const list = try make(document, "ul");
    defer interfaces.HTMLUListElement.deinit(list);
    const items = 200;
    for (0..items) |_| {
        const item = try make(document, "li");
        try interfaces.Element.call_setAttribute(item, runtime.DOMString.initInterned("class"), .{ .domstring = runtime.DOMString.initInterned("row of a list") });
        _ = try interfaces.Node.call_appendChild(item, try interfaces.Document.call_createTextNode(document, runtime.DOMString.initInterned("words & more of an item")));
        _ = try interfaces.Node.call_appendChild(list, item);
    }
    const before = counting.allocations;
    var markup = try interfaces.Element.get_innerHTML(list);
    defer markup.deinit(counting.allocator());
    const one = "<li class=\"row of a list\">words &amp; more of an item</li>";
    try testing.expectEqual(items * one.len, markup.asSlice().len);
    for (0..items) |at| try testing.expectEqualStrings(one, markup.asSlice()[at * one.len ..][0..one.len]);
    // The buffer that grows as the text does, and the answer.
    const made = counting.allocations - before;
    std.debug.print("{d} allocations for the markup of {d} elements\n", .{ made, items });
    try testing.expect(made <= 12);
}
