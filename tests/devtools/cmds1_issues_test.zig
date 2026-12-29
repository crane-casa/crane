//! What a client that asks for a page's issues hears (Audits.issueAdded; GitHub #49): a policy's violations, what a response's own policy kept
//! out, a document in quirks mode, and the fields and labels of its forms. What Chrome 160 says of 40 pages and of 68 forms is in
//! wpt-results/lanes/cmds1/evidence/issues49. (Firefox and Safari do not speak this protocol.)

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const strict = "<!doctype html><title>x</title>";
const pages = [_]events.Page{
    .{ "/nothing", strict ++ "<p>x", "" },
    .{ "/quirks", "<title>q</title><p>x", "" },
    .{ "/limited", "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Transitional//EN\" \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd\"><title>l</title>", "" },
    .{ "/framed", strict ++ "<iframe src=/quirks></iframe>", "" },
    .{ "/policy", strict ++ "<script>1</script><img src='http://b.test/x'>", "Content-Security-Policy: script-src 'self'; img-src 'self'\r\n" },
    .{ "/reported", strict ++ "<script>1</script>", "Content-Security-Policy-Report-Only: script-src 'self'\r\n" },
    .{ "/evals", strict ++ "<script nonce=a>try { eval('1') } catch (e) {}</script>", "Content-Security-Policy: script-src 'nonce-a'\r\n" },
    .{ "/embeds", strict ++ "<img src=/asked>", "Cross-Origin-Embedder-Policy: require-corp\r\n" },
    .{ "/asked", "x", "" },
};

/// The issues that `tab` has heard of since `from`, a line each: what matters of each by its kind.
fn heard(tab: Tab, from: usize) ![]const u8 {
    const arena = tab.fx.arena_state.allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (tab.fx.rec.log.items[from..], from..) |_, i| {
        const event = tab.fx.rec.at(i);
        if (!std.mem.eql(u8, cdp.stringAt(event, "method") orelse continue, "Audits.issueAdded")) continue;
        if (!std.mem.eql(u8, cdp.stringAt(event, "sessionId") orelse "", tab.session)) continue;
        const issue = cdp.at(event, "params.issue").?;
        try out.appendSlice(arena, cdp.stringAt(issue, "code").?);
        for ([_][2][]const u8{
            .{ "limited", "quirksModeIssueDetails.isLimitedQuirksMode" },
            .{ "", "genericIssueDetails.errorType" },
            .{ "attribute", "genericIssueDetails.violatingNodeAttribute" },
            .{ "", "contentSecurityPolicyIssueDetails.violatedDirective" },
            .{ "", "contentSecurityPolicyIssueDetails.contentSecurityPolicyViolationType" },
            .{ "blocked", "contentSecurityPolicyIssueDetails.blockedURL" },
            .{ "reported", "contentSecurityPolicyIssueDetails.isReportOnly" },
            .{ "", "blockedByResponseIssueDetails.reason" },
        }) |field| {
            const value = cdp.at(issue, try tab.format("details.{s}", .{field[1]})) orelse continue;
            switch (value) {
                .bool => |is| if (is) try out.print(arena, " {s}", .{if (field[0].len != 0) field[0] else "true"}),
                .string => |text| if (text.len != 0) try out.print(arena, " {s}", .{text}),
                else => {},
            }
        }
        try out.append(arena, '\n');
    }
    return out.items;
}

test "a client that asks for a page's issues hears of its policies' violations and of its documents in quirks mode" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Audits.enable", .{});
    for ([_][2][]const u8{
        .{ "/nothing", "" },
        .{ "/quirks", "QuirksModeIssue\n" },
        .{ "/limited", "QuirksModeIssue limited\n" },
        .{ "/framed", "QuirksModeIssue\n" },
        .{ "/policy", "ContentSecurityPolicyIssue script-src-elem kInlineViolation\nContentSecurityPolicyIssue img-src kURLViolation http://b.test/x\n" },
        .{ "/reported", "ContentSecurityPolicyIssue script-src-elem kInlineViolation reported\n" },
        .{ "/evals", "ContentSecurityPolicyIssue script-src kEvalViolation\n" },
    }) |one| {
        errdefer std.debug.print("{s}\n", .{one[0]});
        const from = fx.rec.log.items.len;
        try tab.go(one[0]);
        try testing.expectEqualStrings(one[1], try heard(tab, from));
        // A client that comes later hears the same.
        const late = try tab.another();
        const then = fx.rec.log.items.len;
        _ = try late.ok("Audits.enable", .{});
        try testing.expectEqualStrings(one[1], try heard(late, then));
        try late.detach();
    }
}

test "an issue names the element, its place in the page and the frame" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Audits.enable", .{});
    var from = fx.rec.log.items.len;
    try tab.go("/policy");
    const inline_one = cdp.at(fx.rec.at(try tab.hears("Audits.issueAdded", from, &.{.{ .path = "params.issue.code", .equals = "ContentSecurityPolicyIssue" }})), "params.issue.details.contentSecurityPolicyIssueDetails").?;
    errdefer std.debug.print("{f}\n", .{std.json.fmt(inline_one, .{})});
    // From 0, as Chrome counts them: right behind the tag.
    try testing.expectEqual(0, cdp.at(inline_one, "sourceCodeLocation.lineNumber").?.integer);
    try testing.expectEqual(@as(i64, strict.len + "<script>".len), cdp.at(inline_one, "sourceCodeLocation.columnNumber").?.integer);
    try testing.expectEqualStrings(try tab.format("{s}/policy", .{fx.origin}), cdp.stringAt(inline_one, "sourceCodeLocation.url").?);
    const node = try tab.ok("DOM.describeNode", .{ .backendNodeId = cdp.at(inline_one, "violatingNodeId").?.integer });
    try testing.expectEqualStrings("SCRIPT", cdp.stringAt(node, "node.nodeName").?);
    from = fx.rec.log.items.len;
    try tab.go("/framed");
    const quirks = cdp.at(fx.rec.at(try tab.hears("Audits.issueAdded", from, &.{})), "params.issue.details.quirksModeIssueDetails").?;
    const tree = try tab.ok("Page.getFrameTree", .{});
    const child = cdp.at(tree, "frameTree.childFrames").?.array.items[0];
    try testing.expectEqualStrings(cdp.stringAt(child, "frame.id").?, cdp.stringAt(quirks, "frameId").?);
    try testing.expectEqualStrings(cdp.stringAt(child, "frame.loaderId").?, cdp.stringAt(quirks, "loaderId").?);
}

test "a response that its own policy, or the document's for want of one, keeps out is told with the rule" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const elsewhere = try events.Site.start(testing.allocator, &.{ .{ "/own", "x", "Cross-Origin-Resource-Policy: same-origin\r\n" }, .{ "/site", "x", "Cross-Origin-Resource-Policy: same-site\r\n" }, .{ "/none", "x", "" } });
    defer elsewhere.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Network.enable", .{});
    _ = try tab.ok("Log.enable", .{});
    _ = try tab.ok("Audits.enable", .{});
    for ([_][4][]const u8{
        .{ "/nothing", "/own", "corp-not-same-origin", "CorpNotSameOrigin" },
        .{ "/nothing", "/site", "corp-not-same-site", "CorpNotSameSite" },
        .{ "/embeds", "/none", "corp-not-same-origin-after-defaulted-to-same-origin-by-coep", "CorpNotSameOriginAfterDefaultedToSameOriginByCoep" },
    }) |one| {
        errdefer std.debug.print("{s} {s}\n", .{ one[0], one[1] });
        try tab.go(one[0]);
        const from = fx.rec.log.items.len;
        const url = try tab.format("http://localhost:{d}{s}", .{ elsewhere.listener.port(), one[1] });
        try tab.expect("kept out", try tab.format("new Promise(r => {{ const i = new Image; i.onerror = () => r('kept out'); i.onload = r; i.src = '{s}' }})", .{url}));
        const failed = fx.rec.at(try tab.hears("Network.loadingFailed", from, &.{}));
        try testing.expectEqualStrings(one[2], cdp.stringAt(failed, "params.blockedReason").?);
        const error_text = try tab.format("net::ERR_BLOCKED_BY_RESPONSE.{s}", .{one[3]["Corp".len..]});
        try testing.expectEqualStrings(error_text, cdp.stringAt(failed, "params.errorText").?);
        const said = fx.rec.at(try tab.hears("Log.entryAdded", from, &.{}));
        try testing.expectEqualStrings(try tab.format("Failed to load resource: {s}", .{error_text}), cdp.stringAt(said, "params.entry.text").?);
        const issue = cdp.at(fx.rec.at(try tab.hears("Audits.issueAdded", from, &.{})), "params.issue.details.blockedByResponseIssueDetails").?;
        try testing.expectEqualStrings(one[3], cdp.stringAt(issue, "reason").?);
        try testing.expectEqualStrings(url, cdp.stringAt(issue, "request.url").?);
        try testing.expectEqualStrings(cdp.stringAt(failed, "params.requestId").?, cdp.stringAt(issue, "request.requestId").?);
    }
}

test "a form's fields and labels that a browser cannot use are told, and again when a client asks" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Audits.enable", .{});
    try tab.go("/nothing");
    const empty = "GenericIssue FormEmptyIdAndNameAttributesForInputError\n";
    const twice = "GenericIssue FormDuplicateIdForInputError id\n";
    for ([_][2][]const u8{
        .{ "<input>", empty },
        .{ "<input type=date>", empty },
        .{ "<input name='' type=PASSWORD disabled hidden>", empty },
        .{ "<form><textarea></textarea><select></select></form>", empty ++ empty },
        .{ "<input type=checkbox><input type=radio><input type=hidden><input type=submit><input type=range><input type=TIME><button>x</button><output></output>", "" },
        .{ "<input id=q><input name=q>", "" },
        .{ "<input id=q><input id=q><input id=q>", twice ++ twice ++ twice },
        .{ "<p id=q></p><input id=q><button id=q></button>", "" },
        .{ "<label for=nobody>x</label><input id=q>", "GenericIssue FormLabelForMatchesNonExistingIdError for\n" },
        .{ "<label for=nobody>x</label>", "" },
        .{ "<label for=''>x</label><input id=q>", "GenericIssue FormLabelForMatchesNonExistingIdError for\n" },
        .{ "<label for=q>x</label><input name=q>", "GenericIssue FormLabelForNameError for\n" },
        .{ "<label for=q>x</label><input id=q>", "" },
        .{ "<label for=q>x</label><input type=checkbox id=q><input id=z>", "" },
        .{ "<label>x</label><input id=q>", "GenericIssue FormLabelHasNeitherForNorNestedInputError\n" },
        .{ "<label>x<input id=q></label>", "" },
        .{ "<p id=a></p><input id=q aria-labelledby='a b'>", "GenericIssue FormAriaLabelledByToNonExistingIdError aria-labelledby\n" },
        .{ "<p id=a></p><input id=q aria-labelledby=a><button aria-labelledby=b>x</button>", "" },
        .{ "<input id=q autocomplete=''>", "GenericIssue FormAutocompleteAttributeEmptyError autocomplete\n" },
        .{ "<input name=EMAIL>", "GenericIssue FormInputAssignedAutocompleteValueToIdOrNameAttributeError name\n" },
        .{ "<input name=email id=given-name>", "GenericIssue FormInputAssignedAutocompleteValueToIdOrNameAttributeError id\n" },
        .{ "<input name=email autocomplete=x><input type=checkbox name=email><input name=shipping>", "" },
        .{ "<div id=h></div>", empty },
    }) |one| {
        errdefer std.debug.print("{s}\n", .{one[0]});
        try tab.run(try tab.format("document.body.innerHTML = {f}; h = document.getElementById('h'); if (h) h.attachShadow({{ mode: 'open' }}).innerHTML = '<input>'", .{std.json.fmt(one[0], .{})}));
        const from = fx.rec.log.items.len;
        const answer = try tab.ok("Audits.checkFormsIssues", .{});
        try testing.expectEqual(0, cdp.at(answer, "formIssues").?.array.items.len);
        try testing.expectEqualStrings(one[1], try heard(tab, from));
    }
    // A hundred fields, and no more.
    try tab.run("document.body.innerHTML = '<input>'.repeat(400)");
    const from = fx.rec.log.items.len;
    _ = try tab.ok("Audits.checkFormsIssues", .{});
    try testing.expectEqual(100, std.mem.count(u8, try heard(tab, from), "\n"));
}
