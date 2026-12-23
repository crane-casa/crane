//! A frame of a page whose origin is opaque - a `data:` page - keeps the Window that its first about:blank has for the page that
//! comes next, when that page has the same origin (HTML 7.5.1, "create and initialize a Document object" step 6; GitHub #905). One
//! opaque origin is itself: a srcdoc's and a javascript: URL's page have their container's.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Harness = @import("cdpd1_harness.zig").Harness;

/// No double quotes: the harness puts the URL into its JSON as it is. Each frame is told of what script put on its Window before the
/// page came, and `seen` is what stands there once it has.
const page = "data:text/html,<!doctype html><body><script>" ++
    "const lines = [], frames = [];" ++
    "function read(f) { try { return String(f.contentWindow.mark) } catch (e) { return e.name } }" ++
    "function add(name, set) { const f = document.createElement('iframe'); set(f); frames.push([name, f]);" ++
    " document.body.append(f); f.contentWindow.mark = 1; return f }" ++
    "add('srcdoc', f => { f.srcdoc = 'x' });" ++
    "add('javascript', f => { f.src = 'javascript:`<p>x`' });" ++
    "add('about:blank', f => { f.src = 'about:blank' });" ++
    "add('data', f => { f.src = 'data:text/html,x' });" ++
    // A sandboxed frame's first page has an origin of its own already.
    "const s = document.createElement('iframe'); s.sandbox = 'allow-scripts'; s.srcdoc = 'x'; document.body.append(s); frames.push(['sandboxed', s]);" ++
    "onload = () => { for (const [name, f] of frames) lines.push(name + ' ' + read(f));" ++
    // The next page of the same frame is no longer the first about:blank's.
    " const f = frames[0][1]; f.onload = () => lines.push('srcdoc again ' + read(f)); f.srcdoc = 'y' }" ++
    "</script>";

test "a frame of a data: page keeps its Window for a page of the same opaque origin, and gets a new one for a page of another" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    const waiting: give_up.Deadline = .default();
    while (true) {
        const got = try h.host.evaluate(h.allocator, h.tab, "lines.join(', ')", .{}, give_up.hostCall(give_up.default_ms));
        defer got.deinit(h.allocator);
        const parsed = try std.json.parseFromSlice(struct { value: []const u8 }, h.arena(), got.json, .{ .ignore_unknown_fields = true });
        if (std.mem.indexOf(u8, parsed.value.value, "again") == null) {
            try waiting.check("the second page of the first frame");
            continue;
        }
        return testing.expectEqualStrings("srcdoc 1, javascript 1, about:blank 1, data SecurityError, sandboxed SecurityError, srcdoc again undefined", parsed.value.value);
    }
}
