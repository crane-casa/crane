//! The focus in frames that are not shown: a fragment of such a page takes the focus into it, and what has it there is no focusable area.
//! The look at the end of a task (dom.update_the_rendering `look`) has to find what the next update would take the focus from
//! (GitHub #1278).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const url = "https://parse2-focus-frames.test/page";

fn run(comptime html: []const u8, comptime steps: []const []const u8, comptime said: []const []const u8) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(html, .{ .base_url = url });
    try loop_settle.settle(browser);
    inline for (steps, said) |step, want| {
        const got = try page.evaluateScriptToString("String((() => {" ++ step ++ "})())", testing.allocator);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
        try loop_settle.settle(browser);
    }
}

/// The page of FileAPI/url/sandboxed-iframe.html: what is in the frame has its styles, and the change after the focus moves none of them.
fn hidden() !void {
    try run(
        \\<!doctype html><iframe id=outer style="display: none"></iframe><script>
        \\outer.srcdoc = '<!doctype html><body>text<iframe id=inner srcdoc="<a id=x>x</a><div style=height:5000px></div>"></iframe>';
        \\</script>
    , &.{
        \\const w = outer.contentWindow; w.getComputedStyle(w.inner).display;
        \\setTimeout(() => {
        \\  w.inner.contentWindow.location = 'about:srcdoc#x'; globalThis.had = w.document.activeElement.id;
        \\  w.document.body.firstChild.data = 'more';
        \\  setTimeout(() => { w.document.body.firstChild.data = 'and more'; });
        \\});
        \\return w.document.body.firstChild.data;
        ,
        "return had + ',' + outer.contentDocument.activeElement.localName + ',' + document.activeElement.localName;",
    }, &.{ "text", "inner,body,body" });
}

fn removed() !void {
    try run(
        \\<!doctype html><body><iframe id=outer srcdoc='<!doctype html><body><iframe id=inner srcdoc="<a id=x>x</a><div style=height:5000px></div>"></iframe>'></iframe>
    , &.{
        "globalThis.gone = 0; outer.contentWindow.onpagehide = () => { gone++; }; outer.contentWindow.inner.contentWindow.location = 'about:srcdoc#x'; return outer.contentWindow.inner.contentWindow.location.hash;",
        "return outer.contentDocument.activeElement.id + document.activeElement.id;",
        "outer.remove(); return gone + document.activeElement.localName;",
    }, &.{ "#x", "innerouter", "1body" });
}

fn hiddenLater() !void {
    try run(
        \\<!doctype html><body><iframe id=outer srcdoc='<!doctype html><body><iframe id=inner srcdoc="<a id=x>x</a><div style=height:5000px></div>"></iframe>'></iframe>
    , &.{
        "outer.contentWindow.inner.contentWindow.location = 'about:srcdoc#x'; return outer.contentWindow.inner.contentWindow.location.hash;",
        "outer.style.display = 'none'; return outer.contentDocument.activeElement.id;",
        "outer.contentDocument.body.append('more'); return document.activeElement.localName;",
        "outer.contentDocument.body.append('more'); return document.activeElement.localName;",
    }, &.{ "#x", "inner", "body", "body" });
}

/// A box that its user scrolls has the focus as long as there is more in it than it shows, whatever its styles are.
fn emptied() !void {
    try run(
        \\<!doctype html><body><div id=box style="height: 50px; overflow: auto"><p id=text style="height: 500px">x</p></div>
    , &.{
        "box.focus(); return document.activeElement.id;",
        "text.firstChild.data = 'y'; return document.activeElement.id;",
        "text.remove(); return document.activeElement.id;",
        "return document.activeElement.localName;",
    }, &.{ "box", "box", "box", "body" });
}

test "parse2_focus_in_frames: a scroll container has the focus until there is no more in it than it shows" {
    try helpers.onFreshThread(emptied);
}

test "parse2_focus_in_frames: a fragment takes the focus into a frame that is not shown" {
    try helpers.onFreshThread(hidden);
}

test "parse2_focus_in_frames: a frame goes that has the focus in one of its own" {
    try helpers.onFreshThread(removed);
}

test "parse2_focus_in_frames: a frame is hidden that has the focus in one of its own" {
    try helpers.onFreshThread(hiddenLater);
}
