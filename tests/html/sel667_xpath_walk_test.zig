//! XPath over the tree's own nodes (GitHub #883): each step of a path is one walk that keeps what passes, asks an element's attribute of the
//! element, and ends where nothing more is asked for.
//!
//! What six thousand expressions give is what the evaluation gave that listed each axis first and asked every node through its interface.
//! Those answers are Chrome 160's too, but for the doctype, which its node() takes and XPath's data model has not (section 5), for an absolute
//! path from an attribute, which WPT (absolute-location-path-attribute-context.html) has begin at the document, and for numbers, which it writes with six digits.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const Fixture = @import("bind621_page.zig").Fixture;

const answers =
    \\globalThis.doc = document.implementation.createHTMLDocument('answers');
    \\globalThis.host = doc.body.appendChild(doc.createElement('section'));
    \\host.id = 's';
    \\host.innerHTML = '<div id=d1 title=x><p id=p1>one<b>two</b></p><p class=c>three</p>four<!--note--><p id=p3 lang=en-GB><i id=i1>fi<u>ve</u></i></p></div>' +
    \\  '<ul id=u><li>1</li><li class=k>2<ul id=u2><li>2.1</li><li id=l22 class="k m">2.2</li></ul></li><li title=x>3</li></ul>' +
    \\  '<svg id=v viewBox="0 0 1 1"><a id=va href=q><title>t</title></a></svg><p>  spaced   out </p><p id=p1>again</p>';
    \\// A node's name and place, short: the place of the element among all, and what of it.
    \\globalThis.told = (node) => {
    \\  if (node.nodeType === 2) return told(node.ownerElement) + '@' + node.name;
    \\  if (node.nodeType === 9) return '/';
    \\  const parent = node.parentNode;
    \\  if (!parent) return 'top';
    \\  return (parent.nodeType === 9 ? '' : told(parent) + '.') + [...parent.childNodes].indexOf(node);
    \\};
    \\// What `expression` gives at `context`: a value, or the nodes in document order.
    \\globalThis.given = (expression, context, resolver = null) => {
    \\  const evaluate = (text, type) => (context.ownerDocument || context).evaluate(text, context, resolver, type, null);
    \\  try {
    \\    const r = evaluate(expression, 0);
    \\    if (r.resultType === 1) return 'n' + r.numberValue;
    \\    if (r.resultType === 2) return 's' + JSON.stringify(r.stringValue);
    \\    if (r.resultType === 3) return 'b' + r.booleanValue;
    \\    const all = evaluate(expression, 7), nodes = [];
    \\    for (let i = 0; i < all.snapshotLength; i++) nodes.push(all.snapshotItem(i));
    \\    // The one that is asked for alone, and whether there is one.
    \\    const one = evaluate(expression, 9).singleNodeValue, any = evaluate(expression, 3).booleanValue;
    \\    if (one !== (nodes[0] || null) || any !== nodes.length > 0) return 'the first alone is ' + (one && told(one)) + ', and there is one: ' + any;
    \\    if (evaluate('count(' + expression + ')', 1).numberValue !== nodes.length) return 'the count is another';
    \\    return nodes.map(told).join(' ');
    \\  } catch (error) { return error.name; }
    \\};
    \\const axes = ['self', 'child', 'parent', 'descendant', 'descendant-or-self', 'ancestor', 'ancestor-or-self', 'following-sibling', 'preceding-sibling', 'following', 'preceding', 'attribute'];
    \\const tests = ['node()', '*', 'text()', 'comment()', 'p', 'LI', 'id'];
    \\const predicates = ['', '[1]', '[2]', '[last()]', '[last() - 1]', '[position() > 1]', '[position() mod 2 = 1][2]', '[@class]', '[@class][1]', '[1][@class]', '[@class][last()]', '[last()][@id]', '[@class = "k"]', '[@id = "p1"]', '[@id = "p1"][2]',
    \\  '["l22" = @id][1]', '[. = "2.2"]', '[text() = "2"]', '[contains(., "o")]', '[2][1]', '[1.5]', '[0]', '[string-length(.) = 1]', '[string-length(.)]', '[*]', '[not(@*)]', '[1][1][1]', '[position() = last()]', '[count(*) > 1][1]'];
    \\globalThis.families = {
    \\  // Each axis with each test from nodes of every kind.
    \\  axes: () => axes.flatMap((axis) => tests.flatMap((test) => ['/', '//li/', '//p/', '//*[@id="i1"]/', '//@id/', '//text()/', '//ul/li[2]/', '//comment()/', 'id("va d1")/'].map((from) => from + axis + '::' + test))),
    \\  // Each predicate on steps of each shape.
    \\  predicates: () => predicates.flatMap((predicate) => ['//li', '//p', '//*', '//ul//li', 'id("s")/*', 'id("l22")/ancestor::*', 'id("p3")/preceding-sibling::node()', 'id("v")/preceding::*', '//@*', '//li/@*', '//node()', '/descendant::p', '//ul/child::li'].map((path) => path + predicate)),
    \\  filters: () => predicates.slice(1).flatMap((predicate) => ['(//li)', '(//p | //li)', '(//li | //@id)', '(//ul/ancestor::* | //text())', 'id("p1 u2 l22")'].flatMap((base) => [base + predicate, base + predicate + '/..', base + predicate + '//text()'])),
    \\  values: () => ['1 + 2 * 3 - 4 div 2 mod 3', '-(-3)', '- 2 + 1', '5 mod -2', '-5 mod 2', '5 mod 0', '1 div 0', '-1 div 0', '0 div 0', '1 = 1 = 1', '1 = 1 = 2', '1 < 2 < 3', '3 > 2 > 1', '3 > 2 = true()', '2 = "2"', '"a" = "a"', '"a" != "b"', '"2" < "10"', 'true() = "x"', 'true() = 1', 'true() > false()', 'false() or 1 = 1 and "" or 0', 'not(1 and 0)',
    \\    '//li = "3"', '//li != "3"', '//li = 3', '//li > 2', '//li < 1', '//li >= 3', '3 <= //li', '2 > //li', '"3" = //li', '//li = true()', '//nope = false()', '//nope = true()', '//nope != //li', '//li = //p', '//@id = //li', '//li = //li', '//li != //li', '//p != //p', '//li < //li', '//li > //li', '//li >= //p', 'id("l22") = 2.2', 'id("l22") != id("l22")', '//li = 1 = true()', '//li = true() = 1',
    \\    'last()', 'position()', 'count(//li)', 'count(//li | //p)', 'count(//@*)', 'sum(//li)', 'sum(//ul/li[1])', 'sum(//nope)', 'number("  -12.50 ")', 'number("1e3")', 'number("")', 'number("+1")', 'number(//li)', 'number(true())', 'number(".5")', 'number("5.")', 'number("-")', 'floor(-1.5)', 'ceiling(-1.5)', 'round(-1.5)', 'round(2.5)', 'round(-0.2)', 'round("x")', 'string(1 div 3)', 'string(1000000 * 1000000)', 'string(0.0001)', 'string(-0)', 'string(1 div 0)', 'string(true())', 'string(//li)', 'string(//li[2])', 'string(//nope)', 'string(/)', 'string(//@id)', 'string(//comment())',
    \\    'concat("a", 1, true(), //li)', 'starts-with("abc", "ab")', 'starts-with("abc", "")', 'starts-with("", "a")', 'contains("abc", "bc")', 'contains("abc", "")', 'contains("", "")', 'contains("aab", "ab")', 'contains(//li[2], "2.12.2")', 'contains(id("d1"), "twothreefourfi")', 'contains(id("i1"), "five")', 'contains(id("i1"), "fivex")', 'substring-before("1999/04/01", "/")', 'substring-after("1999/04/01", "/")', 'substring-after("1999/04/01", "19")', 'substring-before("abc", "x")', 'substring-after("abc", "")', 'substring("12345", 2, 3)', 'substring("12345", 2)', 'substring("12345", 1.5, 2.6)', 'substring("12345", 0, 3)', 'substring("12345", 0 div 0, 3)', 'substring("12345", 1, 0 div 0)', 'substring("12345", -42, 1 div 0)', 'substring("12345", -1 div 0, 1 div 0)', 'substring("a\u{1F600}b", 2, 1)', 'substring("a\u{1F600}b", 4)',
    \\    'string-length("a\u{1F600}b")', 'string-length()', 'string-length(//li)', 'normalize-space("  a \t b\n\nc ")', 'normalize-space("a b")', 'normalize-space("   ")', 'normalize-space(id("s")/p[1])', 'normalize-space()', 'translate("bar", "abc", "ABC")', 'translate("--aaa--", "abc-", "ABC")', 'translate("aa", "aa", "xy")', 'boolean("")', 'boolean("false")', 'boolean(0 div 0)', 'boolean(-1)', 'boolean(//nope)', 'lang("en")',
    \\    'local-name(//li)', 'local-name(//@*)', 'name(//svg)', 'name(id("v"))', 'namespace-uri(id("v"))', 'namespace-uri(//li)', 'local-name(//comment())', 'local-name(/)', 'name()', 'name("a")', 'namespace-uri(//nope)'],
    \\  mixed: () => ['//p[lang("en")]', '//i[lang("EN-gb")]', '//b[lang("en")]', '//*[lang("en")]/text()', '//li[position() = last() - 1]', '//li[last()]/..', '//ul[li[2]/ul]', '//li[ancestor::li]', '//*[self::p or self::li][last()]', '//li[not(following-sibling::li)]', '//li[preceding-sibling::li[1][. = "1"]]', '//*[count(li) = 3]/li[count(//ul)]', '//li[count(preceding::li) = position()]', '//p/text() | //li/text() | //comment()', '//li | //li', '(//li)[last()]/preceding::li[1]', '(//li)[last()]/ancestor::*[2]', '//@title/..', '//@id[. = "u"]/parent::*/li', '//*[@title = "x"]/@id', '//*[@*[. = "x"]]', '//*[@TITLE]', '//svg', '//*[local-name() = "svg"]/*', '//title', '//*[name() = "title"]', '//*[@viewBox]', '//*[@viewbox]', '//.', '//..', './/li', '/', '/..', '/*', '/node()', '//li/../..', '//li//text()', '//ul//ul//li', '//*//*//b', 'id("u")//li[1]', 'id("u")/descendant::li[1]', 'id("nope")', 'id(//li)', 'id(//@id)', 'id("  u   s ")', 'id("p1")', '//*[@id = "p1"]', '//p[@id = "p1"]', '//li[@id = "p1"]', 'id("d1")//*[@id = "p1"]', 'id("d1")/descendant-or-self::*[@id = "d1"]', '//*[@id = "p1"]/b', '//*[@id = "p1"][last()]', '//*[@id = ""]', '//processing-instruction()', '//p[1]/following::p[1]', '//b/following::*[2]', '//u/preceding::*', '//u/preceding::text()[2]', 'descendant::li[3]', 'child::*[2]',
    \\    'count("a")', '"a"/b', '("a")[1]', '1 | 2', '//li | 1', 'count(//li, 1)', '//li[', '//li]', '//', '///li', 'foo(1)', '$v', '//li[$v]', 'x:li', '//li[x:y]', 'string(1, 2)', '//li[count(1)]', 'true() or count(1)', 'false() or count(1)', 'sum(1)', '@id', '//@id/@id', '//@id//text()', '//text()/text()', 'self::node()', 'self::text()', '//*[text()][2]', '//li[text()][2]', '//li[.//li][1]', '//li[starts-with(@class, "k")]', '//*[contains(concat(" ", normalize-space(@class), " "), " m ")]', '//*[contains(@class, "k")][2]'],
    \\};
    \\globalThis.digest = (text) => { let h = 2166136261; for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619) >>> 0; return h.toString(16); };
    \\globalThis.contexts = { document: () => doc, host: () => host, li: () => host.querySelector('li.k'), text: () => host.querySelector('b').firstChild, attribute: () => host.querySelector('#l22').getAttributeNode('class'), loose: () => { const e = doc.createElement('div'); e.innerHTML = '<ul id=u><li>x<li id=l22>y</ul><p id=p1>z'; return e; } };
    \\// An XML document, and names with prefixes.
    \\globalThis.xml = () => {
    \\  const xml = new DOMParser().parseFromString('<r xmlns:x="u"><x:a B="1">t</x:a><a b="2" x:b="3"/><?pi data?><?other?><![CDATA[c]]><h xmlns="http://www.w3.org/1999/xhtml" ID="i" id="j"><p>q</p></h></r>', 'text/xml');
    \\  const names = ['x:a', '//x:a', '//x:*', '//a', '//A', '//@b', '//@B', '//@x:b', '//@x:*', '//@*', '//x:*/@*', '//processing-instruction()', '//processing-instruction("pi")', '//processing-instruction("")', '//processing-instruction("x")', '//text()', '//comment()', '//h', '//p', '//x:h', '//H:p', '//H:P', '//H:*', '//H:h[@id = "j"]', '//H:h[@ID = "i"]', '//*[@id = "j"]', 'name(//x:a)', 'local-name(//x:a)', 'namespace-uri(//x:a)', 'name(//@x:b)', 'namespace-uri(//@x:b)', 'name(//processing-instruction())', 'string(//processing-instruction())', 'string(/)', 'id("j")/@id', '//none:a', 'x : a', '//x:a | //a', '//*[name() = "x:a"]', '//*[namespace-uri() = "u"]'];
    \\  const resolver = (prefix) => ({ x: 'u', H: 'http://www.w3.org/1999/xhtml' })[prefix] ?? null;
    \\  return names.flatMap((name) => [xml, xml.documentElement].map((context) => name + ' => ' + given(name, context, resolver)));
    \\};
    \\'ok'
;

/// Of a context and a family: how many expressions, and the digest of what they give.
const Known = struct { []const u8, []const u8, usize, []const u8 };
const known = [_]Known{
    .{ "document", "axes", 756, "e552888e" },
    .{ "document", "predicates", 377, "a435b499" },
    .{ "document", "filters", 420, "eef27df3" },
    .{ "document", "values", 138, "1b1f25fa" },
    .{ "document", "mixed", 93, "7e8223d1" },
    .{ "host", "axes", 672, "44b7d825" },
    .{ "host", "values", 138, "cda92226" },
    .{ "host", "mixed", 93, "a9ed4952" },
    .{ "li", "axes", 672, "f9eb609" },
    .{ "li", "values", 138, "a4b942ec" },
    .{ "li", "mixed", 93, "2a579ba9" },
    .{ "text", "axes", 672, "b0c9293" },
    .{ "text", "values", 138, "f7930686" },
    .{ "text", "mixed", 93, "9e6f7688" },
    .{ "attribute", "axes", 672, "49d65196" },
    .{ "attribute", "values", 138, "84f1c912" },
    .{ "attribute", "mixed", 93, "249dad42" },
    .{ "loose", "axes", 672, "3a1c232a" },
    .{ "loose", "values", 138, "51f6fdfb" },
    .{ "loose", "mixed", 93, "7ac5cf2c" },
};

/// `told`, a list of answers in the page, has so many and this digest.
fn expectDigest(fixture: *Fixture, count: usize, digest: []const u8) !void {
    var buffer: [256]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&buffer, "answered.length !== {d} ? 'there are ' + answered.length : digest(answered.join('\\n')) === '{s}' ? 'ok' : 'the digest is ' + digest(answered.join('\\n'))", .{ count, digest }));
}

test "every axis, test and predicate gives the nodes the standard and the browsers give, all of them, the first alone, and whether there is one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(answers);
    for (known) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0], row[1] });
        var buffer: [512]u8 = undefined;
        // From the document, whole paths; from other nodes, each axis with the first eight predicates.
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\{{ const context = contexts.{s}(); globalThis.answered = ('{s}' === 'axes' && '{s}' !== 'document' ? axes.flatMap((a) => tests.flatMap((t) => predicates.slice(0, 8).map((p) => a + '::' + t + p))) : families.{s}()).map((e) => JSON.stringify(e) + ' => ' + given(e, context)); 'ok' }}
        , .{ row[0], row[1], row[0], row[1] }));
        try expectDigest(&fixture, row[2], row[3]);
    }
    // An XML document: names as they are written, prefixes, processing instructions, CDATA.
    try fixture.expectOk("globalThis.answered = xml(); 'ok'");
    try expectDigest(&fixture, 80, "4c225bc9");
}

/// How many nodes the axes of what `source` evaluates come to.
fn nodesVisited(fixture: *Fixture, source: []const u8) !u64 {
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    try fixture.expectOk(source);
    return made.xpath_nodes;
}

test "a step is one walk of the page, and ends where nothing more is asked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\document.body.innerHTML = '<p id=first></p>' + ('<ul>' + '<li class=a>x</li>'.repeat(10) + '</ul>').repeat(100) + '<p id=wanted></p>';
        \\globalThis.nodes = [...document.querySelectorAll('*')].reduce((n, e) => n + e.childNodes.length, 0);
        \\globalThis.of = (type, expression, right) => { const r = document.evaluate(expression, document, null, type, null); return right(r) ? 'ok' : 'not so'; };
        \\nodes > 2100 && nodes < 2120 ? 'ok' : String(nodes)
    );
    // Two hundred uls and ps, a thousand lis, a thousand texts, and ten nodes around them.
    const elements = 1_110;
    const nodes = 2_120;
    for ([_]struct { []const u8, u64 }{
        .{ "of(9, '//li', (r) => r.singleNodeValue === document.querySelector('li'))", 10 },
        .{ "of(3, '//li', (r) => r.booleanValue)", 10 },
        .{ "of(3, 'not(//li)', (r) => !r.booleanValue)", 10 },
        .{ "of(9, '(//li)[3]', (r) => r.singleNodeValue === document.querySelectorAll('li')[2])", 20 },
        .{ "of(9, '//li[@class = \"b\"]', (r) => r.singleNodeValue === null)", elements },
        .{ "of(7, '//li[@class = \"a\"]', (r) => r.snapshotLength === 1000)", elements },
        // Each ul to its first li.
        .{ "of(7, '//ul[li]', (r) => r.snapshotLength === 100)", elements + 100 },
        .{ "of(7, '//li[2]', (r) => r.snapshotLength === 100 && r.snapshotItem(99) === document.querySelector('ul:last-of-type > li:nth-child(2)'))", nodes },
        // Each li to the next one.
        .{ "of(7, '//li[last()]', (r) => r.snapshotLength === 100 && r.snapshotItem(0) === document.querySelector('li:last-child'))", nodes + 1000 },
        .{ "of(9, '//*[@id = \"wanted\"]', (r) => r.singleNodeValue === document.getElementById('wanted'))", 2 },
        // Nobody has the ID, and no node is asked.
        .{ "of(9, '//p[@id = \"nobody\"]', (r) => r.singleNodeValue === null)", 0 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const visited = try nodesVisited(&fixture, case[0]);
        errdefer std.debug.print("{d} nodes, not {d}\n", .{ visited, case[1] });
        try testing.expect(visited <= case[1] and (visited > 0 or case[1] == 0));
    }
}

test "an attribute that a predicate asks for is its element's own: no Attr is made of it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\document.body.innerHTML = '<p class=a title=t></p>'.repeat(50) + '<p id=last class=b></p>';
        \\globalThis.found = document.evaluate('//p[@class = "a"][@title][contains(@class, "a")][string-length(@title) = 1][not(@id)]', document, null, 7, null).snapshotLength;
        \\globalThis.classes = document.evaluate('count(//p/@class)', document, null, 1, null).numberValue;
        \\globalThis.one = document.evaluate('//p[@class = "b"]/@class', document, null, 9, null).singleNodeValue;
        \\found === 50 && classes === 51 && one.value === 'b' && one.ownerElement.id === 'last' && one === document.getElementById('last').attributes[1] ? 'ok' : found + ' ' + classes
    );
    const document = dom.instance_bridge.getNodeBase((fixture.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument) orelse return error.NoDocument;
    var elements: usize = 0;
    var made: usize = 0;
    var at = dom.descendant_elements.elementAfter(document, document);
    while (at) |node| : (at = dom.descendant_elements.elementAfter(node, document)) {
        elements += 1;
        for (0..dom.element_attributes.count(node.instance())) |place| made += @intFromBool(dom.element_attributes.existingNodeAt(node.instance(), place) != null);
    }
    try testing.expect(elements > 50);
    // The one that was asked for.
    try testing.expectEqual(1, made);
}
