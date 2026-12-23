//! Lane node650 (GitHub #945): the first read of an element's `classList`, `relList`, `part`, `attributes` or `dataset` made an
//! instance, a State, a wrapper and two edges for an object that is nothing but a view of its element: 12,000 to 20,000 instructions.
//! They are kept objects now, as `element.style` is (engines/v8 held_objects.zig "Kept objects"; codegen's held_results.zig).
//! What script sees of them is held here:
//! - their members, their names and their indices are those of an object with an instance, as Chrome and Firefox have them;
//! - a member that changes the element runs its reactions before it returns;
//! - each is one object for as long as its element lives, with whatever script put on it, in every document the element is moved
//!   to, after a frame's end and whatever the collector does between (a random test);
//! - an isolated world has its own, over the same attributes;
//! - a member asks of which interface and of which attribute the object is: a class list, a relList and a part are three token lists,
//!   and a list that has an instance (an iframe's sandbox) is what it was.
//! The collector's side: tests/v8/node650_kept_children_test.zig. The rare data's: tests/dom/bst598_spent_rare_block_test.zig.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");

const Page = kept_page.Page;
const expectIn = kept_page.expectIn;
const markup = kept_page.markup;

test "node650 kept: an element's classList, relList, part, attributes and dataset have no instance; its other token lists have one" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_][]const u8{ "p", "g", "m", "document.createElement('x-y')", "document.createElement('link')", "document.documentElement" }) |element| {
        for ([_][]const u8{ "classList", "part", "attributes", "dataset" }) |attribute| {
            errdefer std.debug.print("{s}.{s}\n", .{ element, attribute });
            var buffer: [128]u8 = undefined;
            try testing.expect(!try page.hasInstance(try std.fmt.bufPrint(&buffer, "{s}.{s}", .{ element, attribute })));
        }
    }
    // Another attribute is behind each of these.
    for ([_]struct { []const u8, []const u8, []const u8, bool }{
        .{ "document.createElement('link')", "relList", "rel", false },
        .{ "document.createElement('a')", "relList", "rel", false },
        .{ "document.createElement('area')", "relList", "rel", false },
        .{ "document.createElement('form')", "relList", "rel", false },
        .{ "document.createElementNS('http://www.w3.org/2000/svg', 'a')", "relList", "rel", false },
        .{ "document.createElement('i')", "part", "part", false },
        .{ "document.createElement('iframe')", "sandbox", "sandbox", true },
        .{ "document.createElement('output')", "htmlFor", "for", true },
    }) |row| {
        errdefer std.debug.print("{s}.{s}\n", .{ row[0], row[1] });
        var buffer: [1024]u8 = undefined;
        try testing.expectEqual(row[3], try page.hasInstance(try std.fmt.bufPrint(&buffer, "{s}.{s}", .{ row[0], row[1] })));
        try page.expectText(try std.fmt.bufPrint(&buffer,
            \\(() => {{ const e = {0s}, l = e.{1s}, c = e.classList; e.setAttribute('{2s}', 'x y'); c.add('own'); l.add('z'); l.remove('x');
            \\  return [l !== c, l === e.{1s}, e.getAttribute('{2s}'), e.className?.baseVal ?? e.className, [...l], l.length, l.contains('own'), c.contains('z'), l.toggle('y'), l.value, c.value, l[0], c[0]].join(); }})()
        , .{ row[0], row[1], row[2] }), "true,true,y z,own,y,z,2,false,false,false,z,own,z,own");
    }
    // One element's three, each read and written beside the others.
    try page.expectText("(() => { const a = el('<a class=\"c d\" rel=\"r\" part=\"p q s\"></a>'), three = [a.classList, a.relList, a.part]; three[1].add('t'); three[2].remove('q'); three[0].toggle('c'); return [a.outerHTML, three.map((l) => l.length), three.map(String), three.every((l, i) => l === [a.classList, a.relList, a.part][i])].join(); })()", "<a class=\"d\" rel=\"r t\" part=\"p s\"></a>,1,2,2,d,r t,p s,true");
}

test "node650 kept: a data set's names are the element's attributes, to every way of asking" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_]struct { []const u8, []const u8 }{
        .{ "data((d) => ['x' in d, 'y' in d, 'toString' in d, 'constructor' in d, S in d])", "[true,false,true,true,false]" },
        .{ "data((d) => { const r = []; for (const k in d) r.push(k); return [r, Object.keys(d), Object.getOwnPropertyNames(d), Reflect.ownKeys(d), JSON.stringify(d), JSON.stringify({ ...d })]; })", "[[x],[x],[x],[x],{\"x\":\"1\"},{\"x\":\"1\"}]" },
        .{ "data((d) => [Object.getOwnPropertyDescriptor(d, 'x'), Object.getOwnPropertyDescriptor(d, 'toString'), d.hasOwnProperty('x'), d.propertyIsEnumerable('x'), Object.hasOwn(d, 'y')])", "[{\"value\":\"1\",\"writable\":true,\"enumerable\":true,\"configurable\":true},undefined,true,true,false]" },
        .{ "data((d, e) => { 'use strict'; return [delete d.x, delete d.y, delete d.toString, e.outerHTML]; })", "[true,true,true,<i id=\"i\"></i>]" },
        // [LegacyOverrideBuiltIns]: a name that the prototype has is an attribute too.
        .{ "data((d, e) => { 'use strict'; d.toString = 'own'; const own = typeof d.toString; return [own, e.outerHTML, delete d.toString, typeof d.toString]; })", "[string,<i data-x=\"1\" id=\"i\" data-to-string=\"own\"></i>,true,function]" },
        .{ "data((d, e) => { Object.defineProperty(d, 'n', { value: 'v', enumerable: false, configurable: false, writable: false }); return [Object.getOwnPropertyDescriptor(d, 'n'), e.outerHTML]; })", "[{\"value\":\"v\",\"writable\":true,\"enumerable\":true,\"configurable\":true},<i data-x=\"1\" id=\"i\" data-n=\"v\"></i>]" },
        .{ "data((d) => { Object.defineProperty(d, 'n', { get() { return 1; } }); return d.n; })", "TypeError" },
        .{ "data((d, e) => { 'use strict'; d[0] = 'zero'; d[-1] = 'm'; return [0 in d, d[0], '-1' in d, delete d[0], e.outerHTML]; })", "[true,zero,true,true,<i data-x=\"1\" id=\"i\" data--1=\"m\"></i>]" },
        .{ "data((d, e) => { 'use strict'; d.fooBar = 1; d['Foo'] = 2; return [e.outerHTML, Object.keys(d)]; })", "[<i data-x=\"1\" id=\"i\" data-foo-bar=\"1\" data--foo=\"2\"></i>,[x,fooBar,Foo]]" },
        .{ "[data((d) => { d['foo-bar'] = 1; }), data((d) => { d['a b'] = 1; }), data((d) => { d.x = Symbol(); }), data((d) => { d.x = { toString() { throw new RangeError; } }; })].join()", "SyntaxError DOMException,InvalidCharacterError DOMException,TypeError,RangeError" },
        .{ "[data((d) => Object.freeze(d)), data((d) => Object.preventExtensions(d)), data((d) => [Object.isExtensible(d), Reflect.preventExtensions(d)])].join()", "TypeError,TypeError,[true,false]" },
        // A symbol is no name of its.
        .{ "data((d, e) => { d[S] = 2; return [d[S], Object.getOwnPropertySymbols(d).length, e.dataset[S], delete d[S], d[S], e.outerHTML]; })", "[2,1,2,true,undefined,<i data-x=\"1\" id=\"i\"></i>]" },
        .{ "data((d, e) => { Object.setPrototypeOf(d, { p: 1 }); return [d.p, 'p' in d, d.x, e.dataset === d]; })", "[1,true,1,true]" },
        .{ "data((d, e) => { Object.assign(d, { a: 1, b: null, c: undefined }); d.x++; d.x += 'a'; return e.outerHTML; })", "<i data-x=\"2a\" id=\"i\" data-a=\"1\" data-b=\"null\" data-c=\"undefined\"></i>" },
        .{ "data((d, e) => { const o = Object.create(d); o.y = 5; o.x = 6; return [o.x, Object.keys(o), d.x, e.outerHTML]; })", "[6,[y,x],1,<i data-x=\"1\" id=\"i\"></i>]" },
        .{ "data((d, e) => { e.setAttribute('data-to-string', 'v'); e.setAttribute('data-', 'empty'); e.setAttribute('data-a-b', 'ab'); return [d.toString, d[''], d.aB, d.nope, Object.keys(d)]; })", "[v,empty,ab,undefined,[x,toString,,aB]]" },
        .{ "data((d, e) => { const l = 'v'.repeat(300) + '\\u20ac'; d.long = l; const { x, ...rest } = d; return [d.long === l, e.getAttribute('data-long') === l, x, Object.prototype.toString.call(d)]; })", "[true,true,1,[object DOMStringMap]]" },
        .{ "[g.dataset.x, m.dataset.x, g.dataset === g.dataset, (g.dataset.y = 'z', g.getAttribute('data-y'))].join()", "2,3,true,z" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "node650 kept: the names and the indices of an element's attributes, to every way of asking" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_]struct { []const u8, []const u8 }{
        .{ "attrs((a) => ['id' in a, 0 in a, 2 in a, 'length' in a, 'zz' in a, S in a])", "[true,true,false,true,false,false]" },
        // [LegacyUnenumerableNamedProperties].
        .{ "attrs((a) => [Object.keys(a), Object.getOwnPropertyNames(a), Object.getOwnPropertyDescriptor(a, 'id'), Object.getOwnPropertyDescriptor(a, 0), Object.getOwnPropertyDescriptor(a, 7)])", "[[0,1],[0,1,id,title],{\"value\":\"Attr(id=i)\",\"writable\":false,\"enumerable\":false,\"configurable\":true},{\"value\":\"Attr(id=i)\",\"writable\":false,\"enumerable\":true,\"configurable\":true},undefined]" },
        .{ "attrs((a, e) => { a.id = 1; a[0] = 1; a[99] = 2; return [a.id, a[0], a[99], delete a.id, delete a[0], delete a[9], delete a.zz, e.outerHTML]; })", "[Attr(id=i),Attr(id=i),undefined,false,false,true,true,<i id=\"i\" title=\"t\"></i>]" },
        .{ "[attrs((a) => { 'use strict'; a.id = 1; }), attrs((a) => { 'use strict'; a[0] = 1; }), attrs((a) => { 'use strict'; a[99] = 1; }), attrs((a) => { 'use strict'; delete a.id; }), attrs((a) => { 'use strict'; delete a[0]; })].join()", "TypeError,TypeError,TypeError,TypeError,TypeError" },
        .{ "[attrs((a) => { Object.defineProperty(a, 'id', { value: 1 }); }), attrs((a) => { Object.defineProperty(a, 0, { value: 1 }); }), attrs((a) => { Object.defineProperty(a, 99, { value: 1 }); }), attrs((a) => Object.freeze(a)), attrs((a) => [Object.isExtensible(a), Reflect.preventExtensions(a)])].join()", "TypeError,TypeError,TypeError,TypeError,[true,false]" },
        // Its own property goes before an attribute of the name, and the prototype's does.
        .{ "attrs((a, e) => { a.foo = 1; e.setAttribute('foo', 'attr'); return [a.foo, 'foo' in a, a.getNamedItem('foo'), delete a.foo, a.foo]; })", "[1,true,Attr(foo=attr),true,Attr(foo=attr)]" },
        .{ "attrs((a, e) => { e.setAttribute('length', 'l'); e.setAttribute('item', 'i'); return [a.length, typeof a.item, a.getNamedItem('item'), a[3]]; })", "[4,function,Attr(item=i),Attr(item=i)]" },
        .{ "attrs((a, e) => { e.setAttribute('7', 's'); return [a.length, a[7], a['7'], a[2], a.getNamedItem('7')]; })", "[3,undefined,undefined,Attr(7=s),Attr(7=s)]" },
        .{ "attrs((a, e) => { e.setAttributeNS(null, 'Up', 'u'); return ['Up' in a, a.Up, a.getNamedItem('Up'), a.length, a[2]]; })", "[false,undefined,null,3,Attr(Up=u)]" },
        .{ "attrs((a, e) => { a[S] = 1; a.mine = 2; return [e.attributes[S], e.attributes.mine, e.attributes === a, delete a.mine, a.mine]; })", "[1,2,true,true,undefined]" },
        .{ "attrs((a) => [[...a], Array.from(a, (x) => x.name), a[Symbol.iterator] === Array.prototype[Symbol.iterator], String(a), a.item(0), a.item(9), a.item(-1), a.item(4294967296)])", "[[Attr(id=i),Attr(title=t)],[id,title],true,[object NamedNodeMap],Attr(id=i),null,null,Attr(id=i)]" },
        .{ "attrs((a, e) => { const n = document.createAttribute('n'); n.value = 'v'; return [a.setNamedItem(n), a.n === n, a.setNamedItem(n), a.length, a.removeNamedItem('ID'), a.id, n.ownerElement === e, e.outerHTML]; })", "[null,true,Attr(n=v),3,Attr(id=i),undefined,true,<i title=\"t\" n=\"v\"></i>]" },
        .{ "attrs((a, e) => { e.setAttributeNS('urn:x', 'p:q', 'v'); return [a.getNamedItemNS('urn:x', 'q'), a.getNamedItemNS('', 'q'), a['p:q'], a.removeNamedItemNS('urn:x', 'q'), a.length]; })", "[Attr(p:q=v),null,Attr(p:q=v),Attr(p:q=v),2]" },
        .{ "[attrs((a) => a.setNamedItem(el('<i id=o>').attributes[0])), attrs((a) => a.setNamedItem({})), attrs((a, e) => a.setNamedItem(e.classList)), attrs((a) => a.removeNamedItem('nope')), attrs((a) => a.removeNamedItemNS(null, 'nope')), attrs((a) => a.item()), attrs((a) => a.getNamedItem())].join()", "InUseAttributeError DOMException,TypeError,TypeError,NotFoundError DOMException,NotFoundError DOMException,TypeError,TypeError" },
        .{ "attrs((a, e) => { Object.setPrototypeOf(a, null); return [a.id, a[0], a.length, e.attributes === a]; })", "[Attr(id=i),Attr(id=i),undefined,true]" },
        .{ "attrs((a, e) => { const n = a.id; n.value = 'z'; e.removeAttribute('id'); return [a.id, n.ownerElement, n.value, a.length, a[0]]; })", "[undefined,null,z,1,Attr(title=t)]" },
        .{ "[g.attributes.id.value, m.attributes.length, g.attributes === g.attributes, g.attributes[1].ownerElement === g].join()", "g,3,true,true" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "node650 kept: a token list's members, its indices and what it refuses" {
    const page = try Page.open(markup);
    defer page.close();
    // Of each of the three attributes: none has a member of its own, and a rel alone has tokens that it supports
    // (node650_rel_tokens_test.zig).
    for ([_][]const u8{ "classList", "relList", "part" }) |which| {
        errdefer std.debug.print("of {s}\n", .{which});
        var buffer: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "which = '{s}';", .{which}));
        for (list_rows) |row| try page.expectText(row[0], row[1]);
    }
    for ([_]struct { []const u8, []const u8 }{
        .{ "[[...g.classList], (g.classList.add('n'), g.getAttribute('class')), [...m.classList], g.classList === g.classList, g.classList instanceof DOMTokenList].join()", "a,a n,a,true,true" },
        // An element of a document in quirks mode, and one of no document's tree.
        .{ "(() => { const e = new Document().createElementNS('urn:x', 'e'); e.classList.add('Q'); e.part.add('P'); e.setAttribute('y', 1); return [e.classList.contains('Q'), e.classList.contains('q'), e.part.value, e.attributes.length, e.getAttribute('class'), 'dataset' in e, 'relList' in e].join(); })()", "true,false,P,3,Q,false,false" },
        // A link's rel has supported tokens; no other of these attributes has any here.
        .{ "[document.createElement('link').relList.supports('StyleSheet'), document.createElement('link').relList.supports('a')].join()", "true,false" },
    }) |row| try page.expectText(row[0], row[1]);
}

/// What `list` (node650_kept_page.zig) answers of a token list.
const list_rows = [_]struct { []const u8, []const u8 }{
    .{ "list((c) => [0 in c, 2 in c, 'length' in c, 'a' in c, Object.keys(c), Object.getOwnPropertyNames(c), Object.getOwnPropertyDescriptor(c, 0), JSON.stringify(c)])", "[true,false,true,false,[0,1],[0,1],{\"value\":\"a\",\"writable\":false,\"enumerable\":true,\"configurable\":true},{\"0\":\"a\",\"1\":\"b\"}]" },
    .{ "list((c) => [String(c), c + '', c.value, c.length, [...c], [...c.keys()], [...c.entries()].join(';'), c.item(0), c.item(5), c.item(-1), c.item(4294967296), c[4294967295]])", "[a b,a b,a b,2,[a,b],[0,1],0,a;1,b,a,null,null,a,undefined]" },
    .{ "list((c, e) => { c[0] = 'z'; c[9] = 'z'; return [c[0], c[9], delete c[0], delete c[9], e.className]; })", "[a,undefined,false,true,a b]" },
    .{ "[list((c) => { 'use strict'; c[0] = 'z'; }), list((c) => { 'use strict'; delete c[0]; }), list((c) => { Object.defineProperty(c, 9, { value: 'z' }); }), list((c) => Object.freeze(c)), list((c) => [Object.isExtensible(c), Reflect.preventExtensions(c)])].join()", "TypeError,TypeError,TypeError,TypeError,[true,false]" },
    .{ "list((c, e) => { c.mine = 1; c[S] = 2; c[-1] = 3; return [e.classList.mine, e.classList[S], e.classList[-1], e.classList === c, Object.keys(c)]; })", "[1,2,3,true,[0,1,mine,-1]]" },
    .{ "list((c, e) => { c.add('x', 'a', 'x'); const one = e.className; c.remove('a', 'zz'); return [one, e.className, c.length, c.add(), c.remove()]; })", "[a b x,b x,2,undefined,undefined]" },
    .{ "list((c, e) => { try { c.add('q', ''); } catch {} return e.outerHTML; })", "<i class=\"a b\"></i>" },
    .{ "[list((c) => c.add('')), list((c) => c.add('a b')), list((c) => c.remove(' ')), list((c) => c.toggle('')), list((c) => c.toggle('x y')), list((c) => c.toggle()), list((c) => c.replace('', 'x y')), list((c) => c.replace('x y', '')), list((c) => c.replace('x y', 'b')), list((c) => c.replace('a')), list((c) => c.contains()), which === 'relList' ? 'TypeError' : list((c) => c.supports('a')), list((c) => c.item())].join()", "SyntaxError DOMException,InvalidCharacterError DOMException,InvalidCharacterError DOMException,SyntaxError DOMException,InvalidCharacterError DOMException,TypeError,SyntaxError DOMException,SyntaxError DOMException,InvalidCharacterError DOMException,TypeError,TypeError,TypeError,TypeError" },
    .{ "list((c, e) => [c.toggle('a'), e.className, c.toggle('a'), e.className, c.toggle('b', true), c.toggle('n', false), c.toggle('b', false), e.className])", "[false,b,true,b a,true,false,false,a]" },
    .{ "list((c, e) => [c.replace('a', 'n'), e.className, c.replace('zz', 'y'), e.className, c.replace('n', 'b'), e.className])", "[true,n b,false,n b,true,b]" },
    .{ "list((c, e) => [c.contains('a'), c.contains('A'), c.contains(''), c.contains('a b'), c.contains({ toString: () => 'b' })])", "[true,false,false,false,true]" },
    .{ "list((c, e) => { c.value = ' q  r q '; const one = [e.outerHTML, c.length, c.value]; e.classList = 'k l'; return [one, e.outerHTML, e.classList === c, c.length]; })", "[[<i class=\" q  r q \"></i>,2, q  r q ],<i class=\"k l\"></i>,true,2]" },
    .{ "list((c, e) => { const r = []; c.forEach(function (v, i, l) { r.push(v, i, l === c, this === c); }, c); for (const t of c) { r.push(t); if (r.length < 11) c.add('t' + r.length); } return r; })", "[a,0,true,true,b,1,true,true,a,b,t9,t10]" },
    .{ "list((c, e) => { e.className = 'n1 n2 n1\\t n3\\n'; const one = [c.length, [...c], c[2]]; e.removeAttribute('class'); c.remove('x'); return [one, c.length, c.value, e.outerHTML, (c.add('one'), e.outerHTML)]; })", "[[3,[n1,n2,n3],n3],0,,<i></i>,<i class=\"one\"></i>]" },
    .{ "list((c, e) => { const m = new MutationObserver(() => {}); m.observe(e, { attributes: true, attributeOldValue: true }); c.add('a'); c.add('n'); c.remove('zz'); c.toggle('n'); c.replace('zz', 'q'); c.value = c.value; return m.takeRecords().map((r) => r.oldValue); })", "[a b,a b,a b n,a b n,a b]" },
    // Iterated as the page says it is.
    .{ "list((c, e) => { const f = (...a) => a, one = [[...c], Array.from(c), f(...c), Math.max(...c)]; Object.defineProperty(c, 'length', { value: 1, configurable: true }); one.push([...c]); delete c.length; c[Symbol.iterator] = function* () { yield 7; }; one.push([...c], Array.from(c)); delete c[Symbol.iterator]; one.push([...c], [...Object.create(c)[Symbol.iterator].call([8])]); return one; })", "[[a,b],[a,b],[a,b],NaN,[a],[7],[7],[a,b],[8]]" },
    .{ "list((c, e) => { const t = 'c'.repeat(300) + '\\u20ac'; c.add(t); return [c.contains(t), c.length, c[2] === t, e.className === 'a b ' + t]; })", "[true,3,true,true]" },
};

test "node650 kept: each member serves its own interface's objects, with an instance or without, and refuses another's" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\globalThis.thrown = (steps) => { try { steps(); return 'nothing'; } catch (e) { return e.name + (e instanceof DOMException ? ' DOMException' : ''); } };
        \\globalThis.getter = (I, name) => Object.getOwnPropertyDescriptor(I.prototype, name).get;
        \\globalThis.a = document.createElement('a'); a.rel = 'x y'; a.part = 'k'; globalThis.f = document.createElement('iframe'); f.sandbox = 'x y z';
    );
    for ([_]struct { []const u8, []const u8 }{
        .{ "[DOMTokenList.prototype.contains.call(a.relList, 'x'), DOMTokenList.prototype.contains.call(p.classList, 'a'), DOMTokenList.prototype.contains.call(a.part, 'k'), DOMTokenList.prototype.contains.call(f.sandbox, 'z'), ...[a.relList, p.classList, a.part, f.sandbox].map((l) => getter(DOMTokenList, 'length').call(l))].join()", "true,true,true,true,2,2,1,3" },
        .{ "[() => DOMTokenList.prototype.contains.call(p, 'a'), () => DOMTokenList.prototype.contains.call(p.attributes, 'a'), () => getter(DOMTokenList, 'length').call(p.attributes), () => getter(DOMTokenList, 'length').call(p.style), () => getter(NamedNodeMap, 'length').call(p.classList), () => NamedNodeMap.prototype.item.call(p.dataset, 0), () => NamedNodeMap.prototype.getNamedItem.call({}, 'id'), () => getter(CSSStyleDeclaration, 'length').call(p.classList), () => getter(Element, 'classList').call(p.classList), () => getter(Element, 'attributes').call(p.dataset), () => getter(HTMLElement, 'dataset').call(g), () => getter(SVGElement, 'dataset').call(p)].map(thrown).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError" },
        .{ "[() => structuredClone(p.classList), () => structuredClone(p.dataset), () => structuredClone(p.attributes), () => p.append(p.classList), () => new DOMTokenList, () => new NamedNodeMap, () => new DOMStringMap].map(thrown).join() + p.lastChild.data", "DataCloneError DOMException,DataCloneError DOMException,DataCloneError DOMException,nothing,TypeError,TypeError,TypeErrora b" },
        .{ "[p.classList, p.attributes, p.dataset, p.style].map((o) => { try { structuredClone(o); } catch (e) { return e.message; } }).join()", "DOMTokenList object could not be cloned.,NamedNodeMap object could not be cloned.,DOMStringMap object could not be cloned.,CSSStyleProperties object could not be cloned." },
        .{ "[p.classList, p.attributes, p.dataset].map((o) => Object.prototype.toString.call(o) + (Object.getPrototypeOf(o) === o.constructor.prototype) + (o.constructor === window[Object.prototype.toString.call(o).slice(8, -1)])).join()", "[object DOMTokenList]truetrue,[object NamedNodeMap]truetrue,[object DOMStringMap]truetrue" },
        .{ "const child = Object.create(p.classList); [thrown(() => child.length), child[0], thrown(() => { child.mine = 1; }), child.mine, p.classList.mine].join()", "TypeError,a,nothing,1," },
        .{ "const E = class extends HTMLElement { get classList() { return 'mine'; } }; customElements.define('x-own', E); const own = new E; [own.classList, getter(Element, 'classList').call(own) instanceof DOMTokenList].join()", "mine,true" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "node650 kept: a member that changes the element runs its reactions before it returns" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\customElements.define('x-e', class extends HTMLElement {
        \\  static observedAttributes = ['class', 'data-x', 'n', 'part'];
        \\  attributeChangedCallback(name, before, after) { log.push(name + ':' + before + '>' + after); }
        \\});
        \\globalThis.x = document.createElement('x-e');
        \\globalThis.after = (steps) => { log.length = 0; steps(); const seen = log.join('/'); return '[' + seen + ']'; };
    );
    for ([_]struct { []const u8, []const u8 }{
        .{ "after(() => x.classList.add('a', 'b'))", "[class:null>a b]" },
        .{ "after(() => x.classList.add('a'))", "[class:a b>a b]" },
        .{ "after(() => x.classList.remove('a'))", "[class:a b>b]" },
        .{ "after(() => x.classList.toggle('c'))", "[class:b>b c]" },
        .{ "after(() => x.classList.replace('b', 'd'))", "[class:b c>d c]" },
        .{ "after(() => { x.classList.value = 'e'; })", "[class:d c>e]" },
        .{ "after(() => { x.classList = 'f'; })", "[class:e>f]" },
        .{ "after(() => { x.part.add('p'); x.part = 'q'; })", "[part:null>p/part:p>q]" },
        .{ "after(() => { x.dataset.x = 1; })", "[data-x:null>1]" },
        .{ "after(() => { Object.defineProperty(x.dataset, 'x', { value: 2 }); })", "[data-x:1>2]" },
        .{ "after(() => { delete x.dataset.x; })", "[data-x:2>null]" },
        .{ "after(() => { const n = document.createAttribute('n'); n.value = 'v'; x.attributes.setNamedItem(n); })", "[n:null>v]" },
        .{ "after(() => x.attributes.removeNamedItem('n'))", "[n:v>null]" },
        .{ "after(() => { x.classList.contains('f'); x.classList.length; x.dataset.x; 'x' in x.dataset; x.attributes.length; x.attributes.item(0); })", "[]" },
    }) |row| try page.expectText(row[0], row[1]);
    try page.expectText("customElements.define('x-a', class extends HTMLAnchorElement { static observedAttributes = ['rel']; attributeChangedCallback(name, before, after) { log.push(name + ':' + before + '>' + after); } }, { extends: 'a' }); globalThis.y = document.createElement('a', { is: 'x-a' }); after(() => { y.relList.add('r'); y.relList.toggle('r'); })", "[rel:null>r/rel:r>]");
    // A reaction that changes the list again, from inside the member that ran it.
    try page.expectText("customElements.define('x-f', class extends HTMLElement { static observedAttributes = ['class']; attributeChangedCallback() { if (this.classList.length < 3) this.classList.add('r' + this.classList.length); } }); const f = document.createElement('x-f'); f.classList.add('one'); f.className + ' ' + f.classList.length", "one r1 r2 3");
}

test "node650 kept: the first read of one takes no block, and a second object's is one" {
    const page = try Page.open(markup);
    defer page.close();
    const names = [_][]const u8{ "classList", "attributes", "dataset", "style", "relList", "part" };
    for (names) |first| for (names) |second| {
        if (std.mem.eql(u8, first, second)) continue;
        errdefer std.debug.print("{s}, then {s}\n", .{ first, second });
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.e = document.createElement('a'); globalThis.one = e.{0s}; one[Symbol.for('m')] = 1; if (e.{0s} !== one) throw new Error('another');", .{first}));
        try testing.expectEqual(@as(usize, 0), try page.blockBytes("e"));
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.two = e.{1s}; if (e.{0s} !== one || e.{1s} !== two || one === two || e.{0s}[Symbol.for('m')] !== 1) throw new Error('another');", .{ first, second }));
        try testing.expect(try page.blockBytes("e") > 0);
    };
    // A listener came first: the block's.
    try page.run("e = document.createElement('i'); e.addEventListener('x', () => {}); globalThis.all = [e.dataset, e.attributes, e.classList, e.style]; if (all.some((o, i) => o !== [e.dataset, e.attributes, e.classList, e.style][i])) throw new Error('another');");
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_kept__", false);
    const mark = "Symbol.for('mine')";
    try page.run("for (const o of [p.classList, p.attributes, p.dataset]) o[" ++ mark ++ "] = 'page';");
    try expectIn(world, "globalThis.q = document.getElementById('p'); globalThis.own = [q.classList, q.attributes, q.dataset]; for (const o of own) { if (o[" ++ mark ++ "] !== undefined) throw new Error('the page'); o[" ++ mark ++ "] = 'world'; } own.map((o, i) => o === [q.classList, q.attributes, q.dataset][i]).join()", "true,true,true");
    // One element behind both.
    try expectIn(world, "q.classList.add('w'); q.dataset.w = 1; q.attributes.title.value = 'world'; q.className", "a b w");
    try page.expectText("[p.classList.contains('w'), p.dataset.w, p.attributes.title.value, p.classList[" ++ mark ++ "], p.attributes[" ++ mark ++ "], p.dataset[" ++ mark ++ "]].join()", "true,1,world,page,page,page");
    try page.run("p.classList.remove('w'); delete p.dataset.w;");
    try page.collect();
    try expectIn(world, "[q.classList.length, 'w' in q.dataset, q.classList[" ++ mark ++ "], q.attributes[" ++ mark ++ "], q.dataset[" ++ mark ++ "]].join()", "2,false,world,world,world");
    // Those that nothing of the world's script holds, on an element that it holds or that its document alone does.
    try expectIn(world, "globalThis.r = document.getElementById('m'); for (const e of [r, document.body]) for (const o of [e.classList, e.attributes, e.dataset]) o[" ++ mark ++ "] = e.localName; 'ok'", "ok");
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        if (round == 1) try page.collect() else try expectIn(world, "(() => { let last = []; for (let i = 0; i < 700000; i++) last = [last.length, i]; document.createElement('i'); return last.length; })()", "2");
        try expectIn(world, "[r, document.body].map((e) => [e.classList, e.attributes, e.dataset].map((o) => o[" ++ mark ++ "] === e.localName)).join()", "true,true,true,true,true,true");
        try page.expectText("[m, document.body].map((e) => [e.classList, e.attributes, e.dataset].map((o) => o[" ++ mark ++ "] === undefined)).join()", "true,true,true,true,true,true");
    }
    // An element the world reads first, and the page after.
    try expectIn(world, "document.getElementById('g').classList.add('first'); document.getElementById('g').dataset[" ++ mark ++ "] = 1; 'ok'", "ok");
    try page.expectText("[g.classList.contains('first'), g.dataset[" ++ mark ++ "], g.dataset === g.dataset].join()", "true,,true");
    // The three token lists of one element: each world's own, and each of its attribute.
    const lists = "['classList', 'relList', 'part']";
    try page.run("globalThis.a = document.body.appendChild(el('<a id=three class=c rel=r part=p></a>')); for (const n of " ++ lists ++ ") a[n][" ++ mark ++ "] = 'page';");
    try expectIn(world, "globalThis.b = document.getElementById('three'); " ++ lists ++ ".map((n) => { const own = b[n], seen = [own[" ++ mark ++ "], own.value, own === b[n]].join(); own[" ++ mark ++ "] = 'world'; own.add('w'); return seen; }).join('; ')", ",c,true; ,r,true; ,p,true");
    try page.expectText(lists ++ ".map((n) => [a[n][" ++ mark ++ "], a[n].value].join()).join('; ')", "page,c w; page,r w; page,p w");
    try expectIn(world, "b.addEventListener('hand', (e) => { globalThis.got = e.detail; }); 'ok'", "ok");
    for ([_][]const u8{ "classList", "relList", "part" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var buffer: [256]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "a.dispatchEvent(new CustomEvent('hand', {{ detail: a.{s} }}));", .{name}));
        try expectIn(world, try std.fmt.bufPrint(&buffer, "[got === b.{s}, got[{s}]].join()", .{ name, mark }), "true,world");
    }
    // The page's object in the world's script is the world's own of the element.
    try expectIn(world, "q.addEventListener('hand', (e) => { globalThis.got = e.detail; }); 'ok'", "ok");
    for ([_][]const u8{ "classList", "attributes", "dataset" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var buffer: [256]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "p.dispatchEvent(new CustomEvent('hand', {{ detail: p.{s} }}));", .{name}));
        try expectIn(world, try std.fmt.bufPrint(&buffer, "[got === q.{s}, got[{s}]].join()", .{ name, mark }), "true,world");
    }
}

test "node650 kept: an isolated world's are objects of its own over the same attributes" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}

/// Elements in three documents and out of them, and what script can tell each of their objects by: a property on it, a key in a
/// WeakMap, a WeakRef, the object itself. `step(n)` makes `n` random changes and asks everything after each of them.
const model =
    \\let seed = 0, trail = [];
    \\const rnd = (n) => { let t = (seed = (seed + 0x6D2B79F5) | 0); t = Math.imul(t ^ t >>> 15, t | 1); t ^= t + Math.imul(t ^ t >>> 7, t | 61); return ((t ^ t >>> 14) >>> 0) % n; };
    \\const pick = (list) => list[rnd(list.length)];
    \\const MARK = Symbol('mark'), KINDS = ['classList', 'attributes', 'dataset', 'style', 'part', 'relList'], keys = new WeakMap(), all = new Map();
    \\const kindsOf = (e) => 'relList' in e ? KINDS : KINDS.slice(0, 5);
    \\const make = [(d) => d.createElement('i'), (d) => d.createElement('a'), (d) => d.createElementNS('http://www.w3.org/2000/svg', 'g'), (d) => d.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi')];
    \\const frames = [], places = [document, document.implementation.createHTMLDocument('')];
    \\for (let i = 0; i < 2; i++) { const f = document.body.appendChild(document.createElement('iframe')); frames.push(f); places.push(f.contentDocument); }
    \\let next = 1, clock = 0;
    \\// The element is kept by its document, or by the test alone.
    \\const find = (id) => all.get(id).element ?? all.get(id).doc.getElementById('e' + id);
    \\const wrong = (id, kind, why) => { throw new Error(`element ${id}, ${kind}: ${why}; the last steps: ${trail.slice(-12).join(' ')}`); };
    \\const check = (id, kind) => {
    \\  const r = all.get(id), e = find(id);
    \\  if (!e) wrong(id, kind, 'no element');
    \\  const o = e[kind];
    \\  if (e[kind] !== o) wrong(id, kind, 'another at the second read');
    \\  if (o[MARK] !== r.marks[kind]) wrong(id, kind, `the property is ${o[MARK]}, was ${r.marks[kind]}`);
    \\  if (keys.get(o) !== r.keys[kind]) wrong(id, kind, `the key's value is ${keys.get(o)}, was ${r.keys[kind]}`);
    \\  if (r.held[kind] && r.held[kind] !== o) wrong(id, kind, 'not the one that is held');
    \\  if (r.weak[kind]) { const was = r.weak[kind].deref(); if (was !== undefined && was !== o) wrong(id, kind, 'not the one of the WeakRef'); }
    \\  if (r.bare[kind] && Object.getPrototypeOf(o) !== null) wrong(id, kind, 'its prototype is back');
    \\};
    \\const checkAll = () => {
    \\  for (const [id, r] of all) {
    \\    for (const kind of KINDS) if (kind in r.marks || kind in r.keys || r.held[kind] || r.weak[kind] || r.bare[kind]) check(id, kind);
    \\    const e = find(id);
    \\    if ((e.getAttribute('class') ?? '') !== r.tokens.join(' ')) wrong(id, 'class', e.getAttribute('class'));
    \\    if ((e.getAttribute('data-n') ?? undefined) !== r.data) wrong(id, 'data-n', e.getAttribute('data-n'));
    \\  }
    \\};
    \\const ops = {
    \\  make() { const id = next++, doc = pick(places), e = pick(make)(doc); e.setAttribute('id', 'e' + id); const r = { doc, element: null, marks: {}, keys: {}, held: {}, weak: {}, bare: {}, tokens: [], data: undefined }; if (rnd(3)) doc.body.append(e); else r.element = e; all.set(id, r); return id; },
    \\  read(id, r, e, kind) { check(id, kind); },
    \\  mark(id, r, e, kind) { e[kind][MARK] = r.marks[kind] = ++clock; },
    \\  unmark(id, r, e, kind) { delete e[kind][MARK]; delete r.marks[kind]; },
    \\  key(id, r, e, kind) { keys.set(e[kind], r.keys[kind] = ++clock); },
    \\  weak(id, r, e, kind) { r.weak[kind] = new WeakRef(e[kind]); },
    \\  hold(id, r, e, kind) { r.held[kind] = e[kind]; },
    \\  release(id, r) { r.held = {}; },
    \\  bare(id, r, e, kind) { if (kind !== 'style') { Object.setPrototypeOf(e[kind], null); r.bare[kind] = true; } },
    \\  token(id, r, e) { if (r.bare.classList) return; const t = 't' + rnd(4), at = r.tokens.indexOf(t); e.classList.toggle(t); if (at < 0) r.tokens.push(t); else r.tokens.splice(at, 1); if (e.classList.length !== r.tokens.length) wrong(id, 'classList', 'length'); if (!r.tokens.length) { r.tokens = []; } },
    \\  datum(id, r, e) { if (rnd(3)) e.dataset.n = r.data = String(++clock); else { delete e.dataset.n; r.data = undefined; } if (e.dataset.n !== r.data) wrong(id, 'dataset', 'n'); },
    \\  attribute(id, r, e) { const n = e.ownerDocument.createAttribute('n'); if (r.bare.attributes) return; e.attributes.setNamedItem(n); if (e.attributes.n !== n) wrong(id, 'attributes', 'n'); e.attributes.removeNamedItem('n'); },
    \\  listener(id, r, e) { e.addEventListener('x', () => {}); },
    \\  clone(id, r, e, kind) { const c = e.cloneNode(true); if (c[kind][MARK] !== undefined || c[kind] === e[kind]) wrong(id, kind, 'the copy has it'); },
    \\  move(id, r, e) { r.doc = pick(places); r.element = null; r.doc.body.append(e); },
    \\  detach(id, r, e) { r.element = e; e.remove(); },
    \\  drop(id, r, e) { e.remove(); all.delete(id); },
    \\};
    \\const names = [...Object.keys(ops), 'make', 'make', 'mark', 'mark', 'move', 'read'];
    \\globalThis.start = (s) => { seed = s; };
    \\globalThis.step = (n) => {
    \\  for (let i = 0; i < n; i++) {
    \\    const name = all.size < 8 ? 'make' : pick(names);
    \\    if (name === 'make') { trail.push('make:' + ops.make()); continue; }
    \\    const id = pick([...all.keys()]), kind = pick(kindsOf(find(id))); trail.push(name + ':' + id + (ops[name].length > 3 ? '.' + kind : ''));
    \\    ops[name](id, all.get(id), find(id), kind);
    \\  }
    \\  checkAll();
    \\};
    \\// A frame ends: some of its elements go elsewhere before, some are kept by the test, the others go with it.
    \\globalThis.end = () => {
    \\  const frame = frames.pop(); if (!frame) return;
    \\  const doc = frame.contentDocument; places.splice(places.indexOf(doc), 1); trail.push('end');
    \\  for (const [id, r] of [...all]) if (r.doc === doc && !r.element) { const e = find(id); switch (rnd(3)) { case 0: r.element = e; break; case 1: r.doc = document; document.body.append(e); break; default: all.delete(id); } }
    \\  frame.remove();
    \\};
    \\globalThis.many = () => { globalThis.last = []; for (let i = 0; i < 700000; i++) last = [last.length, i]; };
    \\globalThis.dropAll = () => { for (const [, r] of all) if (r.element === null) find([...all].find(([, x]) => x === r)[0])?.remove(); all.clear(); };
;

fn manySteps() !void {
    const page = try Page.open("<!doctype html><body></body>");
    defer page.close();
    try page.run(model);
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var buffer: [64]u8 = undefined;
    const seed = random.int(u31);
    errdefer std.debug.print("the page's seed is {d}\n", .{seed});
    try page.run(try std.fmt.bufPrint(&buffer, "start({d});", .{seed}));
    for (0..90) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run("step(24);");
        if (round == 30 or round == 60) try page.run("end();");
        switch (random.uintLessThan(u8, 6)) {
            // Young collections, for they alone may take an object of an element that lives.
            0, 1, 2 => try page.run("many(); document.createElement('i');"),
            3 => try page.run("TestUtils.gc();"),
            4 => try page.collect(),
            else => {},
        }
        try page.run("step(0);");
    }
    try page.run("dropAll();");
    try page.collect();
}

test "node650 kept: each object is the one it was, with what script put on it, over collections, documents and a frame's end" {
    try helpers.onFreshThread(manySteps);
}
