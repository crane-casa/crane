//! A script that reads a table asks one expression at each of its rows: `document.evaluate('td[2]', row, null, 9, null)`. The rows' document
//! keeps what it was asked compiled, by its text (GitHub #883). An expression that asks a page's resolver is compiled each time, since the
//! page is told of each time, and what the resolver answers may be another namespace.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<table>' + '<tr><td>a</td><td>b</td><td>c</td></tr>'.repeat(20) + '</table>';
    \\globalThis.rows = [...document.querySelectorAll('tr')];
    \\globalThis.ask = (expression, at = document, resolver = null, type = 9) => document.evaluate(expression, at, resolver, type, null);
    \\'ok'
;

fn compiled(fixture: *Fixture, source: []const u8) !u64 {
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    try fixture.expectOk(source);
    return made.xpath_compiles;
}

test "an expression is compiled once for a document, at whatever node it is asked" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    for ([_]struct { []const u8, u64 }{
        .{ "rows.every((row) => ask('td[2]', row).singleNodeValue === row.children[1]) ? 'ok' : 'another cell'", 1 },
        .{ "rows.every((row) => ask('td[2]', row).singleNodeValue === row.children[1]) ? 'ok' : 'another cell'", 0 },
        // Of any type, by an evaluator, and with a resolver that it has no question for.
        .{ "ask('td[2]', rows[3], null, 7).snapshotLength + new XPathEvaluator().evaluate('td[2]', rows[3], null, 6).snapshotLength === 2 ? 'ok' : 'another number'", 0 },
        .{ "let asked = 0; rows.every((row) => ask('td[2]', row, () => { asked++; return 'x'; }).singleNodeValue === row.children[1]) && asked === 0 ? 'ok' : 'asked ' + asked", 0 },
        // Three in turn, and one text in one that is longer.
        .{ "rows.every((row) => ask('td[1]', row).singleNodeValue.textContent === 'a' && ask('td[1]/text()', row).singleNodeValue.data === 'a' && ask('td[3]', row).singleNodeValue.textContent === 'c') ? 'ok' : 'not so'", 3 },
        // Another document has its own.
        .{ "{ const other = document.implementation.createHTMLDocument(''); other.body.append('x'); for (let i = 0; i < 5; i++) if (ask('td[2]', other.body).singleNodeValue !== null) throw i; 'ok' }", 1 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqual(case[1], try compiled(&fixture, case[0]));
    }
}

test "a resolver is asked at each evaluation, and its answer is that one's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'a'), math = document.createElementNS('http://www.w3.org/1998/Math/MathML', 'a');
        \\  document.body.append(svg, math);
        \\  let asked = 0;
        \\  for (let i = 0; i < 6; i++) {
        \\    const wanted = i % 2 ? math : svg, resolver = (prefix) => { asked++; return prefix === 'x' ? wanted.namespaceURI : null; };
        \\    if (ask('//x:a', document, i % 3 ? resolver : { lookupNamespaceURI: resolver }).singleNodeValue !== wanted) return 'the ' + i + 'th';
        \\  }
        \\  let name = ''; try { ask('//x:a'); } catch (e) { name = e.name; }
        \\  if (name !== 'NamespaceError') return 'without a resolver: ' + name;
        \\  try { ask('//y:a', document, (prefix) => prefix === 'x' ? 'x' : null); return 'no exception'; } catch (e) { name = e.name; }
        \\  return asked === 6 && name === 'NamespaceError' ? 'ok' : asked + ' ' + name;
        \\})()
    );
}

test "what is no expression throws each time, and more expressions than are kept each give their own nodes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  for (let i = 0; i < 3; i++) for (const text of ['', '//', 'td[', 'td[2]]', '!']) { try { ask(text); return 'no exception for ' + text; } catch (e) { if (e.name !== 'SyntaxError') return text + ': ' + e.name; } }
        \\  for (let round = 0; round < 3; round++) for (let i = 0; i < 700; i++) {
        \\    const found = ask('//tr[' + (i % 20 + 1) + ']/td[' + (i % 3 + 1) + '][' + i + ' = ' + i + ']').singleNodeValue;
        \\    if (found !== rows[i % 20].children[i % 3]) return round + ' ' + i;
        \\  }
        \\  // A text of any length.
        \\  for (let i = 0; i < 3; i++) if (ask(Array(2000).fill('1').join(' + '), document, null, 1).numberValue !== 2000 || ask('"' + 'x'.repeat(5000) + '"', document, null, 2).stringValue.length !== 5000) return 'long';
        \\  return 'ok';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("rows.every((row) => ask('td[2]', row).singleNodeValue === row.children[1]) ? 'ok' : 'after a collection'");
}
