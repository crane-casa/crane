//! What gets the focus is brought into view (HTML 6.6.6 focus() step 4; GitHub #1020): by focus() and by what a page and its user do with
//! the same end - a label, a dialog, a popover, the Tab key, a form that is not valid. The values are Chrome 159's; Firefox 161 has the
//! same but where it shows the middle of an element that is in view by a small part.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// box(target, style, x, y): `#t`, a button of 40 by 20 px at 300, 1000 of the contents of `#o`, which shows 200 by 200 px of them.
const script =
    \\document.head.innerHTML = '<style>body{margin:0;height:3000px}.s{width:200px;height:200px;overflow:auto}</style>';
    \\document.body.innerHTML = '<div id=h></div>';
    \\const H = document.getElementById('h');
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.put = markup => { scrollTo(0, 0); H.innerHTML = markup; return H.firstElementChild; };
    \\globalThis.pos = e => e.scrollLeft + ',' + e.scrollTop;
    \\globalThis.active = () => document.activeElement.id || document.activeElement.localName;
    \\globalThis.button = (id, style = '') => `<button id=${id} style="display:block;padding:0;border:0;margin:0 0 0 300px;width:40px;height:20px;${style}">x</button>`;
    \\globalThis.box = (target = '', style = '', x = 0, y = 0) => { const o = put(`<div class=s id=o style="${style}"><div style="height:1000px;width:900px"></div>${button('t', target)}<div style="height:1000px"></div></div>`); o.scrollLeft = x; o.scrollTop = y; return o; };
    \\globalThis.focused = (target, style, x, y, options) => { const o = box(target, style, x, y); $('t').focus(options); return [pos(o), active()]; };
    \\globalThis.read = f => { try { return f().join(' | '); } catch (e) { return 'throws ' + e; } };
;

const Case = struct { []const u8, []const u8 };

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source, const expected = case;
        const code = try std.fmt.allocPrint(testing.allocator, "read(() => {{ {s} }})", .{source});
        defer testing.allocator.free(code);
        const got = try page.evaluate(code);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn places() !void {
    try check(&.{
        // Out of view, to the middle; where it is in view it stays.
        .{ "return focused('', '', 0, 0)", "220,910 | t" },
        .{ "return focused('', '', 290, 0)", "290,910 | t" },
        .{ "return focused('', '', 0, 900)", "220,900 | t" },
        .{ "return focused('', '', 290, 900)", "290,900 | t" },
        .{ "return focused('', '', 290, 820)", "290,820 | t" },
        // In view by a part: down, by as much as shows the rest; across that part is enough, for what stands out of a narrow list.
        .{ "return focused('', '', 290, 810)", "290,820 | t" },
        .{ "return focused('', '', 290, 1010)", "290,1000 | t" },
        .{ "return focused('', '', 101, 900)", "101,900 | t" },
        .{ "return focused('', '', 339, 900)", "339,900 | t" },
        .{ "return focused('', '', 100, 900)", "220,900 | t" },
        // What is larger than the box, to its nearer edge; not where it fills the box.
        .{ "return focused('height:400px', '', 290, 900)", "290,1000 | t" },
        .{ "return focused('height:400px', '', 290, 1100)", "290,1100 | t" },
        .{ "return focused('height:400px', '', 290, 1500)", "290,1100 | t" },
        .{ "return focused('width:400px', '', 0, 900)", "400,900 | t" },
        .{ "return focused('width:400px', '', 150, 900)", "150,900 | t" },
        // What the page says about it: preventScroll, scroll-padding, scroll-margin; one that only script scrolls.
        .{ "return focused('', '', 0, 0, { preventScroll: true })", "0,0 | t" },
        .{ "return focused('', '', 0, 0, { preventScroll: false })", "220,910 | t" },
        .{ "return focused('', 'overflow:hidden', 0, 0)", "220,910 | t" },
        .{ "return focused('', 'scroll-padding:30px 0 0 0', 0, 0)", "220,895 | t" },
        .{ "return focused('scroll-margin:0 0 50px 0', '', 0, 0)", "220,935 | t" },
        .{ "return focused('scroll-margin:0 0 50px 0', '', 290, 820)", "290,870 | t" },
        // The same where a rule says so, and nothing has been said of it before: in a sheet that comes and goes, as a rule of one, as a declaration
        // of a rule, in an adopted sheet, for the box around it; and in an animation.
        .{ "const made = document.createElement('style'); made.textContent = '#t { scroll-margin-bottom: 50px }'; document.head.append(made); const said = focused('', '', 0, 0)[0]; made.remove(); return [said, focused('', '', 0, 0)[0]]", "220,935 | 220,910" },
        .{ "const sheet = document.styleSheets[0]; sheet.insertRule('@media all { #t { scroll-margin-block-end: 50px } }', 0); const said = focused('', '', 0, 0)[0]; sheet.deleteRule(0); return [said, focused('', '', 0, 0)[0]]", "220,935 | 220,910" },
        .{ "const sheet = document.styleSheets[0]; sheet.insertRule('#t { color: red }', 0); const was = focused('', '', 0, 0)[0]; sheet.cssRules[0].style.scrollMarginBottom = '50px'; const said = focused('', '', 0, 0)[0]; sheet.deleteRule(0); return [was, said]", "220,910 | 220,935" },
        .{ "const sheet = new CSSStyleSheet(); sheet.replaceSync('#o { scroll-padding-top: 30px }'); document.adoptedStyleSheets = [sheet]; const said = focused('', '', 0, 0)[0]; document.adoptedStyleSheets = []; return [said, focused('', '', 0, 0)[0]]", "220,895 | 220,910" },
        .{ "const o = box(); $('t').animate([{ scrollMarginBottom: '50px' }, { scrollMarginBottom: '50px' }], 1000).pause(); $('t').focus(); return [pos(o)]", "220,935" },
        // The page itself.
        .{ "put('<div style=\"height:2000px\"></div>' + button('t')); $('t').focus(); const a = scrollY; scrollTo(0, 2020 - innerHeight - 5); $('t').blur(); $('t').focus(); return [a == 2010 - innerHeight / 2, scrollY == 2020 - innerHeight]", "true | true" },
        .{ "put(button('t', 'position:fixed;top:5000px')); $('t').focus(); return [scrollY]", "0" },
    });
}

test "focus() scrolls the boxes around an element until it is in view, and nothing where it is in view already" {
    try helpers.onFreshThread(places);
}

fn moments() !void {
    try check(&.{
        // Before its focus event, and after the other one's blur: a listener measures it where it stays.
        .{ "const o = box(); H.append(document.createElement('input')); H.lastChild.focus(); const seen = []; H.lastChild.onblur = () => seen.push('blur ' + pos(o)); $('t').onfocus = () => seen.push('focus ' + pos(o)); $('t').focus(); return seen", "blur 0,0 | focus 220,910" },
        .{ "const o = box(); $('t').onfocus = () => { o.scrollTop = 7; }; $('t').focus(); return [pos(o)]", "220,7" },
        .{ "const o = box(); $('t').onfocus = () => $('t').remove(); $('t').focus(); return [pos(o)]", "220,910" },
        .{ "const o = box(); o.insertAdjacentHTML('beforeend', '<button id=u>u</button>'); $('t').onfocus = () => $('u').focus({ preventScroll: true }); $('t').focus(); return [pos(o), active()]", "220,910 | u" },
        // One that has the focus is not scrolled to again: a page may call focus() whenever it draws.
        .{ "const o = box(); $('t').focus(); o.scrollTop = 0; $('t').focus(); return [pos(o)]", "220,0" },
        .{ "const o = box(); $('t').focus({ preventScroll: true }); $('t').focus(); return [pos(o)]", "0,0" },
        // One that does not get it.
        .{ "const o = box('display:none'); $('t').focus(); return [pos(o), active()]", "0,0 | body" },
        .{ "const o = box(); $('t').disabled = true; $('t').focus(); return [pos(o), active()]", "0,0 | body" },
        // A host that hands the focus on: to where the element is that gets it.
        .{ "const o = box(); $('t').outerHTML = '<p id=t style=\"margin:0;height:400px\"></p>'; $('t').attachShadow({ mode: 'open', delegatesFocus: true }).innerHTML = '<div style=\"height:300px\"></div><button style=\"height:20px;display:block\">b</button>'; $('t').focus(); return [o.scrollTop, active()]", "1210 | t" },
        // Text over three lines is one place.
        .{ "const o = put('<div class=s><div style=\"height:1000px\"></div><p style=\"margin:0;font:16px/20px monospace\"><span id=t tabindex=0>one<br>two<br>three</span></p><div style=\"height:1000px\"></div></div>'); $('t').focus(); return [o.scrollTop > 925 && o.scrollTop < 935]", "true" },
    });
}

test "focus() has scrolled when its focus event is fired, and does not scroll for an element that has the focus" {
    try helpers.onFreshThread(moments);
}

fn others() !void {
    try check(&.{
        .{ "const o = box(); H.insertAdjacentHTML('beforeend', '<label for=t id=l>l</label>'); $('l').click(); return [pos(o), active()]", "220,910 | t" },
        .{ "const o = box(); $('t').outerHTML = '<div id=t popover style=\"position:static;display:block;height:20px;border:0;padding:0;margin:0\"><button autofocus id=b style=\"height:20px;display:block\">x</button></div>'; $('t').togglePopover(true); return [active()]", "b" },
        .{ "put('<button id=a>a</button><div style=\"height:2500px\"></div><dialog id=d style=\"top:2000px;position:absolute\"><button id=b>b</button></dialog>'); $('a').focus(); $('d').show(); const shown = [scrollY > 0, active()]; scrollTo(0, 0); $('d').close(); return [...shown, scrollY, active()]", "true | b | 0 | a" },
        // The focus that comes back, and what a selection takes, scroll nothing.
        .{ "put(button('a', 'position:absolute;top:2500px') + '<dialog id=d><button id=b>b</button></dialog>'); $('a').focus({ preventScroll: true }); $('d').showModal(); const before = scrollY; $('d').close(); return [before, scrollY, active()]", "0 | 0 | a" },
        .{ "const o = box(); $('t').outerHTML = '<textarea id=t style=\"display:block;height:20px\">x</textarea>'; $('t').select(); const a = pos(o); $('t').setSelectionRange(0, 0); return [a, pos(o)]", "0,0 | 0,0" },
        .{ "const o = box(); $('t').outerHTML = '<div id=t contenteditable>x</div>'; getSelection().collapse($('t').firstChild, 0); return [pos(o)]", "0,0" },
        // In a frame: the boxes around the frame too; a frame that gets the focus has a page to show, not itself.
        .{ "const o = box(); $('t').outerHTML = '<iframe id=t style=\"height:100px;border:0;display:block\"></iframe>'; const d = $('t').contentDocument; d.body.style.margin = 0; d.body.innerHTML = '<div style=\"height:500px\"></div><button id=b style=\"display:block;height:20px\">b</button>'; d.getElementById('b').focus(); return [o.scrollTop, $('t').contentWindow.scrollY, d.activeElement.id]", "990 | 420 | b" },
        .{ "const o = box(); $('t').outerHTML = '<iframe id=t style=\"height:20px;border:0;display:block\"></iframe>'; $('t').focus(); const a = pos(o); $('t').blur(); $('t').contentWindow.focus(); return [a, pos(o)]", "0,0 | 0,0" },
    });
}

test "a label, a dialog and a popover bring what they focus into view; a dialog that closes, a selection and a frame do not" {
    try helpers.onFreshThread(others);
}

fn invalid() !void {
    try check(&.{
        .{ "put('<form id=f><div style=\"height:2000px\"></div>' + button('b') + '<input id=a required style=\"display:block;height:20px;border:0;padding:0\"><input id=c required></form>'); globalThis.ask = f => { const said = f(); const at = active() + ' ' + (scrollY > 0); document.activeElement.blur(); scrollTo(0, 0); return said + ' ' + at; }; return [ask(() => $('f').reportValidity()), ask(() => $('c').reportValidity()), ask(() => { $('b').click(); return 'click'; }), ask(() => { $('f').requestSubmit(); return 'submit'; })]", "false a true | false c true | click a true | submit a true" },
        // checkValidity() asks alone.
        .{ "return [ask(() => $('f').checkValidity()), ask(() => $('a').checkValidity())]", "false body false | false body false" },
        // The first whose `invalid` event nobody canceled, and that can have the focus.
        .{ "$('a').oninvalid = e => e.preventDefault(); const one = ask(() => $('f').reportValidity()), own = ask(() => $('a').reportValidity()); $('c').oninvalid = e => e.preventDefault(); const none = ask(() => $('f').reportValidity()); $('a').oninvalid = $('c').oninvalid = null; $('a').style.display = 'none'; const hidden = ask(() => $('f').reportValidity()); return [one, own, none, hidden]", "false c true | false body false | false body false | false c true" },
        .{ "$('c').remove(); return [ask(() => $('f').reportValidity())]", "false body false" },
        .{ "$('a').style.display = ''; $('a').tabIndex = -1; return [ask(() => $('f').reportValidity())]", "false a true" },
        // After all of the events, and not again for one that has it.
        .{ "put('<form id=f><input id=a required><input id=c required></form>'); const seen = []; for (const id of ['a', 'c']) for (const type of ['invalid', 'focus']) $(id).addEventListener(type, () => seen.push(id + ' ' + type)); $('f').reportValidity(); $('f').reportValidity(); return seen", "a invalid | c invalid | a focus | a invalid | c invalid" },
        .{ "put('<form id=f><input id=a required><input id=c required></form>'); $('a').oninvalid = () => $('a').remove(); return [$('f').reportValidity(), active()]", "false | c" },
        // A form-associated custom element says which of its elements that is.
        .{ "customElements.define('x-field', class extends HTMLElement { static formAssociated = true; i = this.attachInternals(); constructor() { super(); const r = this.attachShadow({ mode: 'open' }); r.innerHTML = '<p>x</p><input id=in>'; this.i.setValidity({ valueMissing: true }, 'x', r.getElementById('in')); } }); put('<form id=f><x-field id=c></x-field><input id=z required></form>'); const asked = [$('f').reportValidity(), active(), $('c').shadowRoot.activeElement.id]; $('z').focus(); return [...asked, $('c').i.reportValidity(), active()]", "false | c | in | false | c" },
        // In a frame.
        .{ "put('<iframe id=i></iframe>'); const d = $('i').contentDocument; d.body.innerHTML = '<form id=f><input id=z required></form>'; return [d.getElementById('f').reportValidity(), active(), d.activeElement.id]", "false | i | z" },
    });
}

test "a form that is not valid gives the focus to the first field to correct, for a submission and for reportValidity()" {
    try helpers.onFreshThread(invalid);
}

fn keys() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("globalThis.o = box();");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    user_input.keyDown(&keyboard, document, .{ .key = "Tab" }, .{});
    user_input.keyUp(&keyboard, document, .{ .key = "Tab" }, .{});
    try expect(page, "[active(), pos(o)].join()", "t,220,910");
    // A press takes the focus where the pointer is: nothing moves under it.
    try page.run("o.scrollTop = 810; $('t').blur();");
    var mouse: user_input.Pointer = .{};
    const button = (try interfaces.Document.call_getElementById(document, .initInterned("t"))) orelse return error.NoButton;
    user_input.pointerMove(&mouse, button, .{});
    user_input.pointerDown(&mouse, 0, .{});
    try expect(page, "[active(), pos(o)].join()", "t,220,810");
    user_input.pointerUp(&mouse, 0, .{});
}

test "the Tab key brings what it focuses into view, and a press does not move what it focuses" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(keys);
}

fn readsNothing() !void {
    // (The declarations of a sheet of some length are read late, when somebody asks for them.)
    for ([_][]const u8{ "", ".repeat(500)" }) |long| readsNothingOf(long) catch |err| {
        std.debug.print("a sheet with its spaces{s}\n", .{long});
        return err;
    };
}

fn readsNothingOf(long: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    var of_spaces: [64]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&of_spaces, "globalThis.spaces = '          '{s};", .{long}));
    // Everything has had the focus once, and is in view.
    try page.run(
        \\document.body.innerHTML = '<style id=s>:focus { outline: 1px solid red; color: green }' + spaces + '</style><input id=a value=x><input id=b type=submit><textarea id=c>x</textarea><button id=d>x</button><a id=e href="#">x</a>';
        \\globalThis.around = () => { for (const id of 'abcdedcb') document.getElementById(id).focus(); };
        \\around(); around();
    );
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const browser = html.platform_state.of(realm) orelse return error.NoPlatform;
    const styles = dom.animations.registry.of(realm) orelse return error.NoRegistry;
    const before = platform.adapter.layoutStyleRechecks(browser);
    var made: [2]u64 = undefined;
    for (&made, [_][]const u8{ "for (let i = 0; i < 5; i++) around();", "for (let i = 0; i < 50; i++) around();" }) |*count, source| {
        const serial = styles.style_serial;
        try page.run(source);
        count.* = styles.style_serial - serial;
    }
    const after = platform.adapter.layoutStyleRechecks(browser);
    // What the rules for the focus set is painted: no layout is told, and no focus() makes a style (the next update makes the one of the
    // element that has it then).
    try testing.expectEqual(before, after);
    try testing.expectEqual(made[0], made[1]);
    // A rule that sets a length: each of the two is read again, and the boxes are where it has them.
    try page.run("document.getElementById('s').textContent = ':focus { height: 60px }' + spaces; around();");
    try expect(page, "const tall = () => ['a', 'b', 'c', 'd'].map(id => document.getElementById(id).offsetHeight >= 60).join(); document.getElementById('b').focus(); const one = tall(); document.getElementById('d').focus(); one + ' ' + tall()", "false,true,false,false false,false,false,true");
    try testing.expect(platform.adapter.layoutStyleRechecks(browser).full > after.full);
}

test "focus() among fields asks nothing of their styles where its rules only paint, and asks again where one sets a length (GitHub #1020)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(readsNothing);
}
