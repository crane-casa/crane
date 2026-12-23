//! Long Animation Frames ends a frame with its task unless "updating the rendering of document's node navigable" is to follow (3.2.1
//! "record task end time"): of the document's OWN navigable (lane parse2, found with GitHub #154). A popup is on its opener's event loop
//! and has a frame clock of its own: an update of the opener renders nothing of the popup, and is no reason to leave its frame open.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");

/// The opener asks for a frame in each of its frames: an update of it is always coming.
const page_markup =
    \\<!doctype html><script>
    \\const again = () => requestAnimationFrame(again);
    \\again();
    \\const popup = window.open('about:blank');
    \\var done = false;
    \\// Of the popup's realm.
    \\// wall-clock: lower bound: a frame is reported when it took 50 ms (Long Animation Frames 3.2.1), so this one takes them.
    \\const busy = new popup.Function("const t = performance.now(); while (performance.now() - t < 60); opener.done = true;");
    \\const show = () => popup.performance.getEntriesByType('long-animation-frame').map((f) => f.scripts.map((s) => s.invokerType).join('+')).join();
    \\</script>
;

/// Run `action` in the opener, turn the loop until it says it is done, and then as long again as a frame of the popup would take to be
/// reported: the popup's long frames, each as the kinds of its scripts.
fn longFramesAfter(action: []const u8, expected: []const u8) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(page_markup, .{ .base_url = "http://example.test/opener" });
    // The popup's own first update, if it has one, is over.
    for (0..10) |_| _ = try browser.runEventLoopBlocking(10);
    try page.runScript(action);
    var turns: usize = 0;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the action's end")) : (turns += 1) {
        _ = try browser.runEventLoopBlocking(10);
        const seen = try page.evaluateScriptToString("done + ' ' + show()", testing.allocator);
        defer testing.allocator.free(seen);
        if (std.mem.startsWith(u8, seen, "true") and turns >= 5) return testing.expectEqualStrings(expected, seen);
    }
    return error.TheActionNeverEnded;
}

test "a popup's long task is a long frame of its own while its opener has an update coming" {
    try longFramesAfter("popup.setTimeout(busy)", "true user-callback");
}

test "an event in a popup ends its frame, whatever its opener has coming: the long one after it is reported" {
    // Two events that the opener's script fires: one that nobody hears, in a task of its own, and one with a long listener.
    try longFramesAfter(
        \\const form = popup.document.body.appendChild(popup.document.createElement('form'));
        \\form.reset();
        \\setTimeout(() => { form.addEventListener('reset', busy); form.reset(); });
    , "true event-listener");
}
