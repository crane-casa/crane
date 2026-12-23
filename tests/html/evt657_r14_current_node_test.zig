//! Lane evt657 round 14 (GitHub #785): a TreeWalker's currentNode is set by a direct member (engines/v8 direct_members.zig).
//!
//! A page that walks a tree with a cursor of its own - an editor, a template library that goes back to the node it marked -
//! sets it between two steps. The steps are direct members (sel667_walker_steps_test.zig), and their one input was still
//! written through the generic callback, twice Chrome's work.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

test "evt657 r14: a TreeWalker's currentNode is set by one direct write" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.walker = document.createTreeWalker(el); globalThis.apart = document.createElement('i'); globalThis.foreign = document.implementation.createHTMLDocument('').body; 'ok'");
    // The node it is at already, others of its tree, the document, one of another document's, one of no tree. From two of them
    // it goes on by the generic callback, for something may end there: from a document, and from a node that nothing but the
    // walker holds beside script.
    const nodes = .{ .{ "el", 1 }, .{ "span", 1 }, .{ "text", 1 }, .{ "document", 1 }, .{ "foreign", 0 }, .{ "el", 1 }, .{ "apart", 1 }, .{ "span", 0 }, .{ "el", 1 } };
    inline for (nodes) |node| {
        errdefer std.debug.print("currentNode = {s}\n", .{node[0]});
        const before = try fixture.counter("direct_writes");
        try fixture.expectOk("walker.currentNode = " ++ node[0] ++ "; walker.currentNode === " ++ node[0] ++ " ? 'ok' : 'another'");
        try testing.expectEqual(before + node[1], try fixture.counter("direct_writes"));
    }
    try fixture.expectOk("walker.currentNode = text; walker.nextNode() === el.childNodes[1] && walker.parentNode() === el ? 'ok' : 'elsewhere'");
}

test "evt657 r14: a TreeWalker's currentNode is any node, and nothing else" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(
            \\globalThis.walker = document.createTreeWalker(el);
            \\walker.currentNode = span;
            \\const thrown = [null, undefined, 1, 'span', {}, document.createRange(), new Proxy(span, {}), Object.create(span)].map((value) => { try { walker.currentNode = value; return 'nothing'; } catch (error) { return error.name; } });
            \\thrown.push(walker.currentNode === span);
            \\const setter = Object.getOwnPropertyDescriptor(TreeWalker.prototype, 'currentNode').set;
            \\for (const self of [{}, null, document, document.createNodeIterator(el)]) try { setter.call(self, span); thrown.push('nothing'); } catch (error) { thrown.push(error.name); }
            \\setter.call(walker, text); thrown.push(walker.currentNode === text);
            \\thrown.join() === [...Array(8).fill('TypeError'), true, ...Array(4).fill('TypeError'), true].join() ? 'ok' : thrown.join()
        );
        // Set from inside a filter, to the node it asks about and to another.
        try fixture.expectOk(
            \\const guided = document.createTreeWalker(el, -1, (node) => { guided.currentNode = node === span ? text : node; return 1; });
            \\guided.nextNode() === span && guided.currentNode === span ? 'ok' : 'elsewhere'
        );
        // What it lets go of, that nothing else holds, goes; what it is at stays.
        try fixture.expectOk("walker.currentNode = document.createElement('u').appendChild(document.createElement('s')); walker.currentNode.id = 'kept'; 'ok'");
        try fixture.collect();
        try fixture.expectOk("walker.currentNode.id === 'kept' && walker.parentNode().localName === 'u' ? 'ok' : 'gone'");
        try fixture.expectOk("for (let i = 0; i < 200; i++) walker.currentNode = document.createElement('p'); walker.currentNode = el; 'ok'");
        try fixture.collect();
        try fixture.expectOk("walker.currentNode === el && walker.firstChild() === span ? 'ok' : 'elsewhere'");
    }
}
