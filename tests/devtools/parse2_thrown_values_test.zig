//! A thrown value that is no Error, as a DevTools client is told of it (GitHub #1352): Runtime.exceptionThrown has the value, the place and the
//! stack of the throw. Crane sent the text "Uncaught [object Object]" and nothing else, for V8's inspector shows a value only where it knows
//! the script that threw (v8-console-message.cc V8ConsoleMessage::reportToFrontend), and an Error alone has a stack of its own that names one.
//! What is expected below is what Chrome 159 and 160 answered for the same page. A script of another origin still says nothing of its value:
//! evt657_r5_muted_exception_test.zig.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

const page =
    \\<!doctype html><title>thrown</title><p id=p></p><script>
    \\globalThis.seen = []; addEventListener('error', e => { seen.push(e.message.replace('Uncaught ', '') + ' ' + typeof e.error + ' ' + e.lineno + ':' + e.colno); if (seen.length === 13) console.log('all'); });
    \\</script>
    \\<script>throw 'run';</script>
    \\<script>
    \\const values = ['text', 1, undefined, null, { a: 1 }, true, 10n, Symbol('s'), () => 1];
    \\function inner(v) { throw v; }
    \\p.addEventListener('click', function heardIt() { throw 'listener'; });
    \\const last = [() => p.click(), () => queueMicrotask(function job() { throw 'job'; }), () => { new MutationObserver(function seen() { throw 'observer'; }).observe(p, { attributes: true }); p.id = 'p'; }];
    \\const next = i => setTimeout(function timed() { if (i + 1 < values.length + last.length) next(i + 1); i < values.length ? inner(values[i]) : last[i - values.length](); });
    \\next(0);
    \\</script>
;

const told =
    \\Uncaught | string "run" | 3:8 | -
    \\Uncaught | string "text" | 6:20 | inner, timed
    \\Uncaught | number 1 | 6:20 | inner, timed
    \\Uncaught | undefined | 6:20 | inner, timed
    \\Uncaught | null null | 6:20 | inner, timed
    \\Uncaught | object Object | 6:20 | inner, timed
    \\Uncaught | boolean true | 6:20 | inner, timed
    \\Uncaught | bigint 10n | 6:20 | inner, timed
    \\Uncaught | symbol Symbol(s) | 6:20 | inner, timed
    \\Uncaught | function () => 1 | 6:20 | inner, timed
    \\Uncaught | string "listener" | 7:49 | heardIt, -, timed
    \\Uncaught | string "job" | 8:69 | job
    \\Uncaught | string "observer" | 8:133 | seen
;

/// Scripts that do not parse, and throws that take another way out.
const others =
    \\<!doctype html><title>others</title><p id=p></p><script>globalThis.left = 0; addEventListener('error', () => { if (++left === 7) console.log('all'); });</script>
    \\<script>var 1;</script>
    \\<script>
    \\const ways = [() => setTimeout('var 2;'), () => { eval('throw "in eval"'); }, () => { try { throw 'first'; } catch (e) { throw e; } }, () => { [1].map(function each() { throw 'mapped'; }); },
    \\  () => { new Function('var 3;'); }, () => { null.x; }];
    \\const next = i => setTimeout(function timed() { if (i + 1 < ways.length) next(i + 1); ways[i](); });
    \\next(0);
    \\</script>
;

const others_told =
    \\Uncaught | error SyntaxError: Unexpected number | 1:12 | no stack
    \\Uncaught | string "in eval" | 0:0 | eval, ways, timed
    \\Uncaught | error SyntaxError: Unexpected number | 0:4 | no stack
    \\Uncaught | string "first" | 3:121 | ways, timed
    \\Uncaught | string "mapped" | 3:169 | each, ways, timed
    \\Uncaught | error SyntaxError: Unexpected number | 2:4 | ways, timed
    \\Uncaught | error TypeError: Cannot read properties of null (reading 'x') | 4:50 | ways, timed
;

/// Every exception that the client was told of since `start`, a line each.
fn all(f: *events.Fixture, start: usize) ![]const u8 {
    const arena = f.arena_state.allocator();
    var lines: std.ArrayList(u8) = .empty;
    var from = start;
    while (f.rec.eventIndex("Runtime.exceptionThrown", f.session, from, &.{})) |i| : (from = i + 1) try lines.print(arena, "{s}{s}", .{ if (lines.items.len == 0) "" else "\n", try said(arena, f.rec.at(i)) });
    return lines.items;
}

/// `event`'s text, value, place and the functions of its stack.
fn said(arena: std.mem.Allocator, event: std.json.Value) ![]const u8 {
    const details = cdp.at(event, "params.exceptionDetails") orelse return error.NoDetails;
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{s} | ", .{cdp.stringAt(details, "text") orelse "no text"});
    if (cdp.at(details, "exception")) |value| {
        try out.appendSlice(arena, cdp.stringAt(value, "subtype") orelse cdp.stringAt(value, "type") orelse "no type");
        if (cdp.at(value, "value")) |plain| try out.print(arena, " {f}", .{std.json.fmt(plain, .{})}) else if (cdp.stringAt(value, "description")) |words| try out.print(arena, " {s}", .{std.mem.sliceTo(words, '\n')});
    } else try out.appendSlice(arena, "no value");
    try out.print(arena, " | {d}:{d} | ", .{ (cdp.at(details, "lineNumber") orelse return error.NoLine).integer, (cdp.at(details, "columnNumber") orelse return error.NoColumn).integer });
    const frames = cdp.at(details, "stackTrace.callFrames") orelse {
        try out.appendSlice(arena, "no stack");
        return out.items;
    };
    for (frames.array.items, 0..) |frame, i| {
        const name = cdp.stringAt(frame, "functionName") orelse "";
        try out.print(arena, "{s}{s}", .{ if (i == 0) "" else ", ", if (name.len == 0) "-" else name });
    }
    return out.items;
}

test "a thrown value that is no Error reaches a client with its value and the stack of its throw" {
    var f: events.Fixture = .{};
    try f.start(.{}, &.{.{ "/", page, "" }});
    defer f.stop();
    try f.enable();
    const start = f.rec.log.items.len;
    try f.navigate("/");
    _ = try f.rec.awaitEvent("Runtime.consoleAPICalled", f.session, start, &.{});
    // The report of the last one follows its event: what the page is asked now is answered behind it.
    const heard = try f.evaluate("seen.join(', ')");
    try testing.expectEqualStrings(told, try all(&f, start));
    try testing.expectEqualStrings("run string 4:9, text string 7:21, 1 number 7:21, undefined undefined 7:21, null object 7:21, [object Object] object 7:21, true boolean 7:21, 10 bigint 7:21, Symbol(s) symbol 7:21, () => 1 function 7:21, listener string 8:50, job string 9:70, observer string 9:134", heard);
}

test "a script that does not parse, and a throw from eval, from a catch and from a function that the engine called, reach a client whole" {
    var f: events.Fixture = .{};
    try f.start(.{}, &.{.{ "/", others, "" }});
    defer f.stop();
    try f.enable();
    const start = f.rec.log.items.len;
    try f.navigate("/");
    _ = try f.rec.awaitEvent("Runtime.consoleAPICalled", f.session, start, &.{});
    try testing.expectEqualStrings("7", try f.evaluate("String(left)"));
    try testing.expectEqualStrings(others_told, try all(&f, start));
}

test "a client that asks later is told of a thrown value too, with no stack: V8 takes one while a client listens" {
    var f: events.Fixture = .{};
    try f.start(.{}, &.{.{ "/", "<!doctype html><title>early</title><script>throw 'early';</script><script>throw { a: 1 };</script>", "" }});
    defer f.stop();
    _ = try f.call("Page.enable", "{}");
    try f.navigate("/");
    const arena = f.arena_state.allocator();
    const start = f.rec.log.items.len;
    _ = try f.call("Runtime.enable", "{}");
    const first = try f.rec.awaitEvent("Runtime.exceptionThrown", f.session, start, &.{});
    const second = try f.rec.awaitEvent("Runtime.exceptionThrown", f.session, first + 1, &.{});
    try testing.expectEqualStrings("Uncaught | string \"early\" | 0:43 | no stack", try said(arena, f.rec.at(first)));
    try testing.expectEqualStrings("Uncaught | object Object | 0:74 | no stack", try said(arena, f.rec.at(second)));
}
