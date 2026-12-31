//! An interface's template is made of its members' names as text (GitHub #2270): none becomes a handle of its own, and none is read back from the engine.
//!
//! - Guarded: an interface of many members is met with fewer handles made than it has members.
//! - Guarded: a member is what WebIDL 3.7.6 makes it: its functions' names and lengths, no prototype, and its property's flags.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const page_of = @import("evt657_page.zig");

fn handles() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "globals_created")) return c.value;
    return error.CounterMissing;
}

test "an interface is met with fewer handles than it has members" {
    var page = try page_of.Page.make();
    defer page.end();
    // What the script and its answer cost by themselves.
    try page_of.expect(page.realm, "String(document.createElement('div').hasAttribute('a'))", "false");
    const first = try handles();
    try page_of.expect(page.realm, "String(document.createElement('div').hasAttribute('b'))", "false");
    const second = try handles();
    try page_of.expect(page.realm, "String(document.createElement('video').hasAttribute('b'))", "false");
    const made = (try handles() - second) - (second - first);
    const answer = try engine.evaluateClassicScriptToString(page.realm, .{ .utf8 = "String([HTMLMediaElement, HTMLVideoElement].flatMap((i) => Object.getOwnPropertyNames(i.prototype)).length)" }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(answer);
    const members = try std.fmt.parseInt(i64, answer, 10);
    errdefer std.debug.print("{d} handles for {d} members\n", .{ made, members });
    try testing.expect(made < members);
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "an attribute's functions, an operation's and their properties are what WebIDL says" {
    var page = try page_of.Page.make();
    defer page.end();
    try page_of.expect(page.realm,
        \\(() => {
        \\  const say = (object, name) => {
        \\    const d = Object.getOwnPropertyDescriptor(object, name);
        \\    const f = (x) => typeof x === 'function' ? `${x.name}/${x.length}/${'prototype' in x}` : x;
        \\    return `${name}: ${f(d.get ?? d.value)} ${f(d.set)} ${d.writable} ${d.enumerable} ${d.configurable}`;
        \\  };
        \\  return [say(HTMLMediaElement.prototype, 'volume'), say(HTMLMediaElement.prototype, 'paused'), say(HTMLMediaElement.prototype, 'canPlayType'),
        \\    say(HTMLMediaElement.prototype, 'play'), say(NodeList.prototype, 'length'), say(new Event('x'), 'isTrusted'),
        \\    say(HTMLMediaElement, 'HAVE_METADATA'), say(HTMLMediaElement.prototype, 'HAVE_METADATA')].join('\n');
        \\})()
    ,
        \\volume: get volume/0/false set volume/1/false undefined true true
        \\paused: get paused/0/false undefined undefined true true
        \\canPlayType: canPlayType/1/false undefined true true true
        \\play: play/0/false undefined true true true
        \\length: get length/0/false undefined undefined true true
        \\isTrusted: get isTrusted/0/false undefined undefined true false
        \\HAVE_METADATA: 1 undefined false true false
        \\HAVE_METADATA: 1 undefined false true false
    );
}

test "each member of ten interfaces has the names, the lengths, the flags and the place of WebIDL" {
    var page = try page_of.Page.make();
    defer page.end();
    try page_of.expect(page.realm,
        \\(() => {
        \\  const wrong = [];
        \\  for (const I of [Node, Element, HTMLElement, HTMLInputElement, Document, Event, CSSStyleSheet, Range, Response, NodeList]) {
        \\    for (const name of Object.getOwnPropertyNames(I.prototype)) {
        \\      if (name === 'constructor') continue;
        \\      const d = Object.getOwnPropertyDescriptor(I.prototype, name), what = I.name + '.' + name;
        \\      if (d.get) {
        \\        if (d.get.name !== 'get ' + name || d.get.length !== 0 || 'prototype' in d.get || !d.enumerable || !d.configurable) wrong.push(what);
        \\        if (d.set && (d.set.name !== 'set ' + name || d.set.length !== 1 || 'prototype' in d.set)) wrong.push('set ' + what);
        \\      } else if (typeof d.value === 'function') {
        \\        if (d.value.name !== name || 'prototype' in d.value || !d.writable || !d.enumerable || !d.configurable) wrong.push(what);
        \\      }
        \\    }
        \\  }
        \\  const place = Object.getOwnPropertyNames(Node.prototype);
        \\  if (Node.prototype.insertBefore.length !== 2 || Node.prototype.normalize.length !== 0 || Element.prototype.setAttributeNS.length !== 3) wrong.push('lengths');
        \\  if (place.indexOf('nodeType') > place.indexOf('nodeName')) wrong.push('order');
        \\  const href = Object.getOwnPropertyDescriptor(new Event('x'), 'isTrusted');
        \\  if (href.get.name !== 'get isTrusted' || href.configurable || !href.enumerable) wrong.push('an unforgeable one');
        \\  return wrong.length ? wrong.join() : 'ok';
        \\})()
    , "ok");
}
