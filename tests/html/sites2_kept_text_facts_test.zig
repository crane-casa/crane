//! What rendered text asks of an element's style is kept beside that (dom/style/text_facts.zig `Code`), and the walk of `innerText` that comes again reads it there. In a form
//! it did not: its styles hang on what its controls hold, so the walk goes by the styles' reader, and made the facts of each element anew. It looked the element up once more as
//! well for what rules write before and after it: 8 % of an `innerText` of a form.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const Browser = @import("browser").Browser;

fn eval(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const text = try browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "an innerText of a form that comes again makes nothing of the styles that stand" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions("https://facts.test/page.html", .window, .{ .skip_load = true });
    try browser.current_context.?.loadHTML("<!doctype html><style>input:invalid { outline: 1px solid red } .n { white-space: nowrap } .x::before { content: 'x' }</style><script>window.mql = matchMedia('all')</script>" ++
        "<form id=f><div><p>a <b>b</b> c</p></div><label>d <input required value=e></label><span class=n>f</span></form>", .{ .base_url = "https://facts.test/page.html" });
    const rare = (dom.style.engine.engineOf(browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine).rare orelse return error.NoRareState;
    try eval(browser, "for (let i = 0; i < 4; i++) f.innerText; JSON.stringify(f.innerText)", "\"a b c\\n\\nd f\"");
    const made, const proven = .{ rare.text_facts_made, rare.proven_walks };
    try eval(browser, "for (let i = 0; i < 10; i++) f.innerText; JSON.stringify(f.innerText)", "\"a b c\\n\\nd f\"");
    try testing.expect(rare.proven_walks >= proven + 11);
    try testing.expectEqual(made, rare.text_facts_made);
    // Another style has facts of its own, and one with a ::before.
    try eval(browser, "f.querySelector('b').style.display = 'block'; f.innerText; f.innerText; JSON.stringify(f.innerText)", "\"a\\nb\\nc\\n\\nd f\"");
    try eval(browser, "f.querySelector('b').style.display = ''; f.querySelector('.n').className = 'x'; f.innerText; f.innerText; JSON.stringify(f.innerText)", "\"a b c\\n\\nd f\"");
}
