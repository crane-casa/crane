//! `load` at an outermost svg element, right before the window's (SVG 2 13.2.1; dom.svg_load_event). The rows are Chrome 160's, but for the inner svg element, to which Chrome sends one when it is parsed and
//! the text of the specification none: `load.html` run on Linux. (One that another one's handler takes out of the page hears it too: they were all chosen before the first event. Chrome's order is that of a
//! hash table, so nothing can be asked of it there.)
const std = @import("std");
const browser_mod = @import("browser");
const engine = @import("engine");

fn expectScript(comptime source: []const u8) !void {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(markup, .{ .base_url = "about:blank" });
    const result = try browser.evaluateScript(source);
    defer result.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    if (!engine.toBoolean(realm, result.borrow())) {
        const why = try browser.evaluateScript("String(globalThis.why)");
        defer why.release();
        const text = try engine.convertToDOMString(realm, why.borrow(), std.testing.allocator);
        defer std.testing.allocator.free(text);
        std.debug.print("failed: {s}\n", .{text});
        return error.TestUnexpectedResult;
    }
}

fn onThread(comptime source: []const u8) !void {
    const Run = struct {
        fn run(failure: *?anyerror) void {
            expectScript(source) catch |err| {
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

const markup =
    \\<!doctype html><script>
    \\globalThis.L = [];
    \\globalThis.say = (name) => (e) => L.push(name + ':' + e.type + ' ' + e.bubbles + ' ' + e.cancelable + ' ' + e.isTrusted + ' ' + e.constructor.name + ' ' + document.readyState);
    \\document.addEventListener('load', (e) => L.push('capture ' + e.target.id), true);
    \\addEventListener('load', () => { L.push('window'); const late = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); late.onload = say('late'); document.body.append(late); });
    \\</script><div><svg id=a onload="say('a')(event)"><svg id=inner onload="say('inner')(event)"></svg><g id=g onload="say('g')(event)"></g></svg></div><svg id=b onload="say('b')(event); c.remove()"></svg><svg id=c onload="say('c')(event)"></svg>
    \\<script>const made = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); made.id = 'made'; made.addEventListener('load', say('made')); document.body.append(made);</script>
;

test "the outermost svg elements that are there have a load event before the window's, and no other one" {
    try onThread(
        \\(() => { globalThis.why = L.join(' | ');
        \\  return globalThis.why === ['capture a', 'a:load false false true Event complete', 'capture b', 'b:load false false true Event complete', 'c:load false false true Event complete', 'capture made', 'made:load false false true Event complete', 'window'].join(' | '); })()
    );
}
