//! A request of a page has a copy of the page's policies: with the page's own directives (csp.DirectiveSet.share), and not each parsed again. A page of many
//! scripts, pictures and fetches, whose policy names a hundred servers, spent up to 6% of its thread's work on that.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const fetch = @import("fetch");

fn objectOf(page: anytype, realm: runtime.Context, name: []const u8) !*runtime.Instance {
    const owned = try page.evaluateScript(name);
    defer owned.release();
    return engine.convertToPlatformObject(realm, owned.value) orelse error.NoObject;
}

test "a page's request has the directives of the page's policies, as its page changes them" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><head><meta http-equiv=Content-Security-Policy content=\"img-src https://a.test; connect-src 'self'\"></head><body></body>", .{ .base_url = "https://example.test/page.html" });
    const realm = browser.getRealm() orelse return error.NoRealm;
    const window = try objectOf(page, realm, "window");
    const document = try objectOf(page, realm, "document");
    const own = dom.policy_containers.of(document) orelse return error.NoContainer;
    try testing.expectEqual(@as(usize, 1), own.csp_list.policies.items.len);

    var client = try dom.global_settings.requestClient(window);
    defer client.deinit();
    const early = try fetch.internal.InternalRequest.init(document.ctx.allocator, "https://b.test/picture.png");
    defer early.deinit();
    try fetch.internal.populateRequestFromClient(early, client.request);
    const copied = &early.policy_container.container.csp_list;
    try testing.expect(copied.policies.items[0].getDirective("img-src").? == own.csp_list.policies.items[0].getDirective("img-src").?);

    // What the page adds later is not the earlier request's.
    try page.runScript("{ const meta = document.createElement('meta'); meta.httpEquiv = 'Content-Security-Policy'; meta.content = 'img-src b.test'; document.head.append(meta); }");
    try testing.expectEqual(@as(usize, 2), own.csp_list.policies.items.len);
    try testing.expectEqual(@as(usize, 1), copied.policies.items.len);
}
