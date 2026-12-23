//! Lane evt657 round 14 (GitHub #665): a traverser's filter is called the short
//! way a listener is.
//!
//! A TreeWalker or a NodeIterator with a filter calls it once for each node it
//! goes by (DOM 6 "filter" step 6), and reads a number of what it answers. The
//! call went the general way, which any callback type with a return value did:
//! it asked for the filter's realm each time, gave every value a handle of its
//! own, and converted the answer by a second entry into the engine - two and a
//! half times what Chrome's costs. A filter is what a listener is, a script's
//! function or an object with an operation, and what it answers is nearly
//! always one of the three small numbers of NodeFilter.
//!
//! The first test counts the short call (Debug builds: ReadPathCounts.
//! callback_known_calls); the others pin what a page can tell of the call:
//! `this`, the arguments, what is read when, and what an answer converts to.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixture = @import("evt657_page.zig");

const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\globalThis.root = document.body.appendChild(document.createElement('div'));
    \\for (const name of ['a', 'b', 'i']) root.appendChild(document.createElement(name)).appendChild(document.createTextNode(name));
    \\globalThis.names = (nodes) => nodes.map((node) => node.localName || '"' + node.data + '"').join(' ');
    \\// Every node a traverser goes to, in order.
    \\globalThis.all = (traverser) => { const nodes = []; for (let node; (node = traverser.nextNode());) nodes.push(node); return nodes; };
    \\globalThis.walk = (filter, show = -1) => all(document.createTreeWalker(root, show, filter));
    \\globalThis.iterate = (filter, show = -1) => all(document.createNodeIterator(root, show, filter));
    \\// What a call throws, by its name.
    \\globalThis.thrown = (call) => { try { call(); return 'nothing'; } catch (error) { return error && error.name || String(error); } };
    \\'ok'
;

fn knownCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.callback_known_calls;
}

/// `source` answers `expected`, and calls a filter the short way `calls` times.
fn calledShort(page: *fixture.Page, source: []const u8, expected: []const u8, calls: u64) !void {
    errdefer std.debug.print("in: {s}\n", .{source});
    const before = try knownCalls(page);
    try fixture.expect(page.realm, source, expected);
    if (comptime builtin.mode == .debug) try testing.expectEqual(before + calls, try knownCalls(page));
}

test "evt657 r14: a filter that is a function or a script's object is called the short way, once for each node" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library);
    // Six nodes below the root, each given once.
    try calledShort(&page, "names(walk(() => 1))", "a \"a\" b \"b\" i \"i\"", 6);
    try calledShort(&page, "names(walk({ acceptNode: () => 1 }))", "a \"a\" b \"b\" i \"i\"", 6);
    try calledShort(&page, "names(walk(() => NodeFilter.FILTER_SKIP))", "", 6);
    // A node whose kind is not shown is given to no filter, and nor is what
    // is below one that was rejected.
    try calledShort(&page, "names(walk(() => 1, NodeFilter.SHOW_ELEMENT))", "a b i", 3);
    try calledShort(&page, "names(walk((node) => node.localName === 'b' ? NodeFilter.FILTER_REJECT : 1))", "a \"a\" i \"i\"", 5);
    // An iterator's reference node is before its root: that is given too.
    try calledShort(&page, "names(iterate((node) => node === root ? 2 : 1))", "a \"a\" b \"b\" i \"i\"", 7);
    try calledShort(&page, "names(iterate({ acceptNode(node) { return node === root ? 2 : 1; } }))", "a \"a\" b \"b\" i \"i\"", 7);
    // The other steps, there and back.
    try calledShort(&page,
        \\const walker = document.createTreeWalker(root, -1, () => 1);
        \\names([walker.firstChild(), walker.nextSibling(), walker.lastChild(), walker.parentNode(), walker.previousSibling(), walker.nextNode(), walker.previousNode()])
    , "a b \"b\" b a \"a\" a", 7);
}

test "evt657 r14: a filter is given the node, and called on nothing or on the object it is" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library);
    try fixture.expect(page.realm,
        \\walk(function (node) { 'use strict'; log.push(this === undefined, arguments.length, node === root.firstChild); return 1; }, 1);
        \\log.length = 3; log.join()
    , "true,1,true");
    try fixture.expect(page.realm, "log = []; walk(function (node) { log.push(this === globalThis); return 1; }, 1); logged()", "true true true");
    try fixture.expect(page.realm, "const filter = { acceptNode(...nodes) { log.push(this === filter, nodes.length, nodes[0].localName); return 1; } }; walk(filter, 1); logged()", "true 1 a true 1 b true 1 i");
    // A callable object with an acceptNode is called itself.
    try fixture.expect(page.realm, "names(walk(Object.assign(() => 1, { acceptNode() { throw new Error('read'); } }), 1))", "a b i");
    // A node no script has seen: the filter's is the one it stays.
    try fixture.expect(page.realm,
        \\const holder = root.cloneNode(true), seen = [];
        \\all(document.createTreeWalker(holder, -1, (node) => { seen.push(node); return 1; }));
        \\[seen.length, seen[0] === holder.firstChild, seen[1] === holder.firstChild.firstChild, seen[5] === holder.lastChild.lastChild].join()
    , "6,true,true,true");
}

test "evt657 r14: acceptNode is read of the object at every call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library);
    try fixture.expect(page.realm,
        \\const changing = { acceptNode() { changing.acceptNode = () => 2; return 1; } };
        \\names(walk(changing, 1))
    , "a");
    try fixture.expect(page.realm,
        \\const counted = { get acceptNode() { log.push('get'); return () => { log.push('call'); return 1; }; } };
        \\walk(counted, 1); logged()
    , "get call get call get call");
    try fixture.expect(page.realm, "names(walk(Object.create({ acceptNode: () => 1 }), 1))", "a b i");
    // Not there, not a function, and thrown as it is read.
    for ([_][]const u8{ "{}", "{ acceptNode: null }", "{ acceptNode: 1 }", "{ acceptNode: { acceptNode() { return 1; } } }" }) |filter| {
        var source: [256]u8 = undefined;
        try fixture.expect(page.realm, try std.fmt.bufPrint(&source, "[thrown(() => walk({s})), thrown(() => iterate({s}))].join()", .{ filter, filter }), "TypeError,TypeError");
    }
    try fixture.expect(page.realm, "[walk, iterate].map((go) => thrown(() => go({ get acceptNode() { throw new RangeError('no'); } }))).join()", "RangeError,RangeError");
    // A proxy, revoked between two calls.
    try fixture.expect(page.realm,
        \\const { proxy, revoke } = Proxy.revocable({ acceptNode: () => 1 }, {});
        \\const guided = document.createTreeWalker(root, 1, proxy);
        \\log.push(guided.nextNode().localName); revoke(); log.push(thrown(() => guided.nextNode()), guided.currentNode.localName); logged()
    , "a TypeError a");
}

/// What a filter answers, and what an unsigned short of it says of a node.
const answers = [_]struct { []const u8, []const u8 }{
    .{ "1", "accept" },
    .{ "true", "accept" },
    .{ "'1'", "accept" },
    .{ "1.9", "accept" },
    .{ "65537", "accept" },
    .{ "-65535", "accept" },
    .{ "4294967297", "accept" },
    .{ "-4294967295", "accept" },
    .{ "[1]", "accept" },
    .{ "new Number(1)", "accept" },
    .{ "{ valueOf() { log.push('valueOf'); return 1; } }", "valueOf accept" },
    .{ "{ [Symbol.toPrimitive](hint) { log.push(hint); return '1'; } }", "number accept" },
    .{ "2", "reject" },
    .{ "'2'", "reject" },
    .{ "65538", "reject" },
    .{ "3", "skip" },
    .{ "0", "skip" },
    .{ "-1", "skip" },
    .{ "65536", "skip" },
    .{ "NaN", "skip" },
    .{ "Infinity", "skip" },
    .{ "undefined", "skip" },
    .{ "null", "skip" },
    .{ "false", "skip" },
    .{ "''", "skip" },
    .{ "{}", "skip" },
    .{ "Symbol('1')", "TypeError" },
    .{ "1n", "TypeError" },
    .{ "{ valueOf() { throw new RangeError('no'); } }", "RangeError" },
    .{ "(() => { throw new SyntaxError('no'); })()", "SyntaxError" },
    .{ "(() => { throw null; })()", "null" },
};

test "evt657 r14: what a filter answers is an unsigned short of WebIDL's, and what it throws is the method's" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library);
    // Of one element with one below it: both accepted, neither, or the one
    // below a skipped one.
    try fixture.ok(page.realm,
        \\globalThis.outer = document.createElement('div');
        \\outer.appendChild(document.createElement('a')).appendChild(document.createElement('b'));
        \\globalThis.verdict = (filter) => {
        \\  const walker = document.createTreeWalker(outer, 1, filter);
        \\  try { const node = walker.nextNode(); log.push(!node ? 'reject' : node.localName === 'a' ? 'accept' : 'skip'); }
        \\  catch (error) { log.push(error && error.name || String(error)); }
        \\  return logged();
        \\};
        \\'ok'
    );
    for (answers) |case| {
        inline for (.{
            "verdict((node) => node.localName === 'b' ? 1 : ({s}))",
            "verdict({{ acceptNode(node) {{ return node.localName === 'b' ? 1 : ({s}); }} }})",
        }) |call| {
            var source: [512]u8 = undefined;
            try fixture.expect(page.realm, try std.fmt.bufPrint(&source, call, .{case[0]}), case[1]);
        }
    }
}

test "evt657 r14: a traverser is active while its filter runs, and only then" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library);
    for ([_][]const u8{ "createTreeWalker", "createNodeIterator" }) |make| {
        var source: [1024]u8 = undefined;
        try fixture.expect(page.realm, try std.fmt.bufPrint(&source,
            \\(() => {{
            \\  let inside = false;
            \\  const traverser = document.{s}(root, 1, (node) => {{
            \\    if (inside) {{ log.push(thrown(() => traverser.nextNode())); inside = false; throw new RangeError('no'); }}
            \\    return node === root ? 2 : 1;
            \\  }});
            \\  log.push(traverser.nextNode().localName);
            \\  inside = true;
            \\  log.push(thrown(() => traverser.nextNode()), traverser.nextNode().localName);
            \\  return logged();
            \\}})()
        , .{make}), "a InvalidStateError RangeError b");
    }
}

test "evt657 r14: a filter of another realm is called in that realm" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm, library);
    try fixture.ok(frame,
        \\globalThis.seen = [];
        \\globalThis.plain = function (node) { seen.push(this === globalThis, node.nodeType); return 1; };
        \\globalThis.object = { acceptNode(node) { seen.push(this === object, node.nodeType); return { valueOf() { return 1; } }; } };
        \\globalThis.wrong = { acceptNode: 1 };
        \\'ok'
    );
    for ([_][]const u8{ "plain", "object", "wrong" }) |name| {
        const filter = try fixture.global(frame, name);
        defer @import("v8").ffi.v8_Global_Dispose(filter);
        try fixture.setGlobal(page.realm, name, filter);
    }
    try fixture.expect(page.realm, "names(walk(plain, 1))", "a b i");
    try fixture.expect(page.realm, "names(iterate(object, 1))", "div a b i");
    try fixture.expect(frame, "seen.join()", "true,1,true,1,true,1,true,1,true,1,true,1,true,1");
    try fixture.expect(page.realm, "let error; try { walk(wrong); } catch (e) { error = e; } [error.name, error instanceof TypeError].join()", "TypeError,false");
}
