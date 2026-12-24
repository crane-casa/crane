//! ins653 (GitHub #963): `setAttribute()` of an attribute that Trusted Types has data for (Trusted Types 3.8: an event handler of any element, the `src`
//! of a script, the `href` of an SVG script, the `srcdoc` of an iframe) asks for a trusted type wherever its element is: in the page, taken out of it, in
//! a fragment, in no tree at all. A direct writer writes an attribute that nobody is told of and was kept from these by the steps that the element's
//! type has for them; a script that is in no document has none, and `script.setAttribute('src', 'a string')` was written with no policy asked.
//!
//! Chrome 159 gives each of these answers.
const std = @import("std");
const testing = std.testing;
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

const setup =
    \\globalThis.ns = { html: 'http://www.w3.org/1999/xhtml', svg: 'http://www.w3.org/2000/svg', math: 'http://www.w3.org/1998/Math/MathML' };
    \\globalThis.box = document.body.appendChild(document.createElement('div'));
    \\// Where an element is when its attribute is written.
    \\globalThis.places = {
    \\  'in no tree': (e) => e, 'in a fragment': (e) => document.createDocumentFragment().appendChild(e), 'in the page': (e) => box.appendChild(e),
    \\  'taken out of the page': (e) => { box.appendChild(e); e.remove(); return e; }, 'in a subtree of its own': (e) => { document.createElement('p').append(e); return e; },
    \\};
    \\// Trusted Types has data for each of these ...
    \\globalThis.sinks = [['html', 'script', 'src'], ['svg', 'script', 'href'], ['html', 'iframe', 'srcdoc'], ['html', 'div', 'onclick'], ['svg', 'rect', 'onclick'], ['math', 'mi', 'onclick'],
    \\  ['html', 'body', 'onstorage'], ['html', 'video', 'onencrypted'], ['svg', 'animate', 'onbegin'], ['html', 'p', 'onfullscreenchange'], ['html', 'script', 'onload'], ['html', 'x-of-nobody', 'onfocus']];
    \\// ... and for none of these, which have a name of theirs.
    \\globalThis.others = [['html', 'img', 'alt'], ['html', 'a', 'href'], ['html', 'div', 'src'], ['html', 'div', 'srcdoc'], ['html', 'script', 'href'], ['svg', 'script', 'src'], ['svg', 'a', 'href'],
    \\  ['html', 'div', 'onnothing'], ['html', 'script', 'type'], ['html', 'iframe', 'title']];
    \\globalThis.write = (e, name, value) => { let threw = ''; try { e.setAttribute(name, value); } catch (x) { threw = x.constructor.name + ' '; } return threw + e.getAttribute(name); };
    \\// Those of `list` that `value` was not written to as `want` says, each where it was.
    \\globalThis.wrong = (list, want, first) => list.flatMap(([space, tag, name]) => Object.entries(places).flatMap(([where, place]) => {
    \\  const e = document.createElementNS(ns[space], tag); if (first) first(e, name); const got = write(place(e), name, 'a string'); return got === want(tag, name) ? [] : [`${tag} ${name} ${where}: ${got}`];
    \\})).join('; ');
    \\const meta = document.createElement('meta'); meta.httpEquiv = 'Content-Security-Policy'; meta.content = "require-trusted-types-for 'script'"; document.head.append(meta);
    \\globalThis.mine = trustedTypes.createPolicy('mine', { createHTML: (s) => s, createScript: (s) => s, createScriptURL: (s) => s });
    \\globalThis.trusted = (e, name, s) => e.setAttribute(name, name === 'srcdoc' ? mine.createHTML(s) : name === 'src' || name === 'href' ? mine.createScriptURL(s) : mine.createScript(s));
;

const Case = struct { []const u8, []const u8, []const u8 };

const cases = [_]Case{
    .{ "", "wrong(sinks, () => 'TypeError null')", "" },
    .{ "", "wrong(others, () => 'a string')", "" },
    // One that has a trusted value keeps it.
    .{ "", "wrong(sinks, () => 'TypeError //', (e, name) => trusted(e, name, '//'))", "" },
    .{ "", "wrong(sinks, () => 'TypeError //', (e, name) => { trusted(e, name, 'x'); e.removeAttribute(name); trusted(e, name, '//'); })", "" },
    // A default policy is asked, and its answer is what is written.
    .{ "trustedTypes.createPolicy('default', { createHTML: (s) => 'html ' + s, createScript: (s) => '/* script */' + s, createScriptURL: (s) => 'url:' + s });", "wrong(sinks, (tag, name) => (name === 'srcdoc' ? 'html ' : name === 'src' || name === 'href' ? 'url:' : '/* script */') + 'a string')", "" },
    .{ "", "wrong(others, () => 'a string')", "" },
};

fn everywhere(page: Page) !void {
    {
        const held = try page.browser.evaluateScript(setup);
        held.release();
    }
    var failed = false;
    for (cases) |case| {
        if (case[0].len != 0) {
            const held = try page.browser.evaluateScript(case[0]);
            held.release();
        }
        const found = try page.browser.current_context.?.evaluateScriptToString(case[1], testing.allocator);
        defer testing.allocator.free(found);
        if (std.mem.eql(u8, found, case[2])) continue;
        std.debug.print("{s}\n  {s}\n", .{ case[1], found });
        failed = true;
    }
    try testing.expect(!failed);
}

test "setAttribute() asks for a trusted type for each attribute that Trusted Types has data for, wherever its element is" {
    try native_read_page.onPage(everywhere);
}
