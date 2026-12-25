//! What a rule of the web refuses is told to a client in words (GitHub #1344): which rule it was, and what of the answer or of the policy it
//! was. Playwright's `page.on('console')` and the MCP tool list_console_messages hand on what Log.entryAdded says, and Playwright's
//! addScriptTag() fails with it. The words are Chrome 160's, which was asked for each of them:
//! wpt-results/lanes/cmds1/evidence/policies/{cors,csp}-chrome160.txt. (A frame has its whole address, where Chrome says its origin.)

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Held = @import("cmds1_held.zig").Held;
const Harness = @import("mcp1_harness.zig").Harness;
const Tab = @import("cmds1_tabs.zig").Tab;

const allow = "Access-Control-Allow-Origin: ";
const strict = "default-src 'self'; script-src 'self'; style-src 'self'; frame-src 'self'; base-uri 'none'\r\n";
const parsed =
    \\<!doctype html><title>parsed</title>
    \\<style>p { color: red }</style>
    \\<p>p
    \\<script>window.i = 1</script>
    \\<script nonce=a>function dye() { const s = document.createElement('style'); s.textContent = 'b { color: red }'; document.head.append(s) }
    \\dye()</script>
;
const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title><p>p", "" },
    .{ "/none", "x", "" },
    .{ "/none.js", "x = 1", "" },
    .{ "/worker.js", "onmessage = e => fetch(e.data).then(() => 'answered', e => e.name).then(postMessage)", "Content-Security-Policy: connect-src http://localhost:*/none\r\n" },
    .{ "/else", "x", allow ++ "http://else.example\r\n" },
    .{ "/two", "x", allow ++ "http://a.example\r\n" ++ allow ++ "http://b.example\r\n" },
    .{ "/invalid", "x", allow ++ "nonsense\r\n" },
    .{ "/star", "x", allow ++ "*\r\n" },
    .{ "/status", "x", events.status_line ++ "404 Not Found\r\n" ++ allow ++ "*\r\n" },
    .{ "/methods", "x", allow ++ "*\r\nAccess-Control-Allow-Methods: P T\r\n" },
    .{ "/headers", "x", allow ++ "*\r\nAccess-Control-Allow-Methods: PUT\r\nAccess-Control-Allow-Headers: x y\r\n" },
    .{ "/put", "x", allow ++ "*\r\nAccess-Control-Allow-Methods: PUT\r\nAccess-Control-Allow-Headers: x-other\r\n" },
    .{ "/moved", "", "Location: /none\r\n" ++ allow ++ "*\r\n" },
    .{ "/away", "", "Location: /nowhere\r\n" },
    .{ "/secret", "", "Location: http://name:word@127.0.0.1:1/star\r\n" ++ allow ++ "*\r\n" },
    .{ "/strict", "<!doctype html><title>strict</title><p id=t>p", "Content-Security-Policy: " ++ strict },
    .{ "/reported", "<!doctype html><title>reported</title><p id=t>p", "Content-Security-Policy-Report-Only: " ++ strict },
    .{ "/parsed", parsed, "Content-Security-Policy: default-src 'nonce-a' 'unsafe-inline'\r\n" },
    .{ "/deny", "deny", "X-Frame-Options: DENY\r\n" },
    .{ "/both", "both", "X-Frame-Options: DENY, SAMEORIGIN\r\n" },
    .{ "/bad", "bad", "X-Frame-Options: whatever\r\n" },
    .{ "/ancestors", "ancestors", "Content-Security-Policy: frame-ancestors 'none'\r\n" },
};

/// A page of the site, and what its client is told of what is refused.
const Refused = struct {
    fx: events.Fixture = .{},
    tab: Tab = undefined,
    /// The same server, at another origin.
    other: []const u8 = "",

    fn start(self: *Refused, path: []const u8) !void {
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.tab = .first(&self.fx);
        self.other = try self.tab.format("http://localhost:{d}", .{self.fx.site.listener.port()});
        for ([_][]const u8{ "Network.enable", "Log.enable" }) |method| _ = try self.tab.ok(method, .{});
        try self.tab.go(path);
    }

    fn stop(self: *Refused) void {
        self.fx.stop();
    }

    /// `text` with the site's two origins as the names that a test has for them.
    fn named(self: *Refused, text: []const u8) ![]const u8 {
        const arena = self.fx.arena_state.allocator();
        return std.mem.replaceOwned(u8, arena, try std.mem.replaceOwned(u8, arena, text, self.fx.origin, "SITE"), self.other, "OTHER");
    }

    fn real(self: *Refused, text: []const u8) ![]const u8 {
        const arena = self.fx.arena_state.allocator();
        return std.mem.replaceOwned(u8, arena, try std.mem.replaceOwned(u8, arena, text, "SITE", self.fx.origin), "OTHER", self.other);
    }

    const What = enum { log, requests_too };

    /// The log's entries - and the requests that failed - that `tab` heard since `from`, a line each.
    fn heard(self: *Refused, tab: Tab, from: usize, what: What) ![]const u8 {
        const arena = self.fx.arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        for (from..self.fx.rec.log.items.len) |i| {
            const event = self.fx.rec.at(i);
            const method = cdp.stringAt(event, "method") orelse continue;
            if (!std.mem.eql(u8, cdp.stringAt(event, "sessionId") orelse "", tab.session)) continue;
            if (std.mem.eql(u8, method, "Log.entryAdded")) {
                try out.print(arena, "{s} {s}", .{ cdp.stringAt(event, "params.entry.source").?, cdp.stringAt(event, "params.entry.level").? });
                if (cdp.stringAt(event, "params.entry.category")) |category| try out.print(arena, " {s}", .{category});
                try out.print(arena, ": {s}", .{cdp.stringAt(event, "params.entry.text").?});
                if (cdp.stringAt(event, "params.entry.url")) |url| try out.print(arena, " | {s}", .{url});
                if (cdp.at(event, "params.entry.lineNumber")) |line| try out.print(arena, ":{d}", .{line.integer});
                // The functions of the page's own script that did it, with the line that each was at.
                if (cdp.at(event, "params.entry.stackTrace.callFrames")) |stack| for (stack.array.items) |call| {
                    if (cdp.stringAt(call, "url").?.len > 0) try out.print(arena, " < {s}:{d}", .{ cdp.stringAt(call, "functionName").?, cdp.at(call, "lineNumber").?.integer });
                };
            } else if (what == .requests_too and std.mem.eql(u8, method, "Network.loadingFailed")) {
                try out.print(arena, "failed '{s}'", .{cdp.stringAt(event, "params.errorText").?});
                if (cdp.stringAt(event, "params.blockedReason")) |reason| try out.print(arena, " {s}", .{reason});
                if (cdp.stringAt(event, "params.corsErrorStatus.corsError")) |why| try out.print(arena, " {s} '{s}'", .{ why, cdp.stringAt(event, "params.corsErrorStatus.failedParameter").? });
            } else continue;
            try out.append(arena, '\n');
        }
        return self.named(out.items);
    }

    /// `script` comes to `answer`, and the client is told `lines` of what it did.
    fn expect(self: *Refused, script: []const u8, answer: []const u8, what: What, lines: []const u8) !void {
        errdefer std.debug.print("after {s}\n", .{script});
        const from = self.fx.rec.log.items.len;
        try self.tab.expect(answer, try self.real(script));
        try testing.expectEqualStrings(lines, try self.heard(self.tab, from, what));
    }

    /// CORS refuses the request for `url` that `script` makes: `why`, and Chrome's name of it with what it names.
    fn blocked(self: *Refused, script: []const u8, answer: []const u8, kind: []const u8, url: []const u8, why: []const u8, name: []const u8) !void {
        return self.expect(script, answer, .requests_too, try self.tab.format(
            \\javascript error cors: Access to {s} at '{s}' from origin 'SITE' has been blocked by CORS policy: {s} | SITE/p
            \\failed 'net::ERR_FAILED' {s}
            \\network error cors: Failed to load resource: net::ERR_FAILED | {s}
            \\
        , .{ kind, url, why, name, url }));
    }
};

const missing = "No 'Access-Control-Allow-Origin' header is present on the requested resource.";
const at_preflight = "Response to preflight request doesn't pass access control check: ";
const correct = " Have the server send the header with a valid value.";
const no_star = "The value of the 'Access-Control-Allow-Origin' header in the response must not be the wildcard '*' when the request's credentials mode is 'include'.";

test "a request that CORS refuses says which header it was, and what it said" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "/none", "", missing, "MissingAllowOriginHeader ''" },
        .{ "/else", "", "The 'Access-Control-Allow-Origin' header has a value 'http://else.example' that is not equal to the supplied origin." ++ correct, "AllowOriginMismatch 'http://else.example'" },
        .{ "/two", "", "The 'Access-Control-Allow-Origin' header contains multiple values 'http://a.example, http://b.example', but only one is allowed." ++ correct, "MultipleAllowOriginValues 'http://a.example, http://b.example'" },
        .{ "/invalid", "", "The 'Access-Control-Allow-Origin' header contains the invalid value 'nonsense'." ++ correct, "InvalidAllowOriginValue 'nonsense'" },
        .{ "/star", ", { credentials: 'include' }", no_star, "WildcardOriginNotAllowed ''" },
        .{ "/none", ", { method: 'PUT' }", at_preflight ++ missing, "PreflightMissingAllowOriginHeader ''" },
        .{ "/else", ", { method: 'PUT' }", at_preflight ++ "The 'Access-Control-Allow-Origin' header has a value 'http://else.example' that is not equal to the supplied origin." ++ correct, "PreflightAllowOriginMismatch 'http://else.example'" },
        .{ "/status", ", { method: 'PUT' }", at_preflight ++ "It does not have HTTP ok status.", "PreflightInvalidStatus ''" },
        .{ "/star", ", { method: 'PUT' }", "Method PUT is not allowed by Access-Control-Allow-Methods in preflight response.", "MethodDisallowedByPreflightResponse 'PUT'" },
        .{ "/methods", ", { method: 'PUT' }", "Cannot parse Access-Control-Allow-Methods response header field in preflight response.", "InvalidAllowMethodsPreflightResponse ''" },
        .{ "/headers", ", { method: 'PUT' }", "Cannot parse Access-Control-Allow-Headers response header field in preflight response.", "InvalidAllowHeadersPreflightResponse ''" },
        .{ "/put", ", { method: 'PUT', headers: { 'X-Mine': '1' } }", "Request header field x-mine is not allowed by Access-Control-Allow-Headers in preflight response.", "HeaderDisallowedByPreflightResponse 'x-mine'" },
        .{ "/put", ", { headers: { Authorization: '1' } }", "Request header field authorization is not allowed by Access-Control-Allow-Headers in preflight response.", "HeaderDisallowedByPreflightResponse 'authorization'" },
        // (Chrome says '' for the location.)
        .{ "/secret", "", "Redirect location 'http://127.0.0.1:1/star' contains a username and password, which is disallowed for cross-origin requests.", "RedirectContainsCredentials 'http://127.0.0.1:1/star'" },
    }) |case| {
        const path, const more, const why, const name = case;
        const script = try page.tab.format("fetch('OTHER{s}'{s}).then(() => 'answered', e => e.name)", .{ path, more });
        try page.blocked(script, "TypeError", "fetch", try page.tab.format("OTHER{s}", .{path}), why, name);
    }
    // The redirect that a preflight may not follow, and one that the request has followed.
    try page.blocked("fetch('OTHER/moved', { method: 'PUT' }).then(() => 'answered', e => e.name)", "TypeError", "fetch", "OTHER/moved", at_preflight ++ "Redirect is not allowed for a preflight request.", "PreflightDisallowedRedirect ''");
    try page.expect("fetch('OTHER/moved').then(() => 'answered', e => e.name)", "TypeError", .requests_too,
        \\javascript error cors: Access to fetch at 'OTHER/none' (redirected from 'OTHER/moved') from origin 'SITE' has been blocked by CORS policy: No 'Access-Control-Allow-Origin' header is present on the requested resource. | SITE/p
        \\failed 'net::ERR_FAILED' MissingAllowOriginHeader ''
        \\network error cors: Failed to load resource: net::ERR_FAILED | OTHER/none
        \\
    );
    // (An answer that is an error is the address's that it came from, too.)
    try page.expect("fetch('SITE/away').then(r => r.status)", "404", .requests_too, "network error: Failed to load resource: the server responded with a status of 404 (Not Found) | SITE/nowhere\n");
    // What the request's own mode, and its scheme, refuse.
    try page.expect("fetch('OTHER/star', { mode: 'same-origin' }).then(() => 'answered', e => e.name)", "TypeError", .requests_too,
        \\javascript error cors: Fetch API cannot load OTHER/star. Request mode is "same-origin" but the URL's origin is not same as the request origin SITE. | SITE/p
        \\failed '' origin
        \\
    );
    try page.expect("fetch('mine:thing').then(() => 'answered', e => e.name)", "TypeError", .requests_too,
        \\javascript error cors: Fetch API cannot load mine:thing. URL scheme "mine" is not supported. | SITE/p
        \\failed 'net::ERR_FAILED' CorsDisabledScheme ''
        \\network error cors: Failed to load resource: net::ERR_FAILED | mine:thing
        \\
    );
}

test "a request that CORS refuses is named for what makes it" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "script", "type: 'module', src: 'OTHER/none.js'", "script", "OTHER/none.js" },
        .{ "img", "crossorigin: '', src: 'OTHER/none'", "image", "OTHER/none" },
        .{ "link", "rel: 'stylesheet', crossorigin: '', href: 'OTHER/none?sheet'", "CSS stylesheet", "OTHER/none?sheet" },
        .{ "link", "rel: 'preload', as: 'font', crossorigin: '', href: 'OTHER/none?font'", "font", "OTHER/none?font" },
        .{ "link", "rel: 'preload', as: 'fetch', crossorigin: '', href: 'OTHER/none?preload'", "link element resource", "OTHER/none?preload" },
    }) |case| {
        const name, const attributes, const kind, const url = case;
        const script = "new Promise(done => {{ const e = document.createElement('{s}'); for (const [name, value] of Object.entries({{ {s} }})) e.setAttribute(name, value); e.onload = () => done('load'); e.onerror = () => done('error'); document.head.append(e); }})";
        try page.blocked(try page.tab.format(script, .{ name, attributes }), "error", kind, url, missing, "MissingAllowOriginHeader ''");
    }
    try page.blocked("new FontFace('mine', 'url(OTHER/none?face)').load().then(() => 'loaded', e => e.name)", "NetworkError", "font", "OTHER/none?face", missing, "MissingAllowOriginHeader ''");
    const request = "new Promise(done => {{ const x = new XMLHttpRequest; x.open('GET', 'OTHER{s}'); x.withCredentials = {}; x.onloadend = () => done(x.status); x.send(); }})";
    try page.blocked(try page.tab.format(request, .{ "/none", false }), "0", "XMLHttpRequest", "OTHER/none", missing, "MissingAllowOriginHeader ''");
    try page.blocked(try page.tab.format(request, .{ "/star", true }), "0", "XMLHttpRequest", "OTHER/star", no_star ++ " The credentials mode of requests initiated by the XMLHttpRequest is controlled by the withCredentials attribute.", "WildcardOriginNotAllowed ''");
    // A worker's session is told by its requests, for it has no log.
    const from = page.fx.rec.log.items.len;
    _ = try page.tab.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    try page.tab.run("window.w = new Worker('/worker.js')");
    const attached = page.fx.rec.at(try page.tab.hears("Target.attachedToTarget", from, &.{}));
    const worker: Tab = .{ .fx = &page.fx, .session = cdp.stringAt(attached, "params.sessionId").? };
    _ = try worker.ok("Network.enable", .{});
    for ([_][]const u8{ "none", "star" }) |path| {
        try page.tab.expect("TypeError", try page.tab.format("new Promise(done => {{ w.onmessage = e => done(e.data); w.postMessage('{s}/{s}'); }})", .{ page.other, path }));
        _ = try worker.hears("Network.loadingFailed", from, &.{});
    }
    try testing.expectEqualStrings("failed 'net::ERR_FAILED' MissingAllowOriginHeader ''\nfailed '' csp\n", try page.heard(worker, from, .requests_too));
}

const at = " violates the following Content Security Policy directive";
const one_of = " Either the 'unsafe-inline' keyword, a hash ('sha256-";
const or_nonce = "'), or a nonce ('nonce-...') is required to enable inline execution.";
const no_connect = "\"default-src 'self'\". Note that 'connect-src' was not explicitly set, so 'default-src' is used as a fallback.";

test "what a content security policy blocks, or would block, says by which directive and what would let it in" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    const Case = struct {
        script: []const u8,
        /// Under the policy that blocks, and under the one that reports.
        answers: [2][]const u8,
        text: []const u8,
        /// A request that is blocked has no answer, and says so itself.
        request: bool = false,
    };
    const cases = [_]Case{
        // Text in the page: the hashes are the ones that Chrome says.
        .{
            .script = "(s => { s.textContent = 'window.i = 1'; document.head.append(s); return window.i })(document.createElement('script'))",
            .answers = .{ "undefined", "1" },
            .text = "Executing inline script" ++ at ++ " 'script-src 'self''." ++ one_of ++ "rvqgfGhFVWWVbJ5WL/AZL0mRVFB3sFRKNli1Ishb1XY=" ++ or_nonce,
        },
        .{
            .script = "(s => { s.textContent = 'p { color: red }'; document.head.append(s); return s.sheet !== null })(document.createElement('style'))",
            .answers = .{ "false", "true" },
            .text = "Applying inline style" ++ at ++ " 'style-src 'self''." ++ one_of ++ "ngewhhP73WDIbgwseeu52VAAJgKdGUsu1IUQQsAm8m4=" ++ or_nonce,
        },
        .{
            .script = "(t.setAttribute('style', 'color: red'), t.style.color)",
            .answers = .{ "", "red" },
            .text = "Applying inline style" ++ at ++ " 'style-src 'self''." ++ one_of ++ "NerDAUWfwD31YdZHveMrq0GLjsNFMwxLpZl0dPUeCcw=" ++ or_nonce ++ " Note that hashes do not apply to event handlers, style attributes and javascript: navigations unless the 'unsafe-hashes' keyword is present.",
        },
        // An address: with the directive that is there in the place of the one that is not.
        .{
            .script = "new Promise(done => { const s = document.createElement('script'); s.src = 'OTHER/none.js?a=1#b'; s.onload = () => done('load'); s.onerror = () => done('error'); document.head.append(s); })",
            .answers = .{ "error", "load" },
            .text = "Loading the script 'OTHER/none.js?a=1'" ++ at ++ ": \"script-src 'self'\". Note that 'script-src-elem' was not explicitly set, so 'script-src' is used as a fallback.",
            .request = true,
        },
        .{ .script = "fetch('OTHER/star').then(() => 'answered', e => e.name)", .answers = .{ "TypeError", "answered" }, .text = "Connecting to 'OTHER/star'" ++ at ++ ": " ++ no_connect, .request = true },
        .{
            .script = "new Promise(done => { const x = new XMLHttpRequest; x.open('GET', 'OTHER/star?x'); x.onloadend = () => done(x.status); x.send(); })",
            .answers = .{ "0", "200" },
            .text = "Connecting to 'OTHER/star?x'" ++ at ++ ": " ++ no_connect,
            .request = true,
        },
        .{
            .script = "(b => { b.href = 'http://else.example/'; document.head.append(b); const is = document.baseURI === b.href; b.remove(); return is })(document.createElement('base'))",
            .answers = .{ "false", "true" },
            .text = "Setting the document's base URI to 'http://else.example/'" ++ at ++ ": \"base-uri 'none'\".",
        },
    };
    for ([_][]const u8{ "/strict", "/reported" }, 0..) |path, i| {
        try page.tab.go(path);
        const level, const end = ([2][2][]const u8{
            .{ "error", "The action has been blocked." },
            .{ "info", "The policy is report-only, so the violation has been logged but no further action has been taken." },
        })[i];
        for (cases) |case| try page.expect(case.script, case.answers[i], .requests_too, try page.tab.format("security {s}: {s} {s} | SITE{s}\n{s}", .{ level, case.text, end, path, if (case.request and i == 0) "failed '' csp\n" else "" }));
    }
    // A script is told what it may not evaluate by what it throws; a policy that only reports tells nobody but the console. (In a task of
    // the page's own: a client's script may evaluate whatever the policy.)
    const evaluates = "new Promise(done => setTimeout(() => { try { done(eval('1')) } catch (e) { done(e.name) } }))";
    try page.expect(evaluates, "1", .log, "security info: Evaluating a string as JavaScript" ++ at ++ " because 'unsafe-eval' is not an allowed source of script: \"script-src 'self'\". The policy is report-only, so the violation has been logged but no further action has been taken. | SITE/reported\n");
    try page.tab.go("/strict");
    try page.expect(evaluates, "EvalError", .log, "");
}

test "what a content security policy blocks is told with its place, and to a client that comes later too" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    const from = page.fx.rec.log.items.len;
    try page.tab.go("/parsed");
    const nonce = " 'default-src 'nonce-a' 'unsafe-inline''. Note that 'unsafe-inline' is ignored if either a hash or nonce value is present in the source list. The action has been blocked. | SITE/parsed";
    const lines = "security error: Applying inline style" ++ at ++ nonce ++ ":1\n" ++
        "security error: Executing inline script" ++ at ++ nonce ++ ":3\n" ++
        "security error: Applying inline style" ++ at ++ nonce ++ ":4 < dye:4 < :5\n";
    try testing.expectEqualStrings(lines, try page.heard(page.tab, from, .log));
    const late = try page.tab.another();
    const then = page.fx.rec.log.items.len;
    _ = try late.ok("Log.enable", .{});
    try testing.expectEqualStrings(lines, try page.heard(late, then, .log));
}

test "a frame that may not be shown says whose header keeps it out" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    const frame = "new Promise(done => {{ const f = document.createElement('iframe'); f.onload = () => done(f.contentDocument ? f.contentDocument.body.textContent : 'nothing'); f.src = '{s}'; document.body.append(f); }})";
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "SITE/deny", "nothing", "other error: Refused to display 'SITE/deny' in a frame because it set 'X-Frame-Options' to 'deny'. | SITE/deny\n" },
        .{ "SITE/both", "nothing", "other error: Refused to display 'SITE/both' in a frame because it set multiple 'X-Frame-Options' headers with conflicting values ('DENY, SAMEORIGIN'). Falling back to 'deny'. | SITE/both\n" },
        .{ "SITE/bad", "bad", "other error: Invalid 'X-Frame-Options' header encountered when loading 'SITE/bad': 'whatever' is not a recognized directive. The header will be ignored. | SITE/bad\n" },
        .{ "SITE/ancestors", "nothing", "security error: Framing 'SITE/ancestors'" ++ at ++ ": \"frame-ancestors 'none'\". The request has been blocked. | SITE/ancestors\n" },
    }) |case| {
        const url, const answer, const lines = case;
        try page.expect(try page.tab.format(frame, .{url}), answer, .log, lines);
    }
    try page.tab.go("/strict");
    try page.expect(try page.tab.format(frame, .{"OTHER/p"}), "nothing", .requests_too, "security error: Framing 'OTHER/p'" ++ at ++ ": \"frame-src 'self'\". The request has been blocked. | SITE/strict\nfailed 'net::ERR_BLOCKED_BY_CSP'\n");
}

test "a request that would be mixed content is told as that" {
    var page: Refused = .{};
    try page.start("/p");
    defer page.stop();
    // A site that the client alone answers for, as Playwright's route.fulfill() does.
    _ = try page.tab.ok("Fetch.enable", .{ .patterns = [_]struct { urlPattern: []const u8 }{.{ .urlPattern = "https://secure.test/*" }} });
    const from = page.fx.rec.log.items.len;
    const going = try page.tab.tell("Page.navigate", .{ .url = "https://secure.test/p" });
    const paused = cdp.at(page.fx.rec.at(try page.tab.hears("Fetch.requestPaused", from, &.{})), "params").?;
    const held: Held = .{ .tab = page.tab, .id = cdp.stringAt(paused, "requestId").?, .headers = .null, .paused = paused };
    try held.answer(200, &.{.{ .name = "Content-Type", .value = "text/html" }}, "<!doctype html><title>secure</title><link rel=icon href=data:,>");
    _ = try page.tab.answerAt(going);
    _ = try page.tab.hears("Page.loadEventFired", from, &.{});
    for ([_][2][]const u8{
        .{ "fetch('http://other.test/x').then(() => 'answered', e => e.name)", "resource" },
        .{ "new Promise(done => { const x = new XMLHttpRequest; x.open('GET', 'http://other.test/x'); x.onerror = () => done('TypeError'); x.send(); })", "XMLHttpRequest endpoint" },
    }) |case| {
        const script, const kind = case;
        try page.expect(script, "TypeError", .requests_too, try page.tab.format(
            \\security error: Mixed Content: The page at 'https://secure.test/p' was loaded over HTTPS, but requested an insecure {s} 'http://other.test/x'. This request has been blocked; the content must be served over HTTPS. | https://secure.test/p
            \\failed '' mixed-content
            \\
        , .{kind}));
    }
}

test "list_console_messages has what a policy blocked" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    var r = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<meta http-equiv=Content-Security-Policy content=\\\"script-src 'none'\\\"><script>1</script>\"}");
    try testing.expect(!r.is_error);
    r = try h.tool("list_console_messages", "{\"pageId\":1}");
    try testing.expectEqualStrings("## Console messages\nShowing 1-1 of 1 (Page 1 of 1).\nmsgid=1 [error] Executing inline script" ++ at ++ " 'script-src 'none''." ++ one_of ++ "a4ayc/80/OGda4BO/1o/V0etpOqiLx1JwB5S3beHW0s=" ++ or_nonce ++ " The action has been blocked. (0 args)", r.text);
}
