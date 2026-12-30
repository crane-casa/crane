//! The images and the fonts that a page's styles use are looked for at the elements whose style, text or value became another, and
//! not at every element of the document (GitHub #314, its fourth point).
//!
//! CSS Values 4, 4.5.4 fetches a style image when a style that uses it applies, and CSS Fonts 4, 5.2 a face when a text needs it.
//! Blink does the first where an element's style is made (StyleResolver::ResolveStyle ends with LoadPendingResources). Crane asks
//! at the next rendering opportunity, for whoever made the style (dom.style resource_loading): a page whose sheets have a url(), a
//! var() or an attr() - most pages - was updated after every change of its children and its styles, and each update went over all
//! of its elements, twice with a web font: 3.8 million instructions for 9,000 of them. (Since GitHub #1418 a var() and an attr()
//! count for nothing by themselves: what they stand for is written somewhere, and only a url() or a web font counts there.)
//!
//! What this file pins:
//! - what one selection reads after one change: the element, whatever the page holds beside it;
//! - no update where a change leaves every style as it is, or gives another to none;
//! - an image that a state brings into use (:checked, :focus, :target and the like), with no attribute and no child changed
//!   (GitHub #1003: Chrome 160 and Firefox 162 ask for it at the next frame, Crane did when something else changed);
//! - each way in which a text comes to need a face with no new style: other characters (GitHub #1010), a new text, a value, a
//!   details that opens, a slot;
//! - 400 random changes: a Debug build looks at every element after each selection, and fails at one that was missed.
//!
//! No page here calls requestAnimationFrame().
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;

const Page = helpers.Page;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

/// How many times the rendering of `page`'s tab was updated.
fn updates(page: Page) !u64 {
    const clocks = page.browser.event_loop.?.frame_clocks.items;
    try testing.expectEqual(@as(usize, 1), clocks.len);
    return clocks[0].frame_number;
}

/// The styles that the last selection read.
fn reads(page: Page) !usize {
    return resource_loading.lastSelectionReadsForTest(documentOf(page)) orelse error.NoSelection;
}

/// How many images the page's styles asked for.
fn images(page: Page) !usize {
    const engine = dom.style.hooks.engineOf(documentOf(page)) orelse return error.NoStyleEngine;
    return (engine.resourceState() orelse return error.NoSelection).cache.count();
}

/// `change` in a task of its own, with all that it brings.
fn after(page: Page, change: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "setTimeout(() => {{ {s}; }}, 0);", .{change}));
    try page.settle();
}

// Two thousand elements with a text each, ten deep.
const many =
    \\let parent = document.body;
    \\for (let i = 0; i < 2000; i++) {
    \\  const d = document.createElement('div');
    \\  d.append('t' + i);
    \\  if (i % 10 === 0) parent = document.body;
    \\  parent.appendChild(d);
    \\  parent = d;
    \\}
    \\document.body.insertAdjacentHTML('beforeend', '<p id=line>one</p><p id=other>two</p><input id=field>');
;

const face = "@font-face { font-family: F; src: url(data:font/woff2;base64,AAAA) } body { font-family: F, sans-serif } ";

fn oneChangeReadsOneElement() !void {
    inline for (.{ "", face }) |fonts| {
        const page = try Page.open();
        defer page.close();
        try page.run("document.head.innerHTML = '<style>" ++ fonts ++ ".pic { background-image: url(data:image/png;base64,AAAA) } .gen::before { content: \"g\" }</style>';");
        try page.run(many);
        try page.settle();
        inline for (.{
            "line.className = 'pic'",
            "line.style.cursor = 'pointer'",
            "line.className = 'pic gen'",
            "document.body.append(Object.assign(document.createElement('span'), { textContent: 'x' }))",
        }) |change| {
            const before = try updates(page);
            try after(page, change);
            errdefer std.debug.print("after {s}{s}\n", .{ change, if (fonts.len == 0) "" else ", with a web font" });
            try testing.expectEqual(before + 1, try updates(page));
            // Its style, those of what generates text or an image in it, and those of its ancestors, which may hide it.
            const read = try reads(page);
            if (read > 24) std.debug.print("read {d} styles\n", .{read});
            // (A new element without a picture is none to look at, where every web font there is was asked for: GitHub #1975.)
            const looked_at = comptime std.mem.indexOf(u8, change, "'span'") == null;
            try testing.expect((read > 0) == looked_at and read <= 24);
        }
        try testing.expectEqual(@as(usize, 1), try images(page));
        // A new style that names no other image and no other font is none to look at (GitHub #1928).
        try after(page, "line.style.color = 'red'");
        try testing.expectEqual(@as(usize, 0), try reads(page));
    }
}

test "parse2 touched: a selection reads the element that changed, whatever the page holds beside it" {
    try helpers.onFreshThread(oneChangeReadsOneElement);
}

const inked = ":root { --ink: rgb(1, 2, 3) } .named { color: var(--ink) } #box::after { content: attr(data-label) } #check:checked { color: red }";

/// A page with `rules` beside `inked`, at rest.
fn inkedPage(comptime rules: []const u8) !Page {
    const page = try Page.open();
    errdefer page.close();
    try page.run("document.head.innerHTML = '<style>" ++ rules ++ inked ++ "</style>'; document.body.innerHTML = '<div id=box data-label=a><p id=line>one</p><input type=checkbox id=check><input type=checkbox id=plain></div>'; globalThis.n = 0;");
    try page.settle();
    return page;
}

fn noUpdateForNothing() !void {
    const page = try inkedPage(".nowhere { background: url(data:image/png;base64,AAAA) } ");
    defer page.close();
    var brought: usize = 0;
    inline for (.{ "line.dataset.n = ++n", "line.className = 'unnamed' + ++n", "line.textContent = 'text ' + ++n", "line.firstChild.data = 'data ' + ++n", "line.append(document.createTextNode('more'))", "line.dataset.label = ++n" }) |change| {
        const before = try updates(page);
        try after(page, change);
        if (try updates(page) != before) {
            std.debug.print("an update for: {s}\n", .{change});
            brought += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), brought);
    inline for (.{ "line.className = 'named'", "box.dataset.label = 'b'", "check.checked = true", "line.append(document.createElement('b'))" }) |change| {
        const before = try updates(page);
        try after(page, change);
        errdefer std.debug.print("after {s}\n", .{change});
        try testing.expectEqual(before + 1, try updates(page));
    }
}

test "parse2 touched: a page with an image in a rule is updated for a style that is another, and not for a text or a name that no rule reads" {
    try helpers.onFreshThread(noUpdateForNothing);
}

fn noUpdateWithoutAnImage() !void {
    // Neither the var() nor the attr() of this page can bring an image, whatever changes.
    const page = try inkedPage("");
    defer page.close();
    const before = try updates(page);
    inline for (.{ "line.className = 'named'", "box.dataset.label = 'b'", "check.checked = true", "line.append(document.createElement('b'))", "line.textContent = 'text'", "line.style.setProperty('--ink', 'red')" }) |change| try after(page, change);
    try testing.expectEqual(before, try updates(page));
    // Until one is written somewhere.
    try after(page, "line.style.setProperty('--ink', 'url(data:image/png;base64,AAAA)')");
    try testing.expectEqual(before + 1, try updates(page));
}

test "parse2 touched: a page whose var() and attr() stand for no image is updated for nothing" {
    try helpers.onFreshThread(noUpdateWithoutAnImage);
}

fn sheetLoadEnds() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>:root { --ink: rgb(1, 2, 3) } .named { color: var(--ink) }</style>';
        \\document.body.innerHTML = '<p id=line>one</p>';
    );
    try page.settle();
    // What the end of a sheet's load tells its document (html.style_sheet_loading `release`). The load of the sheet above ends
    // before the first update on a machine that has time for it, and after it on one that has none.
    resource_loading.fontEnvironmentChanged(documentOf(page));
    const before = try updates(page);
    try after(page, "line.textContent = 'text'");
    try testing.expectEqual(before, try updates(page));
}

test "parse2 touched: the end of a sheet's load is nothing to a page that has no web font" {
    try helpers.onFreshThread(sheetLoadEnds);
}

fn ofStates() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>' + ['#check:checked ~ #a', '#field:focus', '#t:target', '#check:indeterminate ~ #a', '#field:invalid', '#box:not(:focus-within) #b', '#check:hover']
        \\  .map((selector, i) => selector + ' { background-image: url(data:image/png;base64,AAA' + 'BCDEFGH'[i] + ') }').join('') + '</style>';
        \\document.body.innerHTML = '<div id=box><input type=checkbox id=check><input id=field><p id=a>x</p><p id=t>x</p><p id=b>x</p></div>';
    );
    try page.settle();
    // #b's, as nothing has the focus.
    try testing.expectEqual(@as(usize, 1), try images(page));
    inline for (.{ "check.checked = true", "field.focus()", "location.hash = '#t'", "check.indeterminate = true", "field.setCustomValidity('no')" }, 2..) |change, count| {
        try after(page, change);
        errdefer std.debug.print("after {s}\n", .{change});
        try testing.expectEqual(@as(usize, count), try images(page));
    }
    dom.pointer_states.set(documentOf(page), .hovered, checked: {
        const held = try page.browser.evaluateScript("check");
        defer held.release();
        break :checked @import("engine").convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoElement;
    });
    try page.settle();
    try testing.expectEqual(@as(usize, 7), try images(page));
}

test "parse2 touched: an image that a state brings into use is asked for, with nothing else changed" {
    try helpers.onFreshThread(ofStates);
}

/// A family with a face for each of some characters, as a font service gives them.
fn newCharacters() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.sets = { latin: 'U+0-7F', cyrillic: 'U+400-4FF', greek: 'U+370-3FF', hebrew: 'U+590-5FF', arabic: 'U+600-6FF', thai: 'U+E00-E7F', kana: 'U+3040-30FF' };
        \\document.head.innerHTML = '<style>' + Object.entries(sets).map(([name, range]) => `@font-face { font-family: F; src: url(data:font/woff2;base64,AAAA); unicode-range: ${range} }`).join('') + 'body { font-family: F }</style>';
        \\document.body.innerHTML = '<p id=p>one</p><div id=host><i>light</i></div>';
        \\globalThis.shadow = host.attachShadow({ mode: 'open' }); shadow.append('in the root', document.createElement('slot'));
        \\globalThis.asked = () => Object.keys(sets).filter((name, i) => [...document.fonts][i].status !== 'unloaded').join();
    );
    try page.settle();
    try expect(page, "asked()", "latin");
    inline for (.{
        .{ "p.firstChild.data = '\\u0416'", "latin,cyrillic" },
        .{ "p.firstChild.nodeValue = '\\u03a9'", "latin,cyrillic,greek" },
        .{ "p.firstChild.appendData('\\u05d0')", "latin,cyrillic,greek,hebrew" },
        .{ "p.firstChild.replaceData(0, 1, '\\u0627')", "latin,cyrillic,greek,hebrew,arabic" },
        .{ "shadow.firstChild.data = '\\u0e01'", "latin,cyrillic,greek,hebrew,arabic,thai" },
        .{ "host.firstChild.firstChild.insertData(0, '\\u3042')", "latin,cyrillic,greek,hebrew,arabic,thai,kana" },
    }) |change| {
        try after(page, change[0]);
        errdefer std.debug.print("after {s}\n", .{change[0]});
        try expect(page, "asked()", change[1]);
    }
}

test "parse2 touched: new characters in a text bring the face that has them" {
    try helpers.onFreshThread(newCharacters);
}

/// A face each, named as its text's element.
fn textsNeedTheirFaces() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.names = ['value', 'other', 'data', 'text', 'opened', 'skipped', 'slotted', 'root', 'generated', 'late'];
        \\document.head.innerHTML = '<style>' + names.map((n) => '@font-face { font-family: F' + n + '; src: url(data:font/woff2;base64,AAAA) } #' + n + ' { font-family: F' + n + ' }').join('')
        \\  + '#skipped { content-visibility: hidden; height: 10px } #skipped.shown { content-visibility: visible } #generated::before { content: attr(data-g); font-family: Fgenerated } @font-face { font-family: Fgenerated; src: url(data:font/woff2;base64,AAAA) }</style>';
        \\document.body.innerHTML = '<p id=data></p><p id=text></p><input id=value type=button value=""><textarea id=other></textarea><details id=details><summary>s</summary><div id=opened>x</div></details>'
        \\  + '<div id=skipped><b>x</b></div><div id=host></div><p id=generated data-g=""></p><p id=late style="display: none">x</p>';
        \\data.append('');
        \\globalThis.shadow = host.attachShadow({ mode: 'open' });
        \\shadow.innerHTML = '<style>#slotted { font-family: Fslotted } #root { font-family: Froot }</style><slot id=slotted name=none></slot><div id=root></div>';
        \\globalThis.asked = () => names.filter((n) => [...document.fonts].some((f) => f.family === 'F' + n && f.status !== 'unloaded')).join();
    );
    try page.settle();
    // Those of the controls, whose height is their font's whatever they show.
    try expect(page, "asked()", "value,other");
    inline for (.{
        .{ "data.firstChild.data = 'x'", "data" },
        .{ "text.append('x')", "data,text" },
        .{ "details.open = true", "data,text,opened" },
        .{ "skipped.className = 'shown'", "data,text,opened,skipped" },
        .{ "host.append('x'); shadow.getElementById('slotted').name = ''", "data,text,opened,skipped,slotted" },
        .{ "shadow.getElementById('root').textContent = 'x'", "data,text,opened,skipped,slotted,root" },
        .{ "generated.dataset.g = 'x'", "data,text,opened,skipped,slotted,root,generated" },
        .{ "late.style.display = ''", "data,text,opened,skipped,slotted,root,generated,late" },
    }) |change| {
        try after(page, change[0]);
        errdefer std.debug.print("after {s}\n", .{change[0]});
        try expect(page, "asked().replace('value,other,', '')", change[1]);
    }
}

test "parse2 touched: a text that comes, changes or is shown brings the face that it needs" {
    try helpers.onFreshThread(textsNeedTheirFaces);
}

fn atRandom() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\let state = 20261223; globalThis.rand = (n) => { state = (Math.imul(state, 1664525) + 1013904223) >>> 0; return (state >>> 8) % n; };
        \\const faces = 'ABCDEFGH'.split('');
        \\const rules = [];
        \\for (const f of faces) rules.push(`@font-face { font-family: ${f}; src: url(data:font/woff2;base64,AAA${f}) } .f${f} { font-family: ${f} } .i${f} { background-image: url(data:image/png;base64,AAA${f}) }`);
        \\rules.push('.none { display: none } .contents { display: contents } .skip { content-visibility: hidden } .gen::before { content: "g" } .gen::after { content: attr(data-t); font-family: H }',
        \\  '.fA > .skip ~ * { font-family: G } :checked + * { background-image: url(data:image/png;base64,AAAX) } :disabled { list-style-image: url(data:image/png;base64,AAAY) } p:empty { border-image-source: url(data:image/png;base64,AAAZ) }',
        \\  ':host(.none) { display: block } .iB .iC { background-image: url(data:image/png;base64,AAAV) } p:first-child { cursor: url(data:image/png;base64,AAAW), auto }');
        \\document.head.innerHTML = '<style>' + rules.join('') + '</style>';
        \\const classes = [...faces.map((f) => 'f' + f), ...faces.map((f) => 'i' + f), 'none', 'none', 'contents', 'skip', 'skip', 'gen'];
        \\const some = () => { const e = document.createElement(['p', 'div', 'span', 'details', 'input', 'textarea', 'summary', 'select'][rand(8)]); if (rand(2)) e.className = classes[rand(classes.length)]; if (e.localName === 'input') { e.type = ['text', 'button', 'checkbox', 'submit'][rand(4)]; if (rand(2)) e.value = 'v'; } else if (e.localName === 'select') e.innerHTML = '<option>a<option>b'; else if (rand(3)) e.append('t' + rand(9)); return e; };
        \\const all = () => { const found = [...document.body.querySelectorAll('*')]; for (const h of [...found]) if (h.shadowRoot) found.push(...h.shadowRoot.querySelectorAll('*')); return found; };
        \\globalThis.step = () => {
        \\  const list = all(), e = list.length && rand(12) ? list[rand(list.length)] : document.body;
        \\  switch (rand(16)) {
        \\    case 0: case 1: case 2: e.append(some()); break;
        \\    case 3: if (e !== document.body) e.remove(); break;
        \\    case 4: case 5: if (e !== document.body) e.classList.toggle(classes[rand(classes.length)]); break;
        \\    case 6: e.append('more' + rand(9)); break;
        \\    case 7: if (e.lastChild?.nodeType === 3) e.lastChild.data = rand(2) ? 'other' : ''; break;
        \\    case 8: if (e.localName === 'details') e.open = !e.open; else e.dataset.t = rand(2) ? 'x' : ''; break;
        \\    case 9: if ('value' in e) e.value = rand(2) ? 'new' : ''; if (e.type === 'checkbox') e.checked = !e.checked; break;
        \\    case 10: e.style.fontFamily = rand(2) ? faces[rand(8)] : ''; break;
        \\    case 11: e.style.backgroundImage = rand(2) ? `url(data:image/png;base64,AAB${faces[rand(8)]})` : ''; break;
        \\    case 12: if (e.disabled !== undefined) e.disabled = !e.disabled; break;
        \\    case 13: if (!e.shadowRoot && ['p', 'div', 'span'].includes(e.localName)) { const s = e.attachShadow({ mode: 'open' }); s.innerHTML = '<style>' + rules[8] + rules[rand(8)].replace(/@font-face {[^}]*}/, '') + '</style><slot></slot>'; s.append(some()); } break;
        \\    case 14: { const to = list[rand(list.length)]; if (to && e !== document.body && !e.contains(to) && !['INPUT', 'TEXTAREA', 'SELECT'].includes(to.tagName)) to.prepend(e); break; }
        \\    case 15: if (rand(2)) getComputedStyle(e).color; else e.offsetWidth; break;
        \\  }
        \\};
    );
    try page.settle();
    // As many tasks, of one to three changes; a frame may take several together.
    for (0..400) |_| try after(page, "for (let k = rand(3); k >= 0; k--) step()");
    try testing.expect(try images(page) > 8);
}

test "parse2 touched: 400 random changes leave no image and no face unasked for" {
    try helpers.onFreshThread(atRandom);
}
