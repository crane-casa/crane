//! The class of a rectangle, a point or a matrix that a page is given and whose interface it has not named: on each page of a tab, in a frame
//! that is made later, and in an isolated world.
//!
//! Such an object is a copy of the first one of its realm (engines/v8 number_objects.zig), and that one was made of the interface's template
//! without its interface object, whose making puts on the prototype what Web IDL has there and the template has not (3.7.3): @@toStringTag, and
//! no member that the realm does not expose. `Object.prototype.toString.call(rect)` was "[object Object]" in every realm but the first that
//! had used a DOMRect; the engine does not know the interface yet in that one, and the object is made the long way.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const platform = @import("platform");
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const body = "<p id=p>text</p><svg id=svg width=10 height=10><rect id=shape width=5 height=5 /></svg>";
const pages = [_]events.Page{
    .{ "/one", "<!doctype html><title>one</title>" ++ body, "" },
    .{ "/two", "<!doctype html><title>two</title>" ++ body, "" },
    .{ "/three", "<!doctype html><title>three</title>" ++ body, "" },
};

/// Every interface whose objects are numbers alone and that a page is given objects of, and a drawing's own, which are theirs by another name:
/// each object, twice, before its interface is named, which makes the interface object.
const ask =
    \\(async () => {
    \\  const [p, svg, shape] = ['p', 'svg', 'shape'].map(id => document.getElementById(id));
    \\  const range = document.createRange(); range.selectNodeContents(p);
    \\  const observed = await new Promise(done => new ResizeObserver(entries => done(entries[0])).observe(p));
    \\  const given = {
    \\    DOMRect: { 'getBoundingClientRect()': () => p.getBoundingClientRect(), 'getClientRects()[0]': () => p.getClientRects()[0], "a range's": () => range.getBoundingClientRect() },
    \\    DOMRectReadOnly: { 'contentRect': () => observed.contentRect },
    \\    DOMMatrix: { "a matrix's": () => new DOMMatrixReadOnly().translate(1, 2) },
    \\    DOMPoint: { "a matrix's": () => new DOMMatrixReadOnly().transformPoint(), "a point's": () => new DOMPointReadOnly(1, 2).matrixTransform() },
    \\    SVGRect: { "a shape's": () => shape.getBBox(), "a drawing's": () => svg.createSVGRect() },
    \\    SVGMatrix: { "a shape's": () => shape.getCTM(), "a drawing's": () => svg.createSVGMatrix() },
    \\    SVGPoint: { "a drawing's": () => svg.createSVGPoint() },
    \\  };
    \\  const made = [], wrong = [];
    \\  for (const [name, ways] of Object.entries(given)) for (const [way, make] of Object.entries(ways)) for (const o of [make(), make()])
    \\    made.push([name, way, o, Object.prototype.toString.call(o), Symbol.toStringTag in o, o.constructor?.name]);
    \\  for (const [name, way, o, said, tagged, by] of made) {
    \\    if (said !== `[object ${name}]` || !tagged || by !== name) wrong.push(`${name}, ${way}: ${said} ${tagged} ${by}`);
    \\    const is = globalThis[name];
    \\    if (!(o instanceof is) || o.constructor !== is || Object.getPrototypeOf(o) !== is.prototype) wrong.push(`${name}, ${way}: not of its interface object`);
    \\  }
    \\  return wrong.join('; ') || `${made.length} right`;
    \\})()
;

/// What `expression` comes to, a promise's value too, in the page or in `context`.
fn evaluate(f: *Fixture, expression: []const u8, context: ?i64) ![]const u8 {
    const arena = f.arena_state.allocator();
    const where = if (context) |id| try std.fmt.allocPrint(arena, ",\"contextId\":{d}", .{id}) else "";
    const answer = try f.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":{f},\"returnByValue\":true,\"awaitPromise\":true{s}}}", .{ std.json.fmt(expression, .{}), where }));
    if (cdp.at(answer, "exceptionDetails")) |details| {
        std.debug.print("{f}\n", .{std.json.fmt(details, .{})});
        return error.ScriptThrew;
    }
    return cdp.stringAt(answer, "result.value") orelse error.NoAnswer;
}

test "a rectangle, a point and a matrix have their class in each realm of a tab, whether it names it or not" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const arena = f.arena_state.allocator();
    for ([_][]const u8{ "/one", "/two", "/three", "/one" }, 1..) |path, n| {
        errdefer std.debug.print("page {d}, {s}\n", .{ n, path });
        try f.navigate(path);
        try testing.expectEqualStrings("24 right", try evaluate(&f, ask, null));
        // A frame of the page's, made now.
        try f.run("globalThis.later = document.body.appendChild(document.createElement('iframe')), later.contentDocument.body.innerHTML = `" ++ body ++ "`, ''");
        try testing.expectEqualStrings("24 right", try evaluate(&f, try std.fmt.allocPrint(arena, "later.contentWindow.eval({f})", .{std.json.fmt(ask, .{})}), null));
        // A world beside the page's own, as a client makes one.
        const tree = try f.call("Page.getFrameTree", "{}");
        const world = try f.call("Page.createIsolatedWorld", try std.fmt.allocPrint(arena, "{{\"frameId\":\"{s}\",\"worldName\":\"beside\"}}", .{cdp.stringAt(tree, "frameTree.frame.id").?}));
        try testing.expectEqualStrings("24 right", try evaluate(&f, ask, world.object.get("executionContextId").?.integer));
    }
}
