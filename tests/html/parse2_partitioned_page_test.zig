//! Partitioned cookies of a page (CHIPS; GitHub #235): what document.cookie and the Cookie Store set with `Partitioned` is in the partition of
//! the site at the top, which the jar has beside the cookie, and what either reads is of that one.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const Browser = @import("browser").Browser;

fn page() !void {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const url = "https://www.web-platform.test:8443/dir/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body>", .{ .base_url = url });
    try context.runScript(
        \\globalThis.answer = 'pending';
        \\(async () => {
        \\  const said = [];
        \\  document.cookie = 'one=1; Secure; Path=/; Partitioned'; document.cookie = 'open=1; Path=/; Partitioned'; document.cookie = 'plain=1; Path=/';
        \\  said.push(document.cookie);
        \\  await cookieStore.set({ name: 'two', value: '2', partitioned: true });
        \\  await cookieStore.set({ name: 'two', value: '3' });
        \\  said.push(document.cookie, (await cookieStore.getAll('two')).map(c => c.value).join());
        \\  await cookieStore.delete({ name: 'two', partitioned: true }); said.push(document.cookie);
        \\  document.cookie = 'one=; Max-Age=0; Secure; Path=/'; said.push(document.cookie);
        \\  document.cookie = 'one=; Max-Age=0; Secure; Path=/; Partitioned'; said.push(document.cookie);
        \\  document.cookie = 'left=1; Secure; Path=/; Partitioned';
        \\  return said.join('\n');
        \\})().then(v => { answer = v; }, e => { answer = 'failed: ' + e; });
    );
    try @import("loop_settle.zig").settle(browser);
    const answer = try context.evaluateScriptToString("answer", testing.allocator);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\one=1; plain=1
        \\one=1; plain=1; two=2; two=3
        \\2,3
        \\one=1; plain=1; two=3
        \\one=1; plain=1; two=3
        \\plain=1; two=3
    , answer);
    const left = for (browser.cookie_jar.cookies.items) |cookie| {
        if (std.mem.eql(u8, cookie.name, "left")) break cookie;
    } else return error.NoCookie;
    const partition = left.partition_key orelse return error.NoPartition;
    try testing.expectEqualStrings("https://web-platform.test", partition.top_level_site);
    try testing.expect(!partition.has_cross_site_ancestor);
}

test "a page's partitioned cookies are its site's, beside the others (GitHub #235)" {
    try helpers.onFreshThread(page);
}
