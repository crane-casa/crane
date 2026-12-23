//! Lane bst598 (GitHub #766): an element's state or style changes in a document whose realm has ended: a page that goes with
//! its select's picker open closes it in its last steps, and a script may hold the elements of a frame that is gone. The
//! style invalidation remembers for each document that its styles take serials, as its realm's counter does; the counter
//! goes with the realm, and the document, which may live on, takes none from there (dom/style/invalidation.zig
//! `countsSerials`).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const activation = @import("html").user_activation;
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;
const loop_settle = @import("loop_settle.zig");

const base_url = "https://bst598-ended-realm.test/page.html";

fn load(browser: *Browser, source: []const u8) !void {
    try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoContext).loadHTML(source, .{ .base_url = base_url });
}

fn expectText(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const context = browser.current_context orelse return error.NoContext;
    const text = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, text);
}

/// A select whose picker is open, in a document whose styles were read between changes of what its sheet names.
const markup =
    \\<!doctype html><style>select, select::picker(select) { appearance: base-select } .a { color: red } select:open { left: 1px }</style>
    \\<body><select id=s><option>one<option>two</select>
    \\<script>
    \\  for (const name of ['a', 'b', 'a', 'b']) { s.className = name; getComputedStyle(s).color; s.selectedIndex ^= 1; getComputedStyle(s).left; }
    \\</script>
;

fn openPicker(browser: *Browser) !void {
    activation.notifyActivation(browser.current_context.?.document_instance orelse return error.NoDocument);
    try expectText(browser, "s.showPicker(); s.matches(':open') + ' ' + getComputedStyle(s).left", "true 1px");
}

fn pickerOpenWhenThePageGoes() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    // Navigated away from, twice, and then the Browser's end.
    for (0..3) |_| {
        try load(browser, markup);
        try openPicker(browser);
    }
    try load(browser, "<!doctype html><p id=p>next");
    try expectText(browser, "TestUtils.gc(); TestUtils.gc(); p.textContent", "next");
    try loop_settle.settle(browser);
    try expectText(browser, "TestUtils.gc(); TestUtils.gc(); p.textContent", "next");
    try load(browser, markup);
    try openPicker(browser);
}

test "bst598 ended realm: a select's picker is open when its page goes" {
    try onFreshThread(pickerOpenWhenThePageGoes);
}

fn elementsOfAFrameThatWent() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try load(browser, "<!doctype html><body>");
    try expectText(browser,
        \\const f = document.body.appendChild(document.createElement('iframe')), d = f.contentDocument, w = f.contentWindow;
        \\d.head.innerHTML = '<style>.a { color: red } :checked { top: 1px } [title] { top: 2px }</style>';
        \\const p = d.body.appendChild(d.createElement('p')), c = d.body.appendChild(d.createElement('input')); c.type = 'checkbox';
        \\var change = (n) => { p.className = 'ab'[n % 2]; p.style.left = n + 'px'; p.style.color = n % 2 ? 'blue' : ''; p.title = n; c.checked = n % 2; p.setAttribute('data-n', n); };
        \\for (let n = 0; n < 6; n++) { change(n); w.getComputedStyle(p).color + w.getComputedStyle(c).top; }
        \\w.getComputedStyle(p).color
    , "rgb(0, 0, 255)");
    const after = "for (let n = 0; n < 6; n++) change(n); p.setAttribute('style', 'top: 3px'); p.style.color = 'green'; p.remove(); d.body.append(p); p.style.cssText + p.getAttribute('style') + c.checked";
    try expectText(browser, "f.remove(); " ++ after, "top: 3px; color: green;top: 3px; color: green;true");
    try loop_settle.settle(browser);
    try expectText(browser, "TestUtils.gc(); " ++ after, "top: 3px; color: green;top: 3px; color: green;true");
    try loop_settle.settle(browser);
    try expectText(browser, after, "top: 3px; color: green;top: 3px; color: green;true");
}

test "bst598 ended realm: script changes the elements of a frame that is gone" {
    try onFreshThread(elementsOfAFrameThatWent);
}
