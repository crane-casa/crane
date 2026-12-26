//! Lane bst598 (GitHub #1319): a frame that comes to a page, goes or loads another document lays the page around it out where it changes, not whole.
//!
//! The Window of a navigable that becomes the active one moved a number of the Browser's (`Navigables.layout_inputs`), since a document's media values are read
//! through it, and the layout of every document of the Browser compared that number: the page that an advertisement's frame came to was laid out whole, 100 M
//! instructions among 22,000 elements, and again when the frame went. A Window is an input of no other document's boxes: not a child navigable's, and not that
//! of a window that a script opens, or of a frame that has no parent any more when its document comes.
//!
//! - Counted: the layouts of the whole page for a frame that comes, loads and goes, whichever way its document comes, for one whose script takes the frame
//!   around it out of the page, and for a window that is opened.
//! - Guarded: what the page and the frame's own documents are as large as, before and after. (A Debug build compares each layout with a whole one.)
const std = @import("std");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const hc1 = @import("hc1_http_server.zig");
const browser_mod = @import("browser");

const a = std.testing.allocator;

fn wholeLayouts(browser: *browser_mod.Browser) !u64 {
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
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
    .{ .what = "a frame's script takes the frame around it out, and its text comes", .script = "globalThis.o = document.createElement('iframe'); box.append(o); o.contentDocument.body.innerHTML = '<iframe src=\"javascript:top.o.remove(), \\'<p>x</p>\\'\"></iframe>';" },
    .{ .what = "a window is opened", .script = "globalThis.w = open('about:blank');" },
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
        const before = try wholeLayouts(page.browser);
        const script = try std.fmt.allocPrint(a, "{{ {s} document.body.offsetHeight; }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        try page.settle();
        try page.run("document.body.offsetHeight;");
        // The page's; the frame's own documents are read by nobody here.
        const count = try wholeLayouts(page.browser) - before;
        if (count != 0) std.debug.print("{s}: {d} layouts of the whole page\n", .{ step.what, count });
        failed = failed or count != 0;
    }
    try std.testing.expect(!failed);
}

test "a frame that comes, loads or goes lays out no page whole" {
    try helpers.onFreshThread(counted);
}

/// Frames that load their documents from a server, of the page's origin and of another, and a window that a script opens.
const from_server = [_]struct { what: []const u8, script: []const u8, done: []const u8 }{
    .{ .what = "a frame of the page's origin", .script = "add('/frame.html');", .done = "loaded === 1" },
    .{ .what = "one of another origin", .script = "add('http://127.0.0.1/frame.html');", .done = "loaded === 2" },
    .{ .what = "it goes on to a third", .script = "frames_[1].src = 'http://localhost:81/frame.html';", .done = "loaded === 3" },
    .{ .what = "the first loads again", .script = "frames_[0].contentWindow.location.reload();", .done = "loaded === 4" },
    .{ .what = "one in a sandbox", .script = "add('/frame.html', 'allow-scripts');", .done = "loaded === 5" },
    .{ .what = "a window is opened", .script = "globalThis.w = open('/frame.html');", .done = "w.document.readyState === 'complete' && w.location.pathname === '/frame.html'" },
    .{ .what = "they go", .script = "w.close(); for (const f of frames_) f.remove();", .done = "document.querySelectorAll('iframe').length === 0" },
};

test "a frame that loads its document from a server lays out no page whole" {
    const page_text = "<!doctype html><body><div id=\"box\"></div><script>globalThis.loaded = 0; globalThis.frames_ = [];" ++
        "globalThis.add = (src, sandbox) => { const f = document.createElement('iframe'); if (sandbox) f.sandbox = sandbox; f.style.cssText = 'width: 200px; height: 100px'; f.onload = () => { loaded++; }; f.src = src; box.append(f); frames_.push(f); };" ++
        "document.body.insertAdjacentHTML('beforeend', '<div><b>one</b> <i>two</i></div>'.repeat(300));</script></body>";
    const routes = [_]hc1.Route{
        .{ .path = "/page.html", .body = page_text, .content_type = "text/html" },
        .{ .path = "/frame.html", .body = "<!doctype html><style>p { width: 50vw }</style><p>in the frame</p>", .content_type = "text/html" },
    };
    const server = try hc1.Server.start(std.testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://localhost/page.html", .window);
    try waitFor(browser, "typeof add === 'function' && document.readyState === 'complete' && document.body.offsetHeight > 0");
    var failed = false;
    for (from_server) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before = try wholeLayouts(browser);
        const script = try std.fmt.allocPrint(a, "{{ {s} document.body.offsetHeight; }}", .{step.script});
        defer a.free(script);
        try browser.current_context.?.runScript(script);
        try waitFor(browser, step.done);
        for (0..3) |_| _ = try browser.runEventLoopBlocking(20);
        try browser.current_context.?.runScript("document.body.offsetHeight;");
        const count = try wholeLayouts(browser) - before;
        if (count != 0) std.debug.print("{s}: {d} layouts of the whole page\n", .{ step.what, count });
        failed = failed or count != 0;
    }
    try std.testing.expect(!failed);
}

/// The loop is turned until `condition` holds, or a limit that nothing should reach.
fn waitFor(browser: *browser_mod.Browser, condition: []const u8) !void {
    const waiting: @import("give_up").Deadline = .default();
    while (waiting.on(condition)) {
        const got = if (browser.current_context) |context| try context.evaluateScriptToString(condition, a) else continue;
        defer a.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try browser.runEventLoopBlocking(20);
    }
    return error.NeverCame;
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
