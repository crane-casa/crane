//! Lane bst598 (GitHub #1319): a frame that comes to a page, goes or loads another document lays the page around it out where it changes, not whole.
//!
//! The Window of a navigable that becomes the active one moved a number of the Browser's (`Navigables.layout_inputs`), since a document's media values are read
//! through it, and the layout of every document of the Browser compared that number: the page that an advertisement's frame came to was laid out whole, 100 M
//! instructions among 22,000 elements, and again when the frame went. A child navigable's Window is an input of no other document's boxes.
//!
//! - Counted: the layouts of the whole page for a frame that comes, loads and goes.
//! - Guarded: what the page and the frame's own documents are as large as, before and after. (A Debug build compares each layout with a whole one.)
const std = @import("std");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn wholeLayouts(page: helpers.Page) !u64 {
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    return platform.adapter.layoutFullPasses(html.platform_state.of(document.ctx) orelse return error.NoPlatform);
}

const steps = [_]struct { what: []const u8, script: []const u8 }{
    .{ .what = "a frame comes", .script = "globalThis.f = document.createElement('iframe'); f.style.cssText = 'width: 200px; height: 100px'; box.append(f);" },
    .{ .what = "its document is written to", .script = "f.contentDocument.body.innerHTML = '<p style=\"width: 50%\">x</p>';" },
    .{ .what = "it loads another", .script = "f.srcdoc = '<p>y</p>';" },
    .{ .what = "and one more", .script = "f.src = 'data:text/html,<p>z</p>'; f.removeAttribute('srcdoc');" },
    .{ .what = "a second one comes in a shadow tree", .script = "globalThis.g = document.createElement('iframe'); document.getElementById('host').attachShadow({ mode: 'open' }).append(g);" },
    .{ .what = "with a frame of its own", .script = "g.contentDocument.body.append(g.contentDocument.createElement('iframe'));" },
    .{ .what = "the first one goes", .script = "f.remove();" },
    .{ .what = "the second goes", .script = "g.remove();" },
};

fn counted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id="host"></div><main>' + '<div><b>one</b> <i>two</i></div>'.repeat(300) + '</main><div id="box"></div><p id="last">x</p>';
        \\globalThis.box = document.getElementById('box'); document.body.offsetHeight;
    );
    var failed = false;
    for (steps) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before = try wholeLayouts(page);
        const script = try std.fmt.allocPrint(a, "{{ {s} document.body.offsetHeight; }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        try page.settle();
        try page.run("document.body.offsetHeight;");
        // The page's; the frame's own documents are read by nobody here.
        const count = try wholeLayouts(page) - before;
        if (count != 0) std.debug.print("{s}: {d} layouts of the whole page\n", .{ step.what, count });
        failed = failed or count != 0;
    }
    try std.testing.expect(!failed);
}

test "a frame that comes, loads or goes lays out no page whole" {
    try helpers.onFreshThread(counted);
}

/// What is read of each document, by script, as Chrome 160 and Firefox 162 have it.
const reads =
    \\const said = [], say = (what, ...of) => said.push(what + ' ' + of.join(' '));
    \\document.body.innerHTML = '<div id="box"></div><p id="last">x</p>'; const box = document.getElementById('box'), last = document.getElementById('last');
    \\const f = document.createElement('iframe'); f.style.cssText = 'display: block; border: 0; width: 200px; height: 100px'; const top = last.offsetTop; box.append(f); say('moved', last.offsetTop - top);
    \\const inner = () => { const d = f.contentDocument; d.body.style.margin = 0; if (!d.querySelector('p')) d.body.innerHTML = '<p style="margin: 0; width: 50%; height: 7px"></p>'; return d.querySelector('p'); };
    \\const p = inner(); say('in it', p.offsetWidth, p.offsetHeight, f.contentWindow.innerWidth, f.contentWindow.matchMedia('(width: 200px)').matches);
    \\f.style.width = '300px'; say('wider', p.offsetWidth, f.contentWindow.innerWidth, f.contentWindow.matchMedia('(width: 300px)').matches); p.style.width = '100%'; say('all of it', p.offsetWidth);
    \\p.style.width = '50vw'; say('half its Window', p.offsetWidth); f.style.width = '200px'; say('smaller', p.offsetWidth, f.contentWindow.matchMedia('(width: 200px)').matches); f.style.width = '300px';
    \\f.remove(); say('gone', p.offsetWidth, last.offsetTop - top); box.append(f); const q = inner(); say('back', q === p, q.offsetWidth, last.offsetTop - top); f.style.height = '40px'; say('lower', last.offsetTop - top);
    \\said.join('; ')
;

fn readAll() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { " ++ reads[0 .. reads.len - "said.join('; ')".len] ++ " return said.join('; '); })()");
    defer a.free(said);
    try std.testing.expectEqualStrings("moved 108; in it 100 7 200 true; wider 150 300 true; all of it 300; half its Window 150; smaller 100 true; gone 0 0; back false 150 108; lower 48", said);
    // The document that another one takes the place of is shown nowhere (as in Chrome; Firefox keeps what it was).
    try page.run("globalThis.h = document.createElement('iframe'); h.style.width = '120px'; document.body.append(h); globalThis.old = h.contentDocument.body; old.innerHTML = '<p>x</p>'; if (old.firstChild.offsetWidth === 0) throw new Error('no box'); h.srcdoc = '<p style=\"width: 50vw\">new</p>';");
    try page.settle();
    // And the new one has the Window that has just been set.
    const then = try page.evaluate("[old.firstChild.offsetWidth, h.contentDocument.body.textContent, h.contentWindow.matchMedia('(width: 120px)').matches, h.contentDocument.body.firstChild.offsetWidth, h.contentWindow.innerWidth].join()");
    defer a.free(then);
    try std.testing.expectEqualStrings("0,new,true,60,120", then);
}

test "the page and its frames are as large as they are, whichever Window is active" {
    try helpers.onFreshThread(readAll);
}
