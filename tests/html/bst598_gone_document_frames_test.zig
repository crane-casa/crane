//! A frame below a page that has gone leaves it as any frame leaves its place: whoever moves or removes it knows that it is there (GitHub #1532, #1604).

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const Place = @import("str652_navigation_place.zig").Place;

const routes = [_]http.Route{
    .{ .path = "/page.html", .content_type = "text/html", .body = "<!doctype html><title>page</title><body><iframe id=f src=/outer.html></iframe><p id=place></p><i id=ref></i>" },
    .{ .path = "/outer.html", .content_type = "text/html", .body = "<!doctype html><title>outer</title><body><div id=d><iframe id=x src=/inner.html></iframe></div><embed type=text/html src=/inner.html><object type=text/html data=/inner.html></object>" },
    .{ .path = "/inner.html", .content_type = "text/html", .body = "<!doctype html><title>inner</title>" },
};

fn start() !Place {
    const place: Place = try .start(&routes, false);
    errdefer place.stop();
    try show(place);
    return place;
}

fn show(place: Place) !void {
    try place.browser.navigate("http://places.test/page.html", .window);
    try place.until("document.readyState === 'complete' && f.contentWindow.length === 3");
    try place.run("(globalThis.d = f.contentDocument, globalThis.x = d.getElementById('x'), '')");
}

test "a frame below a page that has gone is found when it is removed, whichever call removes it" {
    const place = try start();
    defer place.stop();
    for ([_][]const u8{
        "d.body.innerHTML = ''",                                                                                             "d.open()",                                    "d.body.replaceChildren()",                            "d.body.textContent = 'x'",
        "document.body.append(x)",                                                                                           "document.body.append(d.getElementById('d'))", "document.body.append(d.querySelector('embed'))",      "document.body.append(d.querySelector('object'))",
        "document.body.replaceChild(d.body.firstChild, ref)",                                                                "document.adoptNode(d.body)",                  "new DocumentFragment().append(...d.body.childNodes)", "d.body.replaceWith(d.createElement('body'))",
        "(() => { const r = d.createRange(); r.selectNodeContents(d.body); document.body.append(r.extractContents()); })()",
    }) |call| {
        errdefer std.debug.print("{s}\n", .{call});
        try show(place);
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ f.remove(); {s}; return String(d.querySelectorAll('iframe, embed, object').length < 3 && length <= 3); }})()", .{call});
        defer testing.allocator.free(script);
        try place.expect(script, "true");
        try place.turns(2);
    }
}

test "a frame below a page that has gone is found when it is removed, and the call looks again at the tree after it" {
    const place = try start();
    defer place.stop();
    for ([_][3][]const u8{
        .{ "place.append(x)", "document.body.append(x)", "HierarchyRequestError, in P" },
        .{ "place.append(x)", "document.body.insertBefore(d.getElementById('d'), ref)", "ok, in P" },
        .{ "x.append(document.body)", "document.body.append(x)", "HierarchyRequestError, in nothing" },
        .{ "ref.remove()", "document.body.insertBefore(x, ref)", "NotFoundError, in nothing" },
        .{ "place.append(x)", "document.body.replaceChild(x, ref)", "HierarchyRequestError, in P" },
        .{ "d.body.append(place)", "d.body.replaceChildren(place)", "ok, in DIV" },
    }) |case| {
        errdefer std.debug.print("{s} in {s}\n", .{ case[0], case[1] });
        try show(place);
        try place.run("(x.contentWindow.navigation.addEventListener('navigate', (e) => { globalThis.its = e.signal; e.intercept({ handler: () => new Promise(() => {}) }); }), x.contentWindow.navigation.navigate('?on').finished.catch(() => {}), '')");
        try place.turns(3);
        const script = try std.fmt.allocPrint(testing.allocator,
            \\(() => {{ let ran = 0; const own = AbortSignal.any([its]); own.onabort = () => {{ ran++; {s}; }};
            \\  f.remove(); if (ran) return 'early'; let said = 'ok'; try {{ {s}; }} catch (e) {{ said = e.name; }}
            \\  return ran === 1 ? said + ', in ' + (x.parentNode?.nodeName ?? 'nothing') : 'ran ' + ran; }})()
        , .{ case[0], case[1] });
        defer testing.allocator.free(script);
        try place.expect(script, case[2]);
        try place.turns(2);
    }
}
