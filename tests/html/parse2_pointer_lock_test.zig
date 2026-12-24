//! The pointer lock (Pointer Lock 2.0; GitHub #1095): what a request answers, where a mouse's events go while the lock is held and what they
//! say, and what ends it. requestPointerLock() answered undefined and nothing followed.
//!
//! Headless Chrome 160 was asked the same over its own protocol on 2026-12-24. Two things are the specification's and not Chrome's: a
//! request's event comes before its promise is settled, and no boundary event is sent while the lock is held.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Weak = user_input.Weak;

/// Three boxes one below the other, each 100 px high, and two frames. `ask` tells what a request answers, and each event of a mouse its
/// target, its point, how far it went and its buttons.
const markup =
    \\document.body.style.margin = 0;
    \\document.body.innerHTML = '<style>div{height:100px}iframe{display:block;border:0;width:200px;height:50px}</style><div id=a></div><div id=b><p id=in style="margin:0">x</p></div><div id=c></div><iframe id=f></iframe><iframe id=g sandbox="allow-scripts allow-same-origin"></iframe>';
    \\globalThis.log = [];
    \\const name = e => e === null ? 'nothing' : e.id || e.localName;
    \\for (const t of ['mousemove', 'mousedown', 'mouseup', 'click', 'auxclick', 'wheel', 'mouseover', 'mouseout', 'mouseenter', 'mouseleave', 'pointermove', 'pointerdown', 'pointerup', 'pointerover', 'pointerout', 'lostpointercapture'])
    \\  addEventListener(t, e => { if (e.target.id) log.push(`${t} ${name(e.target)} ${e.clientX},${e.clientY} moved ${e.movementX},${e.movementY} buttons ${e.buttons}`); }, true);
    \\for (const d of [document, f.contentDocument, g.contentDocument]) for (const t of ['pointerlockchange', 'pointerlockerror'])
    \\  d.addEventListener(t, e => log.push(`${t === 'pointerlockchange' ? 'change' : 'error'}: ${name(d.pointerLockElement)}${d === document ? '' : ' in a frame'}${e.isTrusted && !e.bubbles && !e.cancelable && e.target === d ? '' : ', oddly'}`));
    \\globalThis.ask = (e, o) => { const p = e.requestPointerLock(o); if (Object.prototype.toString.call(p) !== '[object Promise]') return log.push('no promise'); p.then(v => log.push('granted ' + v + ', ' + name(document.pointerLockElement)), x => log.push(x.name)); };
;

const Test = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn open() !Test {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(markup);
        return .{ .page = page };
    }

    fn close(self: *Test) void {
        user_input.pointerGone(&self.mouse);
        self.page.close();
    }

    fn document(self: *Test) !*runtime.Instance {
        const context = self.page.browser.current_context orelse return error.NoPage;
        return context.document_instance orelse error.NoDocument;
    }

    /// The mouse goes to `x`, `y` of the page: what is there, or is said to be there, is asked of the page.
    fn move(self: *Test, x: f64, y: f64) !void {
        const root = (try interfaces.Document.get_documentElement(try self.document())) orelse return error.NoElement;
        self.mouse.place(.{ .origin = Weak.of(root), .x = x, .y = y, .from_viewport = true });
        const hit = html.pointer_point.elementAt(try self.document(), .{ .x = x, .y = y }) orelse root;
        user_input.pointerMove(&self.mouse, hit, .{});
    }

    fn click(self: *Test, button: u3) void {
        user_input.pointerDown(&self.mouse, button, .{});
        user_input.pointerUp(&self.mouse, button, .{});
    }

    fn escape(self: *Test) !void {
        user_input.keyDown(&self.keyboard, try self.document(), .{ .key = "Escape" }, .{});
        user_input.keyUp(&self.keyboard, try self.document(), .{ .key = "Escape" }, .{});
    }

    /// The user clicks on `a`, which gives the page an activation that nobody reads about.
    fn act(self: *Test) !void {
        try self.move(10, 10);
        self.click(0);
        try self.page.run("log.length = 0");
    }

    fn expect(self: *Test, want: []const u8) !void {
        try self.page.settle();
        const got = try self.page.evaluate("log.splice(0).join('\\n')");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }

    /// Runs `source`, and says what was logged by then and after.
    fn tell(self: *Test, source: []const u8, want: []const u8) !void {
        errdefer std.debug.print("after: {s}\n", .{source});
        try self.page.run(source);
        try self.expect(want);
    }
};

fn refusals() !void {
    var t: Test = try .open();
    defer t.close();
    // With no act of the user; each request has its own answer.
    try t.tell("ask(a); ask(a); log.push('asked, ' + name(document.pointerLockElement))",
        \\asked, nothing
        \\error: nothing
        \\NotAllowedError
        \\error: nothing
        \\NotAllowedError
    );
    try t.act();
    try t.tell("ask(document.createElement('div'))",
        \\error: nothing
        \\WrongDocumentError
    );
    try t.tell("ask(new DOMParser().parseFromString('<p>', 'text/html').body)", "WrongDocumentError");
    try t.tell("ask(document.implementation.createHTMLDocument('').body)", "WrongDocumentError");
    try t.tell("ask(g.contentDocument.body)",
        \\error: nothing in a frame
        \\SecurityError
    );
    // One that has gone by the time its turn comes.
    try t.tell("ask(c); c.remove()",
        \\error: nothing
        \\WrongDocumentError
    );
    try t.tell("const p = a.requestPointerLock(5); log.push(p instanceof Promise); p.catch(e => log.push(e.name))", "true\nTypeError");
    // The act counts for the page's other elements too, and is not used up.
    try t.tell("ask(a)",
        \\change: a
        \\granted undefined, a
    );
}

test "a pointer lock is refused with no act of the user, outside of a shown document and in a sandbox (GitHub #1095)" {
    try helpers.onFreshThread(refusals);
}

fn events() !void {
    var t: Test = try .open();
    defer t.close();
    try t.page.run("a.onclick = () => { a.onclick = null; b.setPointerCapture(1); log.length = 0; ask(b); }");
    try t.move(10, 20);
    t.click(0);
    // What had the pointer captured loses it (Pointer Events 4 8.5).
    try t.expect(
        \\change: b
        \\granted undefined, b
    );
    // Wherever the device goes, the target hears of it where the lock began.
    try t.move(30, 40);
    try t.move(35, 250);
    try t.expect(
        \\pointermove b 10,20 moved 20,20 buttons 0
        \\mousemove b 10,20 moved 20,20 buttons 0
        \\pointermove b 10,20 moved 5,210 buttons 0
        \\mousemove b 10,20 moved 5,210 buttons 0
    );
    t.click(0);
    t.click(1);
    try t.expect(
        \\pointerdown b 10,20 moved 0,0 buttons 1
        \\mousedown b 10,20 moved 0,0 buttons 1
        \\pointerup b 10,20 moved 0,0 buttons 0
        \\mouseup b 10,20 moved 0,0 buttons 0
        \\click b 10,20 moved 0,0 buttons 0
        \\pointerdown b 10,20 moved 0,0 buttons 4
        \\mousedown b 10,20 moved 0,0 buttons 4
        \\pointerup b 10,20 moved 0,0 buttons 0
        \\mouseup b 10,20 moved 0,0 buttons 0
        \\auxclick b 10,20 moved 0,0 buttons 0
    );
    user_input.pointerDown(&t.mouse, 0, .{});
    try t.page.run("log.length = 0");
    try t.move(36, 252);
    user_input.pointerUp(&t.mouse, 0, .{});
    try t.expect(
        \\pointermove b 10,20 moved 1,2 buttons 1
        \\mousemove b 10,20 moved 1,2 buttons 1
        \\pointerup b 10,20 moved 0,0 buttons 0
        \\mouseup b 10,20 moved 0,0 buttons 0
        \\click b 10,20 moved 0,0 buttons 0
    );
    const root = (try interfaces.Document.get_documentElement(try t.document())) orelse return error.NoElement;
    _ = user_input.wheel(&t.mouse, root, .{ .y = 10 }, .{});
    try t.expect("wheel b 10,20 moved 0,0 buttons 0");
    try t.tell("try { b.setPointerCapture(1); log.push('captured'); } catch (e) { log.push(e.name); }", "InvalidStateError");
    // Let go of, at once; the page's own event comes after. Then the pointer is where the device is.
    try t.tell("document.exitPointerLock(); document.exitPointerLock(); log.push('left, ' + name(document.pointerLockElement))",
        \\left, nothing
        \\change: nothing
    );
    try t.move(36, 240);
    try t.expect(
        \\pointerout a 36,240 moved 0,0 buttons 0
        \\pointerover c 36,240 moved 0,0 buttons 0
        \\mouseout a 36,240 moved 0,0 buttons 0
        \\mouseleave a 36,240 moved 0,0 buttons 0
        \\mouseover c 36,240 moved 0,0 buttons 0
        \\mouseenter c 36,240 moved 0,0 buttons 0
        \\pointermove c 36,240 moved 0,-12 buttons 0
        \\mousemove c 36,240 moved 0,-12 buttons 0
    );
}

test "while the pointer is locked every event of a mouse goes to the target, from where the lock began (GitHub #1095)" {
    try helpers.onFreshThread(events);
}

fn changes() !void {
    var t: Test = try .open();
    defer t.close();
    try t.act();
    try t.tell("ask(a); ask(a)",
        \\change: a
        \\granted undefined, a
        \\change: a
        \\granted undefined, a
    );
    try t.tell("ask(b); log.push(name(document.pointerLockElement))",
        \\a
        \\change: b
        \\granted undefined, b
    );
    try t.move(10, 210);
    try t.expect(
        \\pointermove b 10,10 moved 0,200 buttons 0
        \\mousemove b 10,10 moved 0,200 buttons 0
    );
    // Movements that no system has bent are the only ones that there are.
    try t.tell("ask(b, { unadjustedMovement: true })",
        \\change: b
        \\granted undefined, b
    );
    // Another document has to wait until it is let go of, and cannot let go of it.
    try t.page.run("f.contentDocument.body.innerHTML = '<p id=inner>x</p>'");
    try t.tell("ask(f.contentDocument.getElementById('inner'))",
        \\error: nothing in a frame
        \\InvalidStateError
    );
    try t.tell("f.contentDocument.exitPointerLock(); log.push(name(document.pointerLockElement))", "b");
    try t.tell("document.exitPointerLock()", "change: nothing");
    try t.tell("ask(f.contentDocument.getElementById('inner'))",
        \\change: inner in a frame
        \\granted undefined, nothing
    );
    try t.tell("document.exitPointerLock()", "");
    try t.tell("f.contentDocument.exitPointerLock()", "change: nothing in a frame");
    // In a shadow tree, each tree sees its own part.
    try t.tell("globalThis.root = c.attachShadow({ mode: 'open' }); root.innerHTML = '<b id=deep></b>'; ask(root.firstChild)",
        \\change: c
        \\granted undefined, c
    );
    try t.tell("log.push(name(root.pointerLockElement), name(document.pointerLockElement))",
        \\deep
        \\c
    );
}

test "the pointer lock goes from one element to another, and one document has it (GitHub #1095)" {
    try helpers.onFreshThread(changes);
}

fn ends() !void {
    var t: Test = try .open();
    defer t.close();
    // The document that has let go of it by itself may ask again with no act of the user, until the user takes it away.
    try t.act();
    try t.tell("ask(a)", "change: a\ngranted undefined, a");
    try t.tell("document.exitPointerLock()", "change: nothing");
    try t.escape();
    try t.page.run("globalThis.keys = []; for (const k of ['keydown', 'keyup']) addEventListener(k, e => keys.push(k + ' ' + e.key))");
    try t.tell("ask(b)", "change: b\ngranted undefined, b");
    // Escape is the user's, and the page does not see it.
    try t.escape();
    try t.expect("change: nothing");
    try t.tell("log.push(keys.join() || 'no keys')", "no keys");
    try t.escape();
    try t.tell("log.push(keys.join())", "keydown Escape,keyup Escape");
    // The target goes, or something around it, or the page moves it.
    for ([_][]const u8{ "document.getElementById('in').remove()", "document.getElementById('b').remove()", "document.body.append(document.getElementById('in'))" }) |away| {
        errdefer std.debug.print("by {s}\n", .{away});
        try t.page.run("for (const i of ['in', 'b']) document.getElementById(i)?.remove(); a.insertAdjacentHTML('afterend', '<div id=b><p id=in style=\"margin:0\">x</p></div>')");
        try t.act();
        try t.tell("ask(document.getElementById('in'))", "change: in\ngranted undefined, in");
        try t.page.run(away);
        try t.tell("log.push(name(document.pointerLockElement))", "nothing\nchange: nothing");
    }
    // Its frame goes, or shows another page: nobody is there to be told, and the lock is free.
    try t.act();
    try t.page.run("f.contentDocument.body.innerHTML = '<p id=inner>x</p>'");
    try t.tell("ask(f.contentDocument.getElementById('inner'))", "change: inner in a frame\ngranted undefined, nothing");
    try t.tell("f.remove()", "");
    try t.tell("ask(a)", "change: a\ngranted undefined, a");
}

test "a pointer lock ends by the page, by Escape, and with its target (GitHub #1095)" {
    try helpers.onFreshThread(ends);
}
