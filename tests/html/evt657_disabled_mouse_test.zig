//! The press of a mouse on a disabled control (GitHub #1721): neither it nor its release, the click and the double click come to the control, and from what stands in
//! one they go no further up than below it. The pointer's own events do, and so does what a script makes. The rows are those of WPT's html/semantics/disabled-elements/
//! event-propagate-disabled.tentative.html, which Chrome 160, Firefox 162 and Safari 27.3 pass whole; the middle button is Chrome's and Safari's, Firefox sends nothing.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// heard(): each event since, by the name of its type, with the elements that heard it on its way up.
const setup =
    \\globalThis.log = []; const types = ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click', 'dblclick', 'auxclick'];
    \\globalThis.hear = (e) => { for (const type of types) e.addEventListener(type, () => { const last = log.at(-1), name = e.id || 'body'; if (last && last[0] === type) last.push(name); else log.push([type, name]); }); }; hear(document.body);
    \\globalThis.put = (markup) => { document.body.innerHTML = markup; log.length = 0; for (const e of document.body.querySelectorAll('[id]')) hear(e); };
    \\globalThis.heard = () => log.splice(0).map(([type, ...at]) => `${type} ${at.join(' ')}`).join(', ');
    \\customElements.define('my-control', class extends HTMLElement { static formAssociated = true; });
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},

    fn press(self: *Hand, id: []const u8, button: u3) !void {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const target = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        user_input.pointerMove(&self.mouse, target, .{});
        self.mouse.click_count = 1;
        user_input.pointerDown(&self.mouse, button, .{});
        user_input.pointerUp(&self.mouse, button, .{});
    }
};

const Row = struct { markup: []const u8, on: []const u8 = "a", button: u3 = 0, heard: []const u8 };

const pointer_alone = "pointerdown a body, pointerup a body";
const everything = "pointerdown a body, mousedown a body, pointerup a body, mouseup a body, click a body";

fn presses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var wrong: usize = 0;
    for ([_]Row{
        .{ .markup = "<input id=a>", .heard = everything },
        .{ .markup = "<input id=a disabled>", .heard = pointer_alone },
        .{ .markup = "<input id=a disabled type=checkbox>", .heard = pointer_alone },
        .{ .markup = "<button id=a disabled>x</button>", .heard = pointer_alone },
        .{ .markup = "<select id=a disabled></select>", .heard = pointer_alone },
        .{ .markup = "<textarea id=a disabled></textarea>", .heard = pointer_alone },
        .{ .markup = "<fieldset disabled><button id=a>x</button></fieldset>", .heard = pointer_alone },
        .{ .markup = "<fieldset disabled><legend><button id=a>x</button></legend></fieldset>", .heard = everything },
        .{ .markup = "<my-control id=a disabled>x</my-control>", .heard = pointer_alone },
        // A fieldset is no control itself, nor is another element with the attribute.
        .{ .markup = "<fieldset id=a disabled>x</fieldset>", .heard = everything },
        .{ .markup = "<p id=a disabled>x</p>", .heard = everything },
        // What stands in a control hears all of it, and the control nothing.
        .{ .markup = "<button id=b disabled><i id=a>x</i></button>", .heard = "pointerdown a b body, mousedown a, pointerup a b body, mouseup a, click a" },
        .{ .markup = "<button id=b><i id=a>x</i></button>", .heard = "pointerdown a b body, mousedown a b body, pointerup a b body, mouseup a b body, click a b body" },
        .{ .markup = "<my-control id=b disabled><i id=a>x</i></my-control>", .heard = "pointerdown a b body, mousedown a, pointerup a b body, mouseup a, click a" },
        // An option of a disabled select hears its press alone. (It has no attribute of its own.) A disabled one hears nothing, as in Chrome and WebKit.
        .{ .markup = "<select id=b size=4 disabled><option id=a>1<option>2</select>", .heard = "pointerdown a b body, mousedown a, pointerup a b body, mouseup a, click a" },
        .{ .markup = "<select id=b size=4><option id=a disabled>1<option>2</select>", .heard = "pointerdown a b body, pointerup a b body" },
        .{ .markup = "<select id=b size=4><optgroup disabled label=x><option id=a>1<option>2</optgroup></select>", .heard = "pointerdown a b body, pointerup a b body" },
        // The click of the middle button is another event.
        .{ .markup = "<button id=a disabled>x</button>", .button = 1, .heard = "pointerdown a body, pointerup a body, auxclick a body" },
        .{ .markup = "<button id=b disabled><i id=a>x</i></button>", .button = 1, .heard = "pointerdown a b body, mousedown a, pointerup a b body, mouseup a, auxclick a b body" },
    }) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "put(`{s}`)", .{row.markup});
        defer testing.allocator.free(source);
        try page.run(source);
        var hand: Hand = .{ .page = page };
        defer user_input.pointerGone(&hand.mouse);
        try hand.press(row.on, row.button);
        try page.settle();
        const got = try page.evaluate("heard()");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, row.heard, got)) continue;
        wrong += 1;
        std.debug.print("{s}, button {d}: \"{s}\", and not \"{s}\"\n", .{ row.markup, row.button, got, row.heard });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a disabled control hears no press, release or click of the user's, nor does what is above it (GitHub #1721)" {
    try helpers.onFreshThread(presses);
}

fn others() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // In a shadow tree the way up ends at a disabled control that holds its host, and composedPath() with it.
    try page.run("put('<button id=b disabled><div id=host></div></button>'); host.attachShadow({ mode: 'open' }).innerHTML = '<i>x</i>'; globalThis.inner = host.shadowRoot.firstChild; globalThis.paths = []; inner.addEventListener('mousedown', (e) => paths.push(e.composedPath().map((n) => n.id || n.localName || n.nodeName).join(' ')));");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const host = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("host"))) orelse return error.NoElement;
    const root = (try interfaces.Element.get_shadowRoot(host)) orelse return error.NoShadow;
    const inner = (try interfaces.Node.get_firstChild(root)) orelse return error.NoElement;
    var hand: Hand = .{ .page = page };
    defer user_input.pointerGone(&hand.mouse);
    user_input.pointerMove(&hand.mouse, inner, .{});
    user_input.pointerDown(&hand.mouse, 0, .{});
    user_input.pointerUp(&hand.mouse, 0, .{});
    try expect(page, "paths.join('; ')", "i #document-fragment host");
    try expect(page, "heard()", "pointerdown host b body, mousedown host, pointerup host b body, mouseup host, click host");
    // What a script makes and sends comes to a disabled control, and goes on up.
    try page.run("put('<button id=a disabled>x</button>'); for (const type of ['mousedown', 'mouseup', 'click']) a.dispatchEvent(new MouseEvent(type, { bubbles: true }));");
    try expect(page, "heard()", "mousedown a body, mouseup a body, click a body");
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "the way up ends below a disabled control from inside a shadow tree too, and never for an event that a script sends (GitHub #1721)" {
    try helpers.onFreshThread(others);
}
