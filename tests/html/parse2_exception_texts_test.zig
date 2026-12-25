//! What an exception of the platform says (GitHub #1359): the member that failed, in Chrome's shape, which programs match on, and what was wrong
//! with which value, in Crane's own words. Thirty-two of these forty calls said the name of the exception and nothing else ("SyntaxError:
//! SyntaxError"), in Chrome 159 and Firefox 162 none does (wpt-results/lanes/parse2/evidence/exception-messages-*.txt). For whoever drives a page
//! the message is all there is.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const url = "https://parse2-texts.test/page";

const rows = [_][2][]const u8{
    // A name, a selector, a token, a URL: the value is in the text.
    .{ "document.createElement('<')", "InvalidCharacterError: Failed to execute 'createElement' on 'Document': '<' is not a valid element name." },
    .{ "document.createElementNS('a', 'b:c:d')", "InvalidCharacterError: Failed to execute 'createElementNS' on 'Document': 'b:c:d' is not a valid element name." },
    .{ "document.createAttribute('')", "InvalidCharacterError: Failed to execute 'createAttribute' on 'Document': '' is not a valid attribute name." },
    .{ "document.body.setAttribute('', '')", "InvalidCharacterError: Failed to execute 'setAttribute' on 'Element': '' is not a valid attribute name." },
    .{ "document.querySelector('[')", "SyntaxError: Failed to execute 'querySelector' on 'Document': '[' is not a valid selector." },
    .{ "document.body.querySelectorAll('a >')", "SyntaxError: Failed to execute 'querySelectorAll' on 'Element': 'a >' is not a valid selector." },
    .{ "document.body.matches('::x(')", "SyntaxError: Failed to execute 'matches' on 'Element': '::x(' is not a valid selector." },
    .{ "document.body.closest('')", "SyntaxError: Failed to execute 'closest' on 'Element': '' is not a valid selector." },
    .{ "document.body.classList.add('a b')", "InvalidCharacterError: Failed to execute 'add' on 'DOMTokenList': The token 'a b' has white space in it." },
    .{ "document.body.classList.add('')", "SyntaxError: Failed to execute 'add' on 'DOMTokenList': A token must not be empty." },
    .{ "customElements.define('x', class extends HTMLElement {})", "SyntaxError: Failed to execute 'define' on 'CustomElementRegistry': 'x' is not a valid custom element name." },
    .{ "new URL('x')", "TypeError: Failed to construct 'URL': Invalid URL: 'x'." },
    .{ "new WebSocket('ftp://x')", "SyntaxError: Failed to construct 'WebSocket': The scheme of the URL must be 'ws', 'wss', 'http' or 'https', and 'ftp' is not." },
    .{ "new Headers({ 'a b': 'c' })", "TypeError: Failed to construct 'Headers': 'a b' is not a valid header name." },
    .{ "new Request('http://a:b@c/')", "TypeError: Failed to construct 'Request': A URL with a user name or a password in it cannot be requested: 'http://a:b@c/'." },
    .{ "navigator.sendBeacon('ftp://x')", "TypeError: Failed to execute 'sendBeacon' on 'Navigator': A beacon goes to an http: or https: URL only." },
    .{ "document.body.insertAdjacentHTML('x', '')", "SyntaxError: Failed to execute 'insertAdjacentHTML' on 'Element': The position must be 'beforebegin', 'afterbegin', 'beforeend' or 'afterend', and 'x' is not." },
    .{ "history.pushState({}, '', 'https://other.example/')", "SecurityError: Failed to execute 'pushState' on 'History': A document of 'https://parse2-texts.test' cannot have the URL 'https://other.example/'." },
    .{ "performance.measure('x', 'no such mark')", "SyntaxError: Failed to execute 'measure' on 'Performance': The mark 'no such mark' does not exist." },
    // The tree.
    .{ "document.body.appendChild(document)", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': The new child is the parent or one of its ancestors." },
    .{ "document.appendChild(document.createTextNode('x'))", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': A node of this kind cannot be a child of a document." },
    .{ "document.appendChild(document.createElement('i'))", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': A document has one element at most, and this one has it." },
    .{ "document.body.insertBefore(document.createElement('i'), document.createElement('b'))", "NotFoundError: Failed to execute 'insertBefore' on 'Node': The node before which the new one is to be inserted is not a child of this node." },
    .{ "document.body.removeChild(document.createElement('i'))", "NotFoundError: Failed to execute 'removeChild' on 'Node': The node to be removed is not a child of this node." },
    .{ "document.importNode(document)", "NotSupportedError: Failed to execute 'importNode' on 'Document': A document cannot be imported." },
    .{ "new Range().setStart(document.body, 99)", "IndexSizeError: Failed to execute 'setStart' on 'Range': There is no place 99 in this node." },
    .{ "document.createElement('p').attachShadow({ mode: 'open' }).host.attachShadow({ mode: 'open' })", "NotSupportedError: Failed to execute 'attachShadow' on 'Element': This element has a shadow root already." },
    .{ "document.createElement('input').attachShadow({ mode: 'open' })", "NotSupportedError: Failed to execute 'attachShadow' on 'Element': An 'input' element cannot have a shadow root." },
    // An argument that is not of its type, and one that is not there.
    .{ "document.body.appendChild(null)", "TypeError: Failed to execute 'appendChild' on 'Node': parameter 1 is not of type 'Node'." },
    .{ "document.dispatchEvent({})", "TypeError: Failed to execute 'dispatchEvent' on 'EventTarget': parameter 1 is not of type 'Event'." },
    .{ "getComputedStyle(null)", "TypeError: Failed to execute 'getComputedStyle' on 'Window': parameter 1 is not of type 'Element'." },
    .{ "setTimeout()", "TypeError: Failed to execute 'setTimeout' on 'Window': 1 argument required, but only 0 present." },
    .{ "new Event()", "TypeError: Failed to construct 'Event': 1 argument required, but only 0 present." },
    .{ "new Worker()", "TypeError: Failed to construct 'Worker': 1 argument required, but only 0 present." },
    .{ "new Blob(1)", "TypeError: Failed to construct 'Blob': parameter 1 cannot be converted to a sequence." },
    .{ "new IntersectionObserver(1)", "TypeError: Failed to construct 'IntersectionObserver': parameter 1 is not a function." },
    .{ "document.body.innerHTML = Symbol()", "TypeError: Failed to set the 'innerHTML' property on 'Element': Cannot convert a Symbol value to a string" },
    .{ "document.body.attachShadow({ mode: 'x' })", "TypeError: Failed to execute 'attachShadow' on 'Element': 'x' is not a value of ShadowRootMode." },
    .{ "new MutationObserver(() => {}).observe(document, {})", "TypeError: Failed to execute 'observe' on 'MutationObserver': The options must set 'attributes', 'characterData' or 'childList' to true." },
    .{ "new IntersectionObserver(() => {}, { rootMargin: 'x' })", "SyntaxError: Failed to construct 'IntersectionObserver': rootMargin must be in pixels or percent, and 'x' is not." },
    .{ "document.body.animate(null, -1)", "TypeError: Failed to execute 'animate' on 'Element': A duration must not be negative." },
    // The interface objects.
    .{ "new HTMLElement()", "TypeError: Failed to construct 'HTMLElement': Illegal constructor" },
    .{ "Range.prototype.setStart.call({}, document, 0)", "TypeError: Failed to execute 'setStart' on 'Range': Illegal invocation" },
};

fn texts() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    var wrong: usize = 0;
    for (rows) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{ {s}; return 'no exception'; }} catch (e) {{ return e.name + ': ' + e.message; }} }})()", .{row[0]});
        defer testing.allocator.free(source);
        const said = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

test "an exception of the platform says which member failed, and what was wrong" {
    try helpers.onFreshThread(texts);
}
