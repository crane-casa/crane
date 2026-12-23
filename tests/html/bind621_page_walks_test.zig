//! Lane bind621 (GitHub #621): calls that walked the page and asked each of its nodes through its interfaces.
//!
//! In a page of 20,000 elements customElements.define() took 1.1 ms, most of a page's definitions made before it has one of the
//! elements (Chrome 160: some microseconds), and input.labels 0.4 ms at each read.
//!
//! - a definition whose name no element has is as long in a large page as in a small one, and one that some have finds them all,
//!   in shadow-including tree order, whatever their prefix, and no other;
//! - a control's labels are found by a walk that asks an element for its name, as getElementsByTagName's does.
const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

fn pageOf(fixture: *Fixture, others: usize) !void {
    var setup: [256]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&setup, "globalThis.made = document.createElement('div'); made.innerHTML = '<p>text</p>'.repeat({d}) + '<label for=i>name</label><input id=i>'; document.body.append(made); 'ok'", .{others}));
    try fixture.collect();
}

fn instructionsOf(fixture: *Fixture, source: []const u8) !u64 {
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk(source);
    return counter.read();
}

test "a definition that no element waits for is as long in a large page as in a small one" {
    const source = "for (let i = 0; i < 40; i++) customElements.define('x-' + i, class extends HTMLElement {}); 'ok'";
    var counts: [2]u64 = undefined;
    for ([_]usize{ 500, 10_000 }, &counts) |others, *count| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try pageOf(&fixture, others);
        count.* = try instructionsOf(&fixture, source);
    }
    errdefer std.debug.print("{d} instructions among 500 other elements, {d} among 10,000\n", .{ counts[0], counts[1] });
    try testing.expect(counts[1] < counts[0] * 3 / 2);
}

test "a control's labels are found by an element's name" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try pageOf(&fixture, 5_000);
    const labels = try instructionsOf(&fixture, "{ const input = document.getElementById('i'); let k = 0; for (let i = 0; i < 40; i++) k += input.labels.length; k === 40 ? 'ok' : 'k=' + k }");
    // A list of its own each time: one walk of the page.
    const names = try instructionsOf(&fixture, "{ let k = 0; for (let i = 0; i < 40; i++) k += made.getElementsByTagName('none-' + i).length; k === 0 ? 'ok' : 'k=' + k }");
    errdefer std.debug.print("{d} instructions for 40 reads of labels, {d} for 40 walks for a name\n", .{ labels, names });
    try testing.expect(labels < names * 2);
}

test "a definition upgrades the elements of its name in shadow-including tree order, and no other" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  const html = 'http://www.w3.org/1999/xhtml', order = [], bad = [];
        \\  document.body.innerHTML = '<x-a id=one><b></b><x-a id=four></x-a></x-a><div id=host><x-a id=seven></x-a></div><button is=x-b id=button></button><button id=plain></button><x-other id=other></x-other>';
        \\  const $ = (id) => document.getElementById(id);
        \\  const one = $('one').attachShadow({ mode: 'closed' }); one.innerHTML = '<i></i><x-a id=two><x-a id=three></x-a></x-a>';
        \\  const host = $('host').attachShadow({ mode: 'open' }); host.innerHTML = '<div id=inner></div>'; host.firstChild.attachShadow({ mode: 'open' }).innerHTML = '<x-a id=five></x-a>'; host.append(Object.assign(document.createElement('x-a'), { id: 'six' }));
        \\  const prefixed = document.createElementNS(html, 'p:x-a'); prefixed.id = 'eight'; document.body.append(prefixed);
        \\  const foreign = document.createElementNS('http://www.w3.org/2000/svg', 'x-a'); foreign.id = 'svg'; document.body.append(foreign);
        \\  const loose = document.createElement('x-a'); loose.id = 'loose';
        \\  class A extends HTMLElement { constructor() { super(); order.push(this.id); } }
        \\  customElements.define('x-a', A);
        \\  const said = order.join(); if (said !== 'one,two,three,four,five,six,seven,eight') bad.push(said);
        \\  if (loose instanceof A || foreign instanceof A || $('other') instanceof A) bad.push('another');
        \\  document.body.append(loose); if (!(loose instanceof A) || order.at(-1) !== 'loose') bad.push('one that came later');
        \\  class B extends HTMLButtonElement { constructor() { super(); order.push(this.id); } }
        \\  customElements.define('x-b', B, { extends: 'button' });
        \\  if (order.at(-1) !== 'button' || !($('button') instanceof B) || $('plain') instanceof B) bad.push('a button');
        \\  // A name whose last element went has none again, and then one more.
        \\  document.body.append(document.createElement('x-c')); document.body.lastChild.remove(); customElements.define('x-c', class extends HTMLElement { constructor() { super(); order.push('c'); } });
        \\  document.body.append(document.createElement('x-c')); if (order.at(-1) !== 'c') bad.push('a name again');
        \\  bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}
