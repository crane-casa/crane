//! Lane bst598 (GitHub #766): CSSOM "update style attribute for" sets an element's style attribute to what its
//! declarations serialize to, and the text is made for its first reader, if it ever has one (dom.style.inline_style.Edit,
//! dom.element_data `ElementData.writeOut`). What script sees is held here: every reader of the attribute after a write
//! nobody had read, what the steps of the next change are given, and a selector that names the attribute. And what it is
//! for: a style written in a loop allocates nothing.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

const base_url = "https://bst598-first-write.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(allocator: std.mem.Allocator, source: []const u8) !Page {
        const browser = try Browser.init(allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, a block of its own, ToString'd.
    fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        const block = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{source});
        defer testing.allocator.free(block);
        const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = block }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, text);
    }

    /// Whether nobody has read the style attribute of the element `source` evaluates to since CSSOM changed it: its
    /// text is not made.
    fn waits(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const element = engine.convertToPlatformObject(self.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoElement;
        const view = dom.element_data.of(element) orelse return error.NoElement;
        return view.data.storedAt(view.indexOfLocal("style") orelse return error.NoStyleAttribute).?.value == .unwritten;
    }

    /// The engine's counter `name` (engine.diagnosticCounters).
    fn counter(self: Page, comptime name: []const u8) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |each| if (std.mem.eql(u8, each.name, name)) {
                    read.value = each.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(self.browser.getRealm() orelse return error.NoRealm, Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// `made(steps)` is a new element in the page, `steps` run on its style object: nothing has read its attribute.
const markup =
    \\<!doctype html><body><main id=main></main><svg id=drawing></svg>
    \\<script>
    \\  const made = (steps, name = 'p') => { const e = document.createElement(name); main.append(e); steps(e.style, e); return e; };
    \\  const red = (s) => { s.color = 'red'; };
    \\</script>
;

/// The page after its script used it: a modal dialog is open, a field in it has the focus, and an observer hears of the
/// document's changes - but of no style attribute's, whose text may wait still.
const used = markup ++
    \\<dialog id=dialog><input id=field></dialog>
    \\<script>
    \\  new MutationObserver(() => {}).observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'open'] });
    \\  dialog.showModal(); field.focus();
    \\</script>
;

/// The page with an observer of every change: each text is written at once, for its record.
const observed = markup ++
    \\<dialog id=dialog><input id=field></dialog>
    \\<script>
    \\  new MutationObserver(() => {}).observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeOldValue: true });
    \\  dialog.showModal(); field.focus();
    \\</script>
;

test "bst598 first write: whoever reads the attribute first reads the declarations' text" {
    for ([_]struct { []const u8, []const u8 }{ .{ "plain", markup }, .{ "used", used }, .{ "observed", observed } }) |of| {
        errdefer std.debug.print("the {s} page\n", .{of[0]});
        const page = try Page.open(testing.allocator, of[1]);
        defer page.close();
        try everyReader(page);
    }
}

fn everyReader(page: Page) !void {
    for ([_]struct { []const u8, []const u8 }{
        .{ "made(red).getAttribute('style')", "color: red;" },
        .{ "made(red).outerHTML", "<p style=\"color: red;\"></p>" },
        .{ "main.textContent = ''; made(red); main.innerHTML", "<p style=\"color: red;\"></p>" },
        .{ "made(red).attributes[0].value", "color: red;" },
        .{ "made(red).attributes.style.nodeValue", "color: red;" },
        .{ "made(red).getAttributeNode('style').textContent", "color: red;" },
        .{ "made(red).getAttributeNS(null, 'style')", "color: red;" },
        .{ "made(red).style.cssText", "color: red;" },
        .{ "new XMLSerializer().serializeToString(made(red))", "<p xmlns=\"http://www.w3.org/1999/xhtml\" style=\"color: red;\"></p>" },
        .{ "made(red).cloneNode().outerHTML", "<p style=\"color: red;\"></p>" },
        .{ "document.importNode(made(red), true).getAttribute('style')", "color: red;" },
        // In a tree that is copied: its element's list becomes the copy's too, and each has a text of its own after.
        .{ "main.textContent = ''; const e = made(red); const c = main.cloneNode(true); e.style.color = 'blue'; c.firstChild.style.left = '1px'; c.innerHTML + main.innerHTML", "<p style=\"color: red; left: 1px;\"></p><p style=\"color: blue;\"></p>" },
        .{ "main.textContent = ''; const e = made(red); const c = document.implementation.createHTMLDocument('').importNode(main, true); e.style.color = ''; c.innerHTML", "<p style=\"color: red;\"></p>" },
        .{ "document.implementation.createHTMLDocument('').adoptNode(made(red)).getAttribute('style')", "color: red;" },
        .{ "made(red).isEqualNode(made(red)) + ' ' + made(red).isEqualNode(made((s) => { s.color = 'blue'; }))", "true false" },
        // One of them read before, and one with its attributes in another order.
        .{ "((a, b, c) => { a.getAttribute('style'); a.id = b.id = 'x'; c.id = 'x'; c.style.color = 'red'; return a.isEqualNode(b) + ' ' + b.isEqualNode(a) + ' ' + c.isEqualNode(made(red)) + ' ' + b.isEqualNode(c); })(made(red), made(red), document.createElement('p'))", "true true false true" },
        .{ "made(red).matches('[style=\"color: red;\"]') + ' ' + made(red).matches('[style*=blue]') + ' ' + made(red).matches('[style]')", "true false true" },
        .{ "main.textContent = ''; made(red); main.querySelectorAll('[style^=\"color: r\"]').length", "1" },
        // An exact value, whose text nobody ever made: a query has a number for no such value, and must not say that no
        // element has it.
        .{ "main.textContent = ''; made((s) => { s.left = '101px'; }).matches('[style=\"left: 101px;\"]')", "true" },
        .{ "made((s) => { s.left = '102px'; }).closest('[style=\"left: 102px;\"]').localName", "p" },
        .{ "made((s) => { s.left = '103px'; }); main.querySelector('[style=\"left: 103px;\"]').localName", "p" },
        .{ "made((s) => { s.left = '104px'; }); document.querySelectorAll('[style=\"left: 104px;\"]').length", "1" },
        .{ "made((s) => { s.left = '105px'; }); document.querySelectorAll('i, [style=\"left: 105px;\"]').length", "1" },
        .{ "made((s) => { s.left = '106px'; }, 'b'); document.querySelectorAll('main > [style=\"left: 106px;\"], u').length", "1" },
        .{ "made((s) => { s.left = '107px'; }); document.querySelectorAll('[style=\"LEFT: 107px;\"]').length", "0" },
        .{ "main.textContent = ''; made(red); document.evaluate('string(//p/@style)', main, null, XPathResult.STRING_TYPE, null).stringValue", "color: red;" },
        // What there is of the attribute without its text.
        .{ "const e = made(red); [e.hasAttribute('style'), e.hasAttributes(), e.attributes.length, e.getAttributeNames(), e.attributes[0].name].join()", "true,true,1,style,style" },
        // Beside another attribute, and in the order they came.
        .{ "made((s, e) => { e.id = 'a'; s.color = 'red'; e.title = 'b'; }).outerHTML", "<p id=\"a\" style=\"color: red;\" title=\"b\"></p>" },
        // The other two families, and an element out of the document.
        .{ "const g = document.createElementNS('http://www.w3.org/2000/svg', 'g'); g.style.fill = 'red'; g.outerHTML", "<g style=\"fill: red;\"></g>" },
        .{ "const m = document.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi'); m.style.color = 'red'; m.outerHTML", "<mi style=\"color: red;\"></mi>" },
        // Every writer.
        .{ "made((s) => s.setProperty('left', '1px', 'important')).outerHTML", "<p style=\"left: 1px !important;\"></p>" },
        .{ "made((s) => { s.cssText = 'top: 2px; nope: 1'; }).outerHTML", "<p style=\"top: 2px;\"></p>" },
        .{ "made((s) => { s.cssFloat = 'left'; }).outerHTML", "<p style=\"float: left;\"></p>" },
        .{ "made((s, e) => { e.style = 'top: 3px'; }).outerHTML", "<p style=\"top: 3px;\"></p>" },
        .{ "made((s, e) => { e.attributeStyleMap.set('opacity', CSS.number(0.5)); }).outerHTML", "<p style=\"opacity: 0.5;\"></p>" },
        .{ "made((s) => { s.margin = '1px 2px'; s.setProperty('--x', ' y '); s.setProperty('--\\u{e9}', '1'); }).outerHTML", "<p style=\"margin: 1px 2px; --x: y; --\u{e9}: 1;\"></p>" },
        .{ "made((s) => { s.color = 'red'; s.removeProperty('color'); }).outerHTML", "<p style=\"\"></p>" },
        .{ "made((s) => { s.color = 'red'; s.color = ''; }).getAttribute('style') === ''", "true" },
        // A write that changes nothing makes no attribute.
        .{ "made((s) => { s.color = 'nope'; s.removeProperty('left'); }).hasAttribute('style')", "false" },
    }) |row| try page.expectText(row[0], row[1]);
}

fn aFocusedFieldAndAnOpenDialog() !void {
    // What a write of theirs does beside its attribute: the field out of the rendering loses the focus at the next one,
    // whether an observer has the text written or nobody does.
    for ([_]struct { []const u8, []const u8 }{ .{ "used", used }, .{ "observed", observed } }) |of| {
        errdefer std.debug.print("the {s} page\n", .{of[0]});
        const page = try Page.open(testing.allocator, of[1]);
        defer page.close();
        for ([_]struct { []const u8, []const u8 }{
            .{ "field.style.color = 'red'; [document.activeElement === field, getComputedStyle(field).color, field.outerHTML].join()", "true,rgb(255, 0, 0),<input id=\"field\" style=\"color: red;\">" },
            .{ "dialog.style.left = '1px'; [dialog.matches(':modal'), getComputedStyle(dialog).left, dialog.getAttribute('style')].join()", "true,1px,left: 1px;" },
            .{ "field.style.display = 'none'; getComputedStyle(field).display", "none" },
        }) |row| try page.expectText(row[0], row[1]);
        try page.run("globalThis.after = ''; requestAnimationFrame(() => requestAnimationFrame(() => { after = document.activeElement.localName; }));");
        try loop_settle.settle(page.browser);
        try page.expectText("after", "body");
        try page.expectText("dialog.close(); [dialog.open, dialog.style.cssText].join()", "false,left: 1px;");
    }
}

test "bst598 first write: a focused field and an open dialog are styled as any element is" {
    try helpers.onFreshThread(aFocusedFieldAndAnOpenDialog);
}

test "bst598 first write: reads and writes in any order see the last value" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    for ([_]struct { []const u8, []const u8 }{
        .{ "const e = made(red); const out = [e.getAttribute('style')]; e.style.left = '1px'; e.style.left = '2px'; out.push(e.getAttribute('style'), e.getAttribute('style')); e.style.color = ''; out.push(e.getAttribute('style')); out.join('|')", "color: red;|color: red; left: 2px;|color: red; left: 2px;|left: 2px;" },
        // An Attr node reads what its element's attribute is now.
        .{ "const e = made(red); const a = e.getAttributeNode('style'); const out = [a.value]; e.style.color = 'blue'; out.push(a.value); a.value = 'top: 1px'; out.push(e.style.cssText, e.style.color); out.join('|')", "color: red;|color: blue;|top: 1px;|" },
        // Changes from the other side.
        .{ "const e = made(red); e.setAttribute('style', 'left: 1px'); e.style.top = '2px'; e.outerHTML", "<p style=\"left: 1px; top: 2px;\"></p>" },
        .{ "const e = made(red); e.removeAttribute('style'); [e.hasAttribute('style'), e.style.length, e.style.color === ''].join()", "false,0,true" },
        .{ "const e = made(red); [e.toggleAttribute('style'), e.style.length, e.toggleAttribute('style'), e.outerHTML].join()", "false,0,true,<p style=\"\"></p>" },
        .{ "const e = made(red); e.removeAttributeNode(e.getAttributeNode('style')).value + e.style.length", "color: red;0" },
        .{ "const e = made(red); const a = document.createAttribute('style'); a.value = 'left: 3px'; const old = e.setAttributeNode(a); [old.value, e.style.cssText].join('|')", "color: red;|left: 3px;" },
        // A copy is of the value then, and each goes its own way.
        .{ "const e = made(red); const c = e.cloneNode(); c.style.color = 'blue'; const d = c.cloneNode(); e.style.left = '1px'; [e, c, d].map((n) => n.getAttribute('style')).join('|')", "color: red; left: 1px;|color: blue;|color: blue;" },
        .{ "const e = made(red); e.style.color = 'red'; e.style.color = 'blue'; e.style.color = 'red'; e.getAttribute('style')", "color: red;" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "bst598 first write: a value in any form is set as its property's grammar reads it" {
    const forms = "const e = made(() => {}); const forms = (name, values) => values.map((v) => { e.style[name] = ''; e.style[name] = v; return e.style[name]; }).join('|'); ";
    for ([_][]const u8{ markup, markup["<!doctype html>".len..] }, [_][]const u8{ "", "5px" }) |source, unitless| {
        const page = try Page.open(testing.allocator, source);
        defer page.close();
        for ([_]struct { []const u8, []const u8 }{
            .{ "forms('left', ['10px', '10PX', '1.50px', '+3px', '.5em', '0', '-1e1px', ' 7px ', '7 px', 'auto', 'AUTO', 'calc(1px + 1px)', 'inherit', '3foo'])", "10px|10px|1.5px|3px|0.5em|0px|-10px|7px||auto|auto|calc(2px)|inherit|" },
            .{ "forms('width', ['50%', '-1px', 'min-content', '1.25rem'])", "50%||min-content|1.25rem" },
            .{ "forms('opacity', ['0.5', '2', '-1', '.25', '1e-1', 'a', '1px'])", "0.5|2|-1|0.25|0.1||" },
            .{ "forms('zIndex', ['3', '-4', '1.5', 'auto', '99999999999'])", "3|-4||auto|2147483647" },
            .{ "forms('color', ['red', 'RED', '#0AF', '#00aaff33', 'transparent', 'currentcolor', 'CurrentColor', 'canvastext', 'rgb(1, 2, 3)', '#12345', 'nope'])", "red|red|rgb(0, 170, 255)|rgba(0, 170, 255, 0.2)|transparent|currentcolor|currentcolor|canvastext|rgb(1, 2, 3)||" },
            .{ "forms('display', ['none', 'block', 'inline-block', 'list-item', 'BLOCK', 'inline flow-root', 'bogus'])", "none|block|inline-block|list-item|block|inline-block|" },
            .{ "forms('transform', ['translate(10px, 2px)', 'TRANSLATE(10px,2px)', 'translate(1em)', 'translate(10px', 'scale(50%)', 'rotate(0)', 'rotate(5)', 'none', 'translateX(calc(1px + 1px)) scale(2)', 'matrix(1,0,0,1,5,6)', 'translate3d(1px, 2px, 0) rotate(-1.5deg)'])", "translate(10px, 2px)|translate(10px, 2px)|translate(1em)|translate(10px)|scale(0.5)|rotate(0deg)||none|translateX(calc(2px)) scale(2)|matrix(1, 0, 0, 1, 5, 6)|translate3d(1px, 2px, 0px) rotate(-1.5deg)" },
            .{ "forms('backgroundColor', ['rgb(1, 2, 3)', 'rgba(1, 2, 3, 0.5)', 'rgb(1 2 3 / 50%)', 'rgb(10%, 20%, 30%)', 'rgb(300, -5, 1.5)', 'hsl(120, 50%, 50%)', 'hsl(120deg 50 50 / 0.25)', 'rgb(1, 2%, 3)', 'rgb(1, 2)', 'RGB(1,2,3)'])", "rgb(1, 2, 3)|rgba(1, 2, 3, 0.5)|rgba(1, 2, 3, 0.5)|rgb(26, 51, 77)|rgb(255, 0, 2)|rgb(64, 191, 64)|rgba(64, 191, 64, 0.25)|||rgb(1, 2, 3)" },
            .{ "forms('margin', ['1px 2px', '0 auto', '1px 2px 3px', '1px inherit', '-1em', '1px 1px 1px 1px', 'inherit', '1px, 2px', '1px calc(1px + 1px)'])", "1px 2px|0px auto|1px 2px 3px||-1em|1px|inherit||1px calc(2px)" },
            .{ "forms('border', ['1px solid red', 'red solid', '1px solid rgba(0, 0, 0, 0.5)', '1px solid red blue', 'thin nope', '1px solid RED'])", "1px solid red|solid red|1px solid rgba(0, 0, 0, 0.5)|||1px solid red" },
            // Numbers and booleans, by their texts.
            .{ "forms('opacity', [0.5, 1, 0, -0, 0.1 + 0.2, 1e-7, NaN, Infinity, true])", "0.5|1|0|0|0.3|0|||" },
            .{ "forms('zIndex', [3, -4, 1.5, 2 ** 31, 1e21])", "3|-4||2147483647|" },
            .{ "forms('lineHeight', [1.5, 2]) + forms('left', [0, false])", "1.5|20px|" },
        }) |row| {
            const script = try std.mem.concat(testing.allocator, u8, &.{ forms, row[0] });
            defer testing.allocator.free(script);
            try page.expectText(script, row[1]);
        }
        try page.expectText(forms ++ "forms('width', ['5'])", unitless);
        try page.expectText(forms ++ "forms('width', [5])", unitless);
        // The same value again is no change: it makes no text wait.
        try page.expectText("const e = made((s) => { s.left = '1px'; }); e.getAttribute('style'); e.style.left = '1px'; globalThis.same = e; e.getAttribute('style')", "left: 1px;");
        try page.run("same.style.left = '1px'; same.style.setProperty('left', '1px');");
        try testing.expect(!try page.waits("same"));
        try page.run("same.style.setProperty('left', '2px');");
        try testing.expect(try page.waits("same"));
        // By its name, and with a priority, which a plain write takes away.
        try page.expectText("const e = made((s) => { s.setProperty('left', '1px', 'important'); s.setProperty('LEFT', '2px'); s.setProperty('top', '3px', 'nope'); }); e.getAttribute('style') + e.style.getPropertyPriority('left')", "left: 2px;");
        // A custom property's value, a token or many.
        try page.expectText("const e = made(() => {}); ['a', ' 1px ', '#fff', 'inherit', 'INHERIT', 'a b', ' { a: (b) } ', 'a;b', 'a)', '!x', 'var(--y, 1px)', 'url(x)', '/* c */ d /* e */'].map((v) => { e.style.removeProperty('--x'); e.style.setProperty('--x', v); return e.style.getPropertyValue('--x'); }).join('|')", "a|1px|#fff|inherit|inherit|a b|{ a: (b) }||||var(--y, 1px)|url(x)|d");
    }
}

fn stepsAreGivenTheText() !void {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    // An observer made after a write nobody read: the old value of the next change is that write's.
    try page.run(
        \\globalThis.e = made(red);
        \\globalThis.seen = [];
        \\const observer = new MutationObserver((records) => { for (const r of records) seen.push(r.attributeName + ':' + r.oldValue + '>' + r.target.getAttribute('style')); });
        \\observer.observe(e, { attributes: true, attributeOldValue: true });
        \\e.style.color = 'blue';
    );
    try loop_settle.settle(page.browser);
    try page.expectText("seen.join('|')", "style:color: red;>color: blue;");
    try page.run("seen.length = 0; e.style.left = '1px'; e.style.color = ''; e.removeAttribute('style');");
    try loop_settle.settle(page.browser);
    try page.expectText("seen.join('|')", "style:color: blue;>null|style:color: blue; left: 1px;>null|style:left: 1px;>null");
}

test "bst598 first write: a style attribute that script sets is its declarations each time, and a policy that has a say is asked each time" {
    const writes =
        \\const out = []; const say = (e) => out.push(e.getAttribute('style') + '>' + e.style.cssText + '>' + getComputedStyle(e).color);
        \\const e = document.createElement('p'); main.append(e);
        \\for (const v of ['color: red', 'color: blue; left: 1px', '', 'nonsense', 'color: RED']) { e.setAttribute('style', v); say(e); }
        \\e.style.color = 'green'; e.setAttribute('style', 'top: 1px'); say(e);
        \\e.toggleAttribute('style'); say(e); e.toggleAttribute('style'); say(e);
        \\e.setAttribute('STYLE', 'color: blue'); say(e); e.removeAttribute('style'); say(e);
        \\out.join('|')
    ;
    {
        const page = try Page.open(testing.allocator, markup);
        defer page.close();
        try page.expectText(writes, "color: red>color: red;>rgb(255, 0, 0)|color: blue; left: 1px>color: blue; left: 1px;>rgb(0, 0, 255)|>>rgb(0, 0, 0)|nonsense>>rgb(0, 0, 0)|color: RED>color: red;>rgb(255, 0, 0)|top: 1px>top: 1px;>rgb(0, 0, 0)|null>>rgb(0, 0, 0)|>>rgb(0, 0, 0)|color: blue>color: blue;>rgb(0, 0, 255)|null>>rgb(0, 0, 0)");
    }
    const page = try Page.open(testing.allocator, "<!doctype html><meta http-equiv=content-security-policy content=\"style-src 'none'\">" ++ markup);
    defer page.close();
    // The attribute has each value, and none of them applies.
    try page.expectText(writes, "color: red>>rgb(0, 0, 0)|color: blue; left: 1px>>rgb(0, 0, 0)|>>rgb(0, 0, 0)|nonsense>>rgb(0, 0, 0)|color: RED>>rgb(0, 0, 0)|top: 1px>>rgb(0, 0, 0)|null>>rgb(0, 0, 0)|>>rgb(0, 0, 0)|color: blue>>rgb(0, 0, 0)|null>>rgb(0, 0, 0)");
}

test "bst598 first write: a mutation record has the value a write nobody had read left" {
    try helpers.onFreshThread(stepsAreGivenTheText);
}

test "bst598 first write: a custom element's reaction is given both values, an upgraded one's the value then" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\const X = class extends HTMLElement { static observedAttributes = ['style']; attributeChangedCallback(name, before, after) { log.push(before + '>' + after); } };
        \\globalThis.early = made(red, 'x-w');
        \\customElements.define('x-w', X);
    );
    // The upgrade enqueues each attribute with its value.
    try page.expectText("log.join('|')", "null>color: red;");
    try page.expectText("log.length = 0; early.style.color = 'blue'; early.style.left = '1px'; log.join('|')", "color: red;>color: blue;|color: blue;>color: blue; left: 1px;");
    try page.expectText("log.length = 0; const late = document.createElement('x-w'); late.style.top = '1px'; log.join('|') + ' ' + late.outerHTML", "null>top: 1px; <x-w style=\"top: 1px;\"></x-w>");
}

test "bst598 first write: a style sheet that names the attribute sees each write" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run(
        \\document.head.appendChild(document.createElement('style')).textContent =
        \\  '[style] { font-weight: 700 } [style*="blue"] { font-style: italic } [style*="left"] + p { text-indent: 7px } [style="top: 108px;"] { text-indent: 9px }';
        \\globalThis.weight = (n) => { const cs = getComputedStyle(n); return [cs.color, cs.fontWeight, cs.fontStyle].join(' '); };
    );
    for ([_]struct { []const u8, []const u8 }{
        .{ "main.textContent = ''; globalThis.a = made(() => {}); globalThis.b = made(() => {}); weight(a)", "rgb(0, 0, 0) 400 normal" },
        .{ "a.style.color = 'red'; weight(a)", "rgb(255, 0, 0) 700 normal" },
        .{ "a.style.color = 'blue'; weight(a)", "rgb(0, 0, 255) 700 italic" },
        .{ "getComputedStyle(b).textIndent", "0px" },
        .{ "a.style.left = '1px'; getComputedStyle(b).textIndent", "7px" },
        .{ "a.style.left = ''; a.style.color = 'red'; getComputedStyle(b).textIndent + ' ' + weight(a)", "0px rgb(255, 0, 0) 700 normal" },
        .{ "a.removeAttribute('style'); weight(a)", "rgb(0, 0, 0) 400 normal" },
        // An exact value nobody had made the text of.
        .{ "a.style.top = '108px'; getComputedStyle(a).textIndent", "9px" },
        .{ "a.style.top = '109px'; getComputedStyle(a).textIndent + ' ' + a.getAttribute('style')", "0px top: 109px;" },
        // One written before it is in the document.
        .{ "const n = document.createElement('p'); n.style.color = 'blue'; main.append(n); weight(n)", "rgb(0, 0, 255) 700 italic" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "bst598 first write: elements that differ in a text nobody made are matched each by its own" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    // Rows alike but for what script wrote in their style attributes, resolved in one pass, where the rules that matched
    // one element are another's of the same path (dom.style.match_sharing): a rule names the attribute of the row, and
    // one of the row before.
    try page.run(
        \\document.head.appendChild(document.createElement('style')).textContent =
        \\  'p b { color: rgb(1, 2, 3) } p i { margin: 1px } [style*="left: 7px"] > b { font-weight: 200 } [style*="left: 7px"] + p i { text-indent: 3px } [style="left: 9px;"] { text-indent: 5px }';
        \\globalThis.rows = Array.from({ length: 200 }, () => { const p = document.createElement('p'); p.innerHTML = '<b>x</b><i>y</i>'; main.append(p); return p; });
        \\globalThis.read = () => rows.map((p, n) => [getComputedStyle(p.firstChild).fontWeight, getComputedStyle(p.lastChild).textIndent].join(' ')).reduce((all, one, n) => (one === '700 0px' ? all : [...all, n + ': ' + one]), []).join(', ');
    );
    try page.expectText("read()", "");
    try page.expectText("rows.forEach((p, n) => { p.style.left = (n % 100) + 'px'; }); read()", "7: 200 0px, 8: 700 3px, 9: 700 5px, 107: 200 0px, 108: 700 3px, 109: 700 5px");
    try page.expectText("rows.forEach((p, n) => { p.style.left = (n % 100 + 1) + 'px'; }); read()", "6: 200 0px, 7: 700 3px, 8: 700 5px, 106: 200 0px, 107: 700 3px, 108: 700 5px");
}

test "bst598 first write: a style that is resolved, a layout, and every read that asks for names alone leave the text to its first reader" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run(
        \\document.head.appendChild(document.createElement('style')).textContent = '.on { margin: 1px } #x { padding: 1px } p[title] { text-indent: 1px } .on::before { content: attr(data-a) }';
        \\// Elements whose other attributes give declarations too, or are read by a rule.
        \\globalThis.kinds = [['p'], ['td', 'width', '5'], ['body', 'text', 'red'], ['font', 'size', '5'], ['img', 'width', '5'], ['hr', 'size', '5'], ['input', 'value', 'v'], ['a', 'href', '#'], ['rect', 'fill', 'red']].map(([name, attribute, value]) => {
        \\  const e = name === 'rect' ? document.createElementNS('http://www.w3.org/2000/svg', name) : document.createElement(name);
        \\  (name === 'rect' ? drawing : main).append(e);
        \\  if (attribute) e.setAttribute(attribute, value);
        \\  e.setAttribute('class', 'on'); e.setAttribute('title', 't'); e.dataset.a = '1';
        \\  return e;
        \\});
    );
    // Resolved once with no style attribute, so that each read below resolves again for the write before it.
    try page.run("for (const e of kinds) getComputedStyle(e).color;");
    for ([_][]const u8{
        "e.style.color = 'blue'; getComputedStyle(e).color;",
        "e.style.left = '1px'; void e.getBoundingClientRect().left; void main.innerText;",
        "e.style.left = '2px'; e.id = 'x'; e.className = 'on more'; getComputedStyle(e).paddingLeft; getComputedStyle(e, '::before').content; e.removeAttribute('id');",
        "e.style.top = '2px'; e.matches('.on[title]'); document.querySelectorAll('.on, [title=t], [*|title]').length;",
        "e.style.top = '3px'; e.getAttributeNames(); Object.keys(e.dataset); e.hasAttribute('style'); e.hasAttributes(); e.getAttribute('class');",
    }) |steps| for (0..9) |kind| {
        errdefer std.debug.print("{s}\nof kinds[{d}]\n", .{ steps, kind });
        const source = try std.fmt.allocPrint(testing.allocator, "{{ const e = kinds[{d}]; {s} }}", .{ kind, steps });
        defer testing.allocator.free(source);
        try page.run(source);
        var name: [16]u8 = undefined;
        try testing.expect(try page.waits(try std.fmt.bufPrint(&name, "kinds[{d}]", .{kind})));
    };
    for (0..9) |kind| {
        var name: [64]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&name, "kinds[{d}].getAttribute('style')", .{kind}), "color: blue; left: 2px; top: 3px;");
        try testing.expect(!try page.waits(try std.fmt.bufPrint(&name, "kinds[{d}]", .{kind})));
    }
}

fn aWriteNobodyReadsAllocatesNothing() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator(), markup);
    defer page.close();
    // An observer of other changes asks for no text.
    try page.run("new MutationObserver(() => {}).observe(document.body, { subtree: true, childList: true, attributes: true, attributeFilter: ['class'] });");
    try page.run("globalThis.e = made(red); globalThis.values = ['1px', '2px', '3px', 'auto']; for (let i = 0; i < 40; i++) { e.style.left = values[i % 4]; e.style.color = i % 2 ? 'red' : 'blue'; }");
    const before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { e.style.left = values[i % 4]; e.style.color = i % 2 ? 'red' : 'blue'; }");
    const written = counting.allocations.load(.acquire) - before;
    const again = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { values[i % 4]; i % 2 ? 'red' : 'blue'; }");
    const other = counting.allocations.load(.acquire) - again;
    errdefer std.debug.print("2,000 writes: {d} allocations; a loop that writes nothing: {d}\n", .{ written, other });
    try testing.expect(written <= other + 20);
    try page.expectText("e.getAttribute('style')", "color: red; left: auto;");
    // Nor does a color of numbers, a shorthand of plain parts or a number: what an animation writes at each frame.
    const numbers = "e.style.backgroundColor = i % 2 ? 'rgb(1, 2, 3)' : 'rgba(4, 5, 6, 0.5)'; e.style.margin = i % 2 ? '1px 2px' : '0 auto'; e.style.opacity = i % 2 ? 0.5 : 1;";
    try page.run("for (let i = 0; i < 40; i++) { " ++ numbers ++ " }");
    const numbers_before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { " ++ numbers ++ " }");
    const numbers_written = counting.allocations.load(.acquire) - numbers_before;
    errdefer std.debug.print("3,000 writes of numbers: {d} allocations\n", .{numbers_written});
    try testing.expect(numbers_written <= other + 20);
    // A transform takes the block of its list, however many functions it has.
    const transforms = "e.style.transform = i % 2 ? 'translate(1px, 2px)' : 'translate3d(3px, 4px, 0) scale(2)';";
    try page.run("for (let i = 0; i < 40; i++) { " ++ transforms ++ " }");
    const transforms_before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { " ++ transforms ++ " }");
    const transforms_written = counting.allocations.load(.acquire) - transforms_before;
    errdefer std.debug.print("1,000 writes of a transform: {d} allocations\n", .{transforms_written});
    try testing.expect(transforms_written <= 1000 + other + 20);
    try page.expectText("e.getAttribute('style')", "color: red; left: auto; background-color: rgb(1, 2, 3); margin: 1px 2px; opacity: 0.5; transform: translate(1px, 2px);");
}

test "bst598 first write: a style written again and again allocates nothing while nobody reads the attribute" {
    try helpers.onFreshThread(aWriteNobodyReadsAllocatesNothing);
}

fn aWholeTextTakesNoMemory() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator(), markup);
    defer page.close();
    const text = "e.style.cssText = i % 2 ? 'left: 10px; color: red; margin: 1px' : 'left: 20px; color: rgb(1, 2, 3)';";
    // The block's own list has room for all of them from the first few writes on.
    try page.run("globalThis.e = made(red); for (let i = 0; i < 40; i++) { " ++ text ++ " }");
    const before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { " ++ text ++ " }");
    const written = counting.allocations.load(.acquire) - before;
    const again = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 1000; i++) { i % 2 ? 'left: 10px' : 'left: 20px'; }");
    const other = counting.allocations.load(.acquire) - again;
    errdefer std.debug.print("1,000 style texts: {d} allocations; a loop that writes nothing: {d}\n", .{ written, other });
    try testing.expect(written <= other + 20);
    try page.expectText("e.getAttribute('style')", "left: 10px; color: red; margin: 1px;");
}

test "bst598 first write: a whole style text whose values are plain takes no memory, written again and again" {
    try helpers.onFreshThread(aWholeTextTakesNoMemory);
}

test "bst598 first write: a style text is what its declarations say, however it is written" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    // Each as cssText and as the attribute, on an element that had a style and on one that had none. A Debug build compares each that is
    // read at one look with what its tokens declare.
    for ([_]struct { []const u8, []const u8 }{
        .{ "left: 1px; color: red", "left: 1px; color: red;" },
        .{ "COLOR : RED ;; Left:1PX", "color: red; left: 1px;" },
        .{ "color: rgb(1, 2, 3); transform: translate(1px, 2px) scale(2)", "color: rgb(1, 2, 3); transform: translate(1px, 2px) scale(2);" },
        .{ "left: 1px !important; left: 2px; top: 3px", "left: 1px !important; top: 3px;" },
        .{ "left: 1px; left: 2px !important", "left: 2px !important;" },
        .{ "margin: 1px 2px; margin-left: 3px", "margin: 1px 2px 1px 3px;" },
        .{ "color red; left: 1px; : 3px; top", "left: 1px;" },
        // A `;` in a block ends nothing, and one that is not closed takes the rest.
        .{ "left: 1px; (a; color: red", "left: 1px;" },
        .{ "left: 1px; (a; b) c; color: red", "left: 1px; color: red;" },
        .{ "left: calc(1px; color: red", "" },
        .{ "left: 1px); color: red", "color: red;" },
        .{ "left: 1px; ) color: red; top: 2px", "left: 1px; top: 2px;" },
        .{ "color: rgb(1, 2, 3; left: 1px", "" },
        .{ "left: 5; color: nonsense; top: 1px", "top: 1px;" },
        .{ "--x: 1; left: 1px", "--x: 1; left: 1px;" },
        .{ "left: 1px /* a; b */; color: red", "left: 1px; color: red;" },
        .{ "font-family: \"a;b\", serif; left: 1px", "font-family: \"a;b\", serif; left: 1px;" },
        .{ "border: 1px solid red; border-radius: 2px", "border: 1px solid red; border-radius: 2px;" },
        .{ "left: 1px; top: 2px; width: 3px; height: 4px; color: red; opacity: 0.5; z-index: 7", "left: 1px; top: 2px; width: 3px; height: 4px; color: red; opacity: 0.5; z-index: 7;" },
        .{ "transition: left 1s; animation-name: a", "transition: left 1s; animation-name: a;" },
        .{ "", "" },
        .{ " ; ", "" },
    }) |of| {
        var source: [512]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&source,
            \\const text = '{s}', e = made(red), n = made(() => {{}}), a = made(red), b = made(() => {{}});
            \\e.style.cssText = text; n.style.cssText = text; a.setAttribute('style', text); b.setAttribute('style', text);
            \\const all = [e, n, a, b].map((x) => x.style.cssText); all.every((x) => x === all[0]) ? all[0] : JSON.stringify(all)
        , .{of[0]}), of[1]);
    }
}

/// How many allocations the end of 200 elements takes that `script` made and let go of.
fn allocationsOfTheEnd(page: Page, counting: *Counting, comptime script: []const u8) !usize {
    try page.run("(() => { for (let i = 0; i < 200; i++) { " ++ script ++ " } })(); main.textContent = '';");
    const before = counting.allocations.load(.acquire);
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    return counting.allocations.load(.acquire) - before;
}

fn theDeadHaveNoTextMade() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator(), markup);
    defer page.close();
    // Each has a value of its own. One group's was read while the elements lived, the other's never.
    const read = try allocationsOfTheEnd(page, &counting, "made((s) => { s.left = i + 'px'; }).getAttribute('style');");
    const unread = try allocationsOfTheEnd(page, &counting, "made((s) => { s.top = i + 'px'; });");
    errdefer std.debug.print("the end of 200 styled elements: {d} allocations; of 200 whose attribute was read before: {d}\n", .{ unread, read });
    try testing.expect(unread <= read + 20);
}

test "bst598 first write: an element that nobody has any more has no text made for its style attribute" {
    try helpers.onFreshThread(theDeadHaveNoTextMade);
}

test "bst598 first write: a property set with a String or a Number takes the short way in, and any other value the usual one" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run("globalThis.e = made(() => {}); globalThis.s = e.style;");
    const before = try page.counter("kept_property_writes");
    try page.run("for (let i = 0; i < 10; i++) { s.left = i + 'px'; s['background-color'] = 'blue'; }");
    try testing.expectEqual(before + 20, try page.counter("kept_property_writes"));
    try page.run("s.opacity = 0.5; s.zIndex = 7;");
    try testing.expectEqual(before + 22, try page.counter("kept_property_writes"));
    try page.run("s.left = null; s.top = { toString: () => '1px' }; s.width = '9'.repeat(400) + 'px';");
    try testing.expectEqual(before + 22, try page.counter("kept_property_writes"));
    try page.expectText("s.top + s.opacity + '[' + s.left + ']' + s.backgroundColor", "1px0.5[]blue");
}

test "bst598 first write: a Number is written as its text is, and mostly with no text made" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run("globalThis.e = made(() => {}); globalThis.s = e.style; globalThis.t = made(() => {}).style;");
    // Each as its String, whatever it is and whatever the property makes of it.
    try page.expectText(
        \\const names = ['opacity', 'zIndex', 'left', 'width', 'lineHeight', 'fontWeight', 'flexGrow', 'order', 'strokeDashoffset', 'strokeWidth', 'flex', 'margin', 'color', 'display', 'zoom', 'scale', 'transform', 'tabSize'];
        \\const numbers = [0, -0, 1, 0.5, -0.5, 7, -7, 12.25, 400, 1000.5, 1e15, 1e21, 1e-6, 1e-7, 123456789.125, 0.1 + 0.2, 4294967296, NaN, Infinity, -Infinity];
        \\const wrong = [];
        \\for (const name of names) for (const n of numbers) {
        \\  s.cssText = t.cssText = name === 'left' || name === 'width' ? 'left: 3px; width: 3px' : '';
        \\  s[name] = n; t[name] = String(n);
        \\  if (s.cssText !== t.cssText) wrong.push(name + ' ' + n + ': ' + s.cssText + ' / ' + t.cssText);
        \\}
        \\wrong.join('; ')
    , "");
    const before = try page.counter("kept_property_numbers");
    try page.run("for (let i = 0; i < 10; i++) { s.opacity = i / 10; s.zIndex = i; s.lineHeight = 1.5; s.strokeDashoffset = i; s.flexGrow = i; }");
    try testing.expectEqual(before + 50, try page.counter("kept_property_numbers"));
    try page.run("s.opacity = 1e-7; s.color = 5; s.opacity = '0.5';");
    try testing.expectEqual(before + 50, try page.counter("kept_property_numbers"));
}

/// An allocator that counts what it is asked for, over the C one.
const Counting = struct {
    allocations: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        _ = self.allocations.fetchAdd(1, .acq_rel);
        return testing.allocator.rawAlloc(len, alignment, address);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
        return testing.allocator.rawResize(memory, alignment, len, address);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
        return testing.allocator.rawRemap(memory, alignment, len, address);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        testing.allocator.rawFree(memory, alignment, address);
    }
};
