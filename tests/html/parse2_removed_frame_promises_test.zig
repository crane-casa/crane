//! A promise that an API of a removed frame's window gave is settled with its answer (GitHub #156).
//!
//! HTML's "destroy a document" removes the tasks of a frame's document as the frame goes, those that would settle a promise
//! too: a page that awaited one waited for good. No browser goes by that. What this file pins, each work begun and the frame
//! removed in the same task, and begun in a later task by a function of the frame's own:
//! - all of Chrome 160, Firefox 162 and Safari 27.3 settle: crypto.subtle's, and fetch() rejects with a TypeError, under way or
//!   called afterwards; so does an import() called afterwards;
//! - they differ, and Crane gives the answer it has ([ruling parse2-73]): a body's and a Blob's bytes, a bitmap, a permission's
//!   state, the names of the databases, the locks;
//! - an img that never had a source, or loses the one that was on its way, has none to decode, wherever it stands;
//! - the answer comes though the collector ran first and nothing but the page's reaction waits for it; and a promise that
//!   nobody waits for keeps no realm;
//! - what stays as it was: an import() and a cookie read under way, timers, messages and events
//!   (conf5_discarded_import_test.zig, qt1_api_tasks_test.zig).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const Browser = @import("browser").Browser;
const loop_settle = @import("loop_settle.zig");
const dom = @import("dom");

/// A secure context: localhost is potentially trustworthy.
const page_url = "http://localhost/parse2-156.html";

const page_source =
    \\<!doctype html><script>
    \\globalThis.told = {};
    \\globalThis.frame = (go) => {
    \\  const f = document.createElement('iframe'); f.srcdoc = '<p>frame';
    \\  f.addEventListener('load', () => go(f), { once: true }); document.body.append(f);
    \\};
    \\const kind = (v) => v === null || typeof v !== 'object' ? String(v) : Object.prototype.toString.call(v).slice(8, -1);
    \\// The work begins in a function of the frame's, and from then on nothing here names anything of the frame but what waits for it.
    \\const begin = (work, name) => {
    \\  told[name] = 'waits';
    \\  try { Promise.prototype.then.call(work(), (v) => { told[name] = kind(v); }, (e) => { told[name] = 'rejects ' + e?.name; }); }
    \\  catch (e) { told[name] = 'throws ' + e.name; }
    \\};
    \\globalThis.ask = (when, name, source) => frame((f) => {
    \\  const work = f.contentWindow.eval('(function () { ' + source + ' })');
    \\  if (when === 'kept') return begin(work, name);
    \\  if (when === 'before') { begin(work, name); f.remove(); return collectNext(); }
    \\  f.remove(); setTimeout(() => setTimeout(() => { begin(work, name); collectNext(); }, 0), 0);
    \\});
    \\// A full collection in a task behind the one that detaches the removed frame's realm: ahead of the answer of a work that takes
    \\// two tasks.
    \\globalThis.collect = false;
    \\const collectNext = () => { if (collect) postMessage('collect', '*'); };
    \\addEventListener('message', (e) => { if (e.data === 'collect') TestUtils.gc(); });
    \\</script><body>
;

const Work = struct { name: []const u8, source: []const u8, kept: []const u8, before: []const u8, after: []const u8 };

const works = [_]Work{
    .{ .name = "digest", .source = "return crypto.subtle.digest('SHA-256', new Uint8Array(4))", .kept = "ArrayBuffer", .before = "ArrayBuffer", .after = "ArrayBuffer" },
    .{ .name = "encrypt", .source = "return crypto.subtle.importKey('raw', new Uint8Array(16), 'AES-GCM', true, ['encrypt']).then((k) => crypto.subtle.encrypt({ name: 'AES-GCM', iv: new Uint8Array(12) }, k, new Uint8Array(4)))", .kept = "ArrayBuffer", .before = "ArrayBuffer", .after = "ArrayBuffer" },
    .{ .name = "deriveBits", .source = "return crypto.subtle.importKey('raw', new Uint8Array(4), 'PBKDF2', false, ['deriveBits']).then((k) => crypto.subtle.deriveBits({ name: 'PBKDF2', salt: new Uint8Array(4), iterations: 10, hash: 'SHA-256' }, k, 128))", .kept = "ArrayBuffer", .before = "ArrayBuffer", .after = "ArrayBuffer" },
    .{ .name = "importKey", .source = "return crypto.subtle.importKey('raw', new Uint8Array(5), 'AES-GCM', true, ['encrypt'])", .kept = "rejects DataError", .before = "rejects DataError", .after = "rejects DataError" },
    .{ .name = "fetch", .source = "return fetch('data:,x')", .kept = "Response", .before = "rejects TypeError", .after = "rejects TypeError" },
    .{ .name = "import()", .source = "return import('data:text/javascript,export default 1')", .kept = "Module", .before = "waits", .after = "rejects TypeError" },
    .{ .name = "Blob.text", .source = "return new Blob(['x']).text()", .kept = "x", .before = "x", .after = "x" },
    .{ .name = "Blob.arrayBuffer", .source = "return new Blob(['x']).arrayBuffer()", .kept = "ArrayBuffer", .before = "ArrayBuffer", .after = "ArrayBuffer" },
    .{ .name = "Response.text", .source = "return new Response('x').text()", .kept = "x", .before = "x", .after = "x" },
    .{ .name = "Response.json", .source = "return new Response('{}').json()", .kept = "Object", .before = "Object", .after = "Object" },
    .{ .name = "Response(blob).text", .source = "return new Response(new Blob(['x'])).text()", .kept = "x", .before = "x", .after = "x" },
    .{ .name = "createImageBitmap", .source = "return createImageBitmap(new ImageData(1, 1))", .kept = "ImageBitmap", .before = "ImageBitmap", .after = "ImageBitmap" },
    .{ .name = "indexedDB.databases", .source = "return indexedDB.databases()", .kept = "Array", .before = "Array", .after = "Array" },
    .{ .name = "permissions.query", .source = "return navigator.permissions.query({ name: 'geolocation' })", .kept = "PermissionStatus", .before = "PermissionStatus", .after = "rejects InvalidStateError" },
    .{ .name = "locks.query", .source = "return navigator.locks.query()", .kept = "Object", .before = "Object", .after = "rejects InvalidStateError" },
    .{ .name = "decode(), no source", .source = "return new Image().decode()", .kept = "rejects EncodingError", .before = "rejects EncodingError", .after = "rejects EncodingError" },
    .{ .name = "decode(), broken", .source = "const i = new Image(); i.src = 'data:image/png,x'; return i.decode()", .kept = "rejects EncodingError", .before = "rejects EncodingError", .after = "rejects EncodingError" },
    // What a removed frame's window is not told of.
    .{ .name = "setTimeout", .source = "return new Promise((r) => setTimeout(r, 0))", .kept = "undefined", .before = "waits", .after = "waits" },
    .{ .name = "postMessage", .source = "return new Promise((r) => { onmessage = r; postMessage(1); })", .kept = "MessageEvent", .before = "waits", .after = "waits" },
    .{ .name = "FileReader", .source = "return new Promise((r) => { const f = new FileReader(); f.onloadend = r; f.readAsText(new Blob(['x'])); })", .kept = "ProgressEvent", .before = "waits", .after = "waits" },
};

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML(page_source, .{ .base_url = page_url });
        try loop_settle.settle(browser);
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const held = try self.browser.evaluateScript(source);
        held.release();
    }

    /// Caller frees with testing.allocator.
    fn read(self: Page, source: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        return page.evaluateScriptToString(source, testing.allocator);
    }

    /// Whether what `work` gives, begun `when`, is what is said here; says so when it is not.
    fn asks(self: Page, comptime when: std.meta.FieldEnum(Work), comptime work: Work, want: []const u8) !bool {
        try self.run(comptime "ask('" ++ @tagName(when) ++ "', " ++ quoted(work.name) ++ ", " ++ quoted(work.source) ++ ")");
        try loop_settle.settle(self.browser);
        const got = try self.read(comptime "String(told[" ++ quoted(work.name) ++ "])");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, want, got)) return true;
        std.debug.print("{s}, {s}: {s}, not {s}\n", .{ work.name, @tagName(when), got, want });
        return false;
    }
};

fn quoted(comptime text: []const u8) []const u8 {
    return "`" ++ text ++ "`";
}

fn settled(comptime when: std.meta.FieldEnum(Work), collect: bool) !void {
    const page = try Page.open();
    defer page.close();
    if (collect) try page.run("collect = true");
    var wrong: usize = 0;
    inline for (works) |work| {
        if (!try page.asks(when, work, @field(work, @tagName(when)))) wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "parse2: a frame that stays has its answers" {
    try settled(.kept, false);
}

test "parse2: a removed frame's promises have the answers that were on their way" {
    try settled(.before, false);
}

test "parse2: what a removed frame's function begins has its answer, or says at once that there is none" {
    try settled(.after, false);
}

test "parse2: the answer comes though a full collection ran first, and the page's reaction is all that waits for it" {
    try settled(.before, true);
    try settled(.after, true);
}

/// Removed frames whose promises nobody waits for, or somebody does: how many realms are more than before, once all is over.
fn realmsLeft(comptime source: []const u8) !usize {
    const page = try Page.open();
    defer page.close();
    const agent = page.browser.getAgent() orelse return error.NoAgent;
    const over = struct {
        fn over(p: Page) !void {
            for (0..4) |_| {
                try p.run("TestUtils.gc();");
                try loop_settle.settle(p.browser);
            }
        }
    }.over;
    try page.run("frame((f) => f.remove())");
    try loop_settle.settle(page.browser);
    try over(page);
    const before = engine.heapStatistics(agent).realm_count;
    for (0..10) |_| {
        try page.run("frame((f) => { " ++ source ++ " f.remove(); })");
        try loop_settle.settle(page.browser);
    }
    try over(page);
    return engine.heapStatistics(agent).realm_count -| before;
}

test "parse2: a removed frame's realm goes once its answers are given, waited for or not" {
    // One may be named by the last handler still.
    const digest = "f.contentWindow.crypto.subtle.digest('SHA-256', new Uint8Array(4))";
    try testing.expect(try realmsLeft(digest ++ ";") <= 1);
    try testing.expect(try realmsLeft(digest ++ ".then((v) => { told.realms = v.byteLength; });") <= 1);
    try testing.expect(try realmsLeft("f.contentWindow.fetch('data:,x').catch(() => { told.realms = 1; }); new f.contentWindow.Blob(['x']).text().then(() => { told.realms = 2; });") <= 1);
}
