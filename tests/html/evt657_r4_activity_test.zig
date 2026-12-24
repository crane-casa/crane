//! Lane evt657 round 4 (GitHub #657), on real pages with frames: what a kept
//! "fully active" answer and a kept listener realm must not change
//! ([ruling evt657-21] A and B, [ruling evt657-22]).
//!
//! A realm keeps the address of its Document that was fully active. A
//! document freed gives its slot back, and the next document can take it, so
//! the address alone proves nothing: the epoch moved as the first one was
//! destroyed, before it could be freed, and the slab gave the slot another
//! generation. And a listener whose code is not script - another window's
//! postMessage - keeps the incumbent it was added under.
//!
//! The other writes a real Browser makes - a navigated frame, a removed one,
//! a closed popup - are bfa_document_activity_test.zig's, and the
//! back/forward cache's nav4_bfcache_frames_test.zig's.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Activity = dom.document_activity.Activity;
const page_url = "http://evt657-r4.test/page.html";

fn startPage(body: []const u8) !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(body, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

fn run(browser: *browser_mod.Browser, source: []const u8) !void {
    const held = try browser.evaluateScript(source);
    held.release();
}

fn truthy(browser: *browser_mod.Browser, source: []const u8) !bool {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.toBoolean(realm, held.borrow());
}

fn waitFor(browser: *browser_mod.Browser, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        if (try truthy(browser, source)) return;
        try loop_settle.settle(browser);
    }
    return error.TimedOut;
}

fn expectString(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn instanceOf(browser: *browser_mod.Browser, source: []const u8) !*runtime.Instance {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

test "evt657 r4: a document that takes a destroyed one's address is asked about for itself" {
    const browser = try startPage("<!doctype html><iframe id=f srcdoc='<p>0'></iframe>");
    defer browser.deinit();
    try run(browser, "globalThis.ran = 0; globalThis.frame = document.getElementById('f');");
    try waitFor(browser, "frame.contentDocument.body?.textContent === '0'");

    const Seen = struct { address: *runtime.Instance, generation: u64 };
    var seen: std.ArrayListUnmanaged(Seen) = .empty;
    defer seen.deinit(testing.allocator);
    var reused = false;
    var i: usize = 0;
    var source: [256]u8 = undefined;
    // counted wait: a round is a document, until one takes the address of another.
    while (i < 60 and !reused) : (i += 1) {
        const document = try instanceOf(browser, "frame.contentDocument");
        const generation = runtime.SlabAllocator.generationOf(document);
        for (seen.items) |old| {
            if (old.address != document) continue;
            try testing.expect(old.generation != generation);
            // The old one is gone, whatever lives at its address now.
            try testing.expectEqual(Activity.gone, dom.document_activity.activity(document, old.generation));
            reused = true;
        }
        try testing.expectEqual(Activity.fully_active, dom.document_activity.activity(document, generation));
        // A dispatch on it runs its listeners, and keeps the answer; asked
        // again, the kept answer is still not the old document's.
        try run(browser, "frame.contentDocument.addEventListener('ping', () => { ran++; }); frame.contentDocument.dispatchEvent(new Event('ping'));");
        try expectString(browser, "String(ran)", try std.fmt.bufPrint(&source, "{d}", .{i + 1}));
        for (seen.items) |old| {
            if (old.address == document) try testing.expectEqual(Activity.gone, dom.document_activity.activity(document, old.generation));
        }
        if (reused) break;
        try seen.append(testing.allocator, .{ .address = document, .generation = generation });

        // Its navigation destroys it; the collector takes it.
        try run(browser, try std.fmt.bufPrint(&source, "frame.srcdoc = '<p>{d}'", .{i + 1}));
        try waitFor(browser, try std.fmt.bufPrint(&source, "frame.contentDocument.body?.textContent === '{d}'", .{i + 1}));
        try run(browser, "TestUtils.gc(); TestUtils.gc();");
        try loop_settle.settle(browser);
    }
    try testing.expect(reused);
}

test "evt657 r4: another window's postMessage as a listener keeps the incumbent it was added under, dispatched from a third window's script" {
    const browser = try startPage("<!doctype html><iframe id=b srcdoc='<p>b'></iframe><iframe id=c srcdoc='<p>c'></iframe>");
    defer browser.deinit();
    // The listener is added by this page (its incumbent: the callback
    // context), runs b's postMessage, and is dispatched by c's script: the
    // message's source is this page, not the script on top of the stack and
    // not b. The event is a fourth argument, which postMessage ignores.
    try run(browser,
        \\globalThis.got = [];
        \\globalThis.b = document.getElementById('b').contentWindow;
        \\globalThis.c = document.getElementById('c').contentWindow;
        \\b.addEventListener('message', (e) => got.push([e.data, e.source === globalThis, e.source === b, e.source === c, e.origin === location.origin].join(':')));
        \\globalThis.target = document.body.appendChild(document.createElement('p'));
        \\target.addEventListener('ping', b.postMessage.bind(b, 'bound', '*', []));
        \\c.eval('globalThis.fire = (t) => { for (let i = 0; i < 3; i++) t.dispatchEvent(new Event("ping")); }');
        \\c.fire(target);
    );
    try waitFor(browser, "got.length === 3");
    try expectString(browser, "got.join(' ')", "bound:true:false:false:true bound:true:false:false:true bound:true:false:false:true");
    // And a script listener that calls it itself is its own incumbent: c's
    // function, added by this page.
    try run(browser,
        \\got.length = 0;
        \\const other = document.body.appendChild(document.createElement('p'));
        \\c.b = b;
        \\other.addEventListener('ping', c.eval('(function () { b.postMessage("script", "*"); })'));
        \\other.addEventListener('ping', () => b.postMessage('page', '*'));
        \\c.fire(other);
    );
    try waitFor(browser, "got.length === 6");
    try expectString(browser, "got.slice(0, 2).join(' ')", "script:false:false:true:true page:true:false:false:true");
}

test "evt657 r4: listeners of two frames on one target stop with their own frame, warm" {
    const browser = try startPage("<!doctype html><iframe id=b srcdoc='<p>b'></iframe><iframe id=c srcdoc='<p>c'></iframe>");
    defer browser.deinit();
    try expectString(browser,
        \\const log = [];
        \\globalThis.log = log;
        \\const make = (id) => { const w = document.getElementById(id).contentWindow; w.log = log; return w.eval('(function () { log.push("' + id + '"); })'); };
        \\const target = document.body.appendChild(document.createElement('p'));
        \\const b = make('b'), c = make('c');
        \\target.addEventListener('ping', b);
        \\target.addEventListener('ping', () => log.push('p'));
        \\target.addEventListener('ping', c);
        \\for (let i = 0; i < 3; i++) target.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\target.addEventListener('ping', () => document.getElementById('c').remove(), { capture: true, once: true });
        \\target.dispatchEvent(new Event('ping'));
        \\target.dispatchEvent(new Event('ping'));
        \\log.join('')
    , "bpcbpcbpc|bpbp");
}
