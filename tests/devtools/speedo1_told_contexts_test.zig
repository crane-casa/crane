//! The contexts of a tab's first, empty document that a client is told of before they are made (GitHub #2181). A client that drives pages enables Runtime and
//! asks for a world of its own as soon as the tab is there, then goes to its page: no script ever runs in either context of the empty document.
//!
//! - Fixed: Runtime.enable and Page.createIsolatedWorld made both.
//! - Guarded: the client hears of each once, with the number, the name and the unique id that it is made with when the client uses it, whichever way it names it.
//! - Guarded: a number that a client was told is never given to another context, made or not.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const Harness = @import("cdpd1_harness.zig").Harness;

const Made = struct { pages: i64, worlds: i64 };

/// How many contexts the Browser's windows and its clients' worlds have got, counted on its thread.
fn made(h: *Harness) !Made {
    const Count = struct {
        pages: ?i64 = null,
        worlds: ?i64 = null,
        fn run(ctx: ?*anyopaque, _: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            const counters = engine.diagnosticCounters(std.heap.c_allocator) catch return;
            defer std.heap.c_allocator.free(counters);
            for (counters) |c| {
                if (std.mem.eql(u8, c.name, "window_contexts_made")) self.pages = c.value;
                if (std.mem.eql(u8, c.name, "world_contexts_made")) self.worlds = c.value;
            }
        }
    };
    var count: Count = .{};
    try h.host.call(&count, Count.run);
    return .{ .pages = count.pages orelse return error.CounterMissing, .worlds = count.worlds orelse return error.CounterMissing };
}

const Told = struct { id: i64, name: []const u8, unique: []const u8, is_default: bool, frame: []const u8 };

/// What session `index` has been told of contexts since `from`, in order.
fn told(h: *Harness, index: usize, from: usize) ![]const Told {
    h.drain();
    var list: std.ArrayList(Told) = .empty;
    for (h.seen.items[from..]) |message| {
        const object = message.value.object;
        const method = object.get("method") orelse continue;
        if (!std.mem.eql(u8, method.string, "Runtime.executionContextCreated")) continue;
        if (!std.mem.eql(u8, object.get("sessionId").?.string, ([_][]const u8{ "SESSION1", "SESSION2" })[index])) continue;
        const context = object.get("params").?.object.get("context").?.object;
        const aux = context.get("auxData").?.object;
        try list.append(h.arena(), .{
            .id = context.get("id").?.integer,
            .name = context.get("name").?.string,
            .unique = context.get("uniqueId").?.string,
            .is_default = aux.get("isDefault").?.bool,
            .frame = aux.get("frameId").?.string,
        });
    }
    return list.items;
}

fn format(h: *Harness, comptime text: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(h.arena(), text, args);
}

/// The world `name` of the tab's frame: its context's number.
fn world(h: *Harness, name: []const u8) !i64 {
    const tree = try h.call("Page.getFrameTree", "{}");
    const frame = tree.object.get("frameTree").?.object.get("frame").?.object.get("id").?.string;
    const answer = try h.call("Page.createIsolatedWorld", try format(h, "{{\"frameId\":\"{s}\",\"worldName\":\"{s}\",\"grantUniveralAccess\":true}}", .{ frame, name }));
    return answer.object.get("executionContextId").?.integer;
}

/// What `expression` says, evaluated with the parameters `where`.
fn say(h: *Harness, where: []const u8, expression: []const u8) ![]const u8 {
    const answer = try h.call("Runtime.evaluate", try format(h, "{{{s}\"expression\":\"String({s})\"}}", .{ where, expression }));
    return answer.object.get("result").?.object.get("value").?.string;
}

test "a client is told of the first document's contexts, and none is made" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Page.enable", "{}");
    _ = try h.call("Runtime.enable", "{}");
    const id = try world(&h, "mine");
    try testing.expectEqual(id, try world(&h, "mine"));
    const contexts = try told(&h, 0, 0);
    try testing.expectEqual(2, contexts.len);
    try testing.expect(contexts[0].is_default);
    try testing.expectEqualStrings("", contexts[0].name);
    try testing.expect(!contexts[1].is_default);
    try testing.expectEqualStrings("mine", contexts[1].name);
    try testing.expectEqual(id, contexts[1].id);
    try testing.expect(contexts[0].id != id);
    try testing.expect(!std.mem.eql(u8, contexts[0].unique, contexts[1].unique));
    try testing.expectEqualStrings(contexts[0].frame, contexts[1].frame);
    // None of these needs one.
    _ = try h.call("Runtime.addBinding", "{\"name\":\"bound\"}");
    _ = try h.call("Runtime.getIsolateId", "{}");
    _ = try h.call("Debugger.enable", "{}");
    _ = try h.call("DOM.getDocument", "{}");
    try testing.expectEqual(Made{ .pages = 0, .worlds = 0 }, try made(&h));

    // The next page's are others, and it has none made either until it needs one
    // (GitHub #1981).
    const from = h.seen.items.len;
    try h.load("data:text/html,<p>text");
    const next = try told(&h, 0, from);
    try testing.expectEqual(1, next.len);
    for (contexts) |before| try testing.expect(before.id != next[0].id);
    try testing.expectEqual(Made{ .pages = 0, .worlds = 0 }, try made(&h));
    try testing.expectEqualStrings("text function", try say(&h, "", "document.body.textContent + ' ' + typeof bound"));
    try testing.expectEqual(Made{ .pages = 1, .worlds = 0 }, try made(&h));
}

test "a context that a client uses is the one that it was told of" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    const id = try world(&h, "mine");
    _ = try h.call("Runtime.addBinding", "{\"name\":\"bound\"}");
    const contexts = try told(&h, 0, 0);
    try testing.expectEqual(2, contexts.len);
    // The page's by its number: the world goes on waiting.
    try testing.expectEqualStrings("about:blank function", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[0].id}), "(globalThis.its = 1, document.URL + ' ' + typeof bound)"));
    try testing.expectEqual(Made{ .pages = 1, .worlds = 0 }, try made(&h));
    try testing.expectEqualStrings("1", try say(&h, "", "its"));
    // The world by its unique id, and by its number.
    try testing.expectEqualStrings("undefined function", try say(&h, try format(&h, "\"uniqueContextId\":\"{s}\",", .{contexts[1].unique}), "(globalThis.mine = 1, typeof its + ' ' + typeof bound)"));
    try testing.expectEqualStrings("1", try say(&h, try format(&h, "\"contextId\":{d},", .{id}), "mine"));
    try testing.expectEqualStrings("undefined", try say(&h, "", "typeof mine"));
    try testing.expectEqual(Made{ .pages = 1, .worlds = 1 }, try made(&h));
    // None was told again.
    try testing.expectEqual(2, (try told(&h, 0, 0)).len);
    // What a script of theirs says has their numbers.
    const from = h.seen.items.len;
    _ = try say(&h, try format(&h, "\"contextId\":{d},", .{id}), "console.log('here')");
    const at = try h.waitEvent("Runtime.consoleAPICalled", from);
    try testing.expectEqual(id, h.seen.items[at].value.object.get("params").?.object.get("executionContextId").?.integer);
}

test "a world that is used first has the number that its client was told" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    const first = try world(&h, "first");
    const second = try world(&h, "second");
    // A function's context is named by its number too.
    const answer = try h.call("Runtime.callFunctionOn", try format(&h, "{{\"executionContextId\":{d},\"functionDeclaration\":\"function() {{ globalThis.second = 1; return document.URL }}\"}}", .{second}));
    try testing.expectEqualStrings("about:blank", answer.object.get("result").?.object.get("value").?.string);
    try testing.expectEqualStrings("undefined", try say(&h, try format(&h, "\"contextId\":{d},", .{first}), "typeof second"));
    try testing.expectEqualStrings("1", try say(&h, try format(&h, "\"contextId\":{d},", .{second}), "second"));
    try testing.expectEqual(3, (try told(&h, 0, 0)).len);
}

test "a client that enables Runtime later, or beside another, hears of the contexts that wait" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    // The world has a number before anybody hears of contexts.
    const id = try world(&h, "mine");
    try testing.expectEqual(0, (try told(&h, 0, 0)).len);
    _ = try h.call("Runtime.enable", "{}");
    _ = try h.call("Runtime.enable", "{}");
    const contexts = try told(&h, 0, 0);
    try testing.expectEqual(2, contexts.len);
    try testing.expectEqual(id, contexts[1].id);

    try h.attach(1);
    _ = try h.callOn(1, "Runtime.enable", "{}");
    const others = try told(&h, 1, 0);
    try testing.expectEqual(2, others.len);
    for (contexts, others) |mine, its| {
        try testing.expectEqual(mine.id, its.id);
        try testing.expectEqualStrings(mine.unique, its.unique);
    }
    try testing.expectEqual(Made{ .pages = 0, .worlds = 0 }, try made(&h));
    // One of them asks for another world: both hear of it. One uses them: none is told again.
    const from = h.seen.items.len;
    const another = try world(&h, "another");
    try testing.expectEqualStrings("about:blank", try say(&h, try format(&h, "\"contextId\":{d},", .{another}), "document.URL"));
    for (0..2) |index| {
        const heard = try told(&h, index, from);
        try testing.expectEqual(1, heard.len);
        try testing.expectEqual(another, heard[0].id);
    }
    // Enabled again, a client hears of all that there is, as before.
    _ = try h.callOn(1, "Runtime.disable", "{}");
    const again = h.seen.items.len;
    _ = try h.callOn(1, "Runtime.enable", "{}");
    try testing.expectEqual(3, (try told(&h, 1, again)).len);
}

test "a node is resolved in a context that waits" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    // The page's own, of which nobody was told.
    const root = (try h.call("DOM.getDocument", "{}")).object.get("root").?.object.get("nodeId").?.integer;
    const object = try h.call("DOM.resolveNode", try format(&h, "{{\"nodeId\":{d}}}", .{root}));
    try testing.expectEqualStrings("node", object.object.get("object").?.object.get("subtype").?.string);
    // A world.
    const id = try world(&h, "mine");
    const there = try h.call("DOM.resolveNode", try format(&h, "{{\"nodeId\":{d},\"executionContextId\":{d}}}", .{ root, id }));
    const its = there.object.get("object").?.object.get("objectId").?.string;
    const answer = try h.call("Runtime.callFunctionOn", try format(&h, "{{\"objectId\":\"{s}\",\"functionDeclaration\":\"function() {{ return String(this === document) }}\"}}", .{its}));
    try testing.expectEqualStrings("true", answer.object.get("result").?.object.get("value").?.string);
}

test "another tab's page takes none of the numbers that a client was told" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    const id = try world(&h, "mine");
    const first = h.tab;
    h.tab = try h.host.createTab(.{});
    try h.attach(1);
    h.tab = first;
    _ = try h.callOn(1, "Runtime.enable", "{}");
    _ = try h.callOn(1, "Page.enable", "{}");
    const from = h.seen.items.len;
    _ = try h.callOn(1, "Page.navigate", "{\"url\":\"data:text/html,other\"}");
    _ = try h.waitEvent("Page.loadEventFired", from);
    const other = try told(&h, 1, from);
    try testing.expectEqual(1, other.len);
    try testing.expect(other[0].id != id);
    try testing.expectEqualStrings("other", (try h.callOn(1, "Runtime.evaluate", "{\"expression\":\"document.body.textContent\"}")).object.get("result").?.object.get("value").?.string);
    try testing.expectEqualStrings("about:blank", try say(&h, try format(&h, "\"contextId\":{d},", .{id}), "document.URL"));
    try testing.expectEqualStrings("about:blank", try say(&h, "", "document.URL"));
}

test "a script for new documents that has no code makes no context of an empty document" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Page.enable", "{}");
    _ = try h.call("Runtime.enable", "{}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"//# sourceURL=its:internal\",\"worldName\":\"mine\",\"runImmediately\":true}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"\",\"worldName\":\"other\",\"runImmediately\":true}");
    // (Each is answered before it runs.)
    _ = try h.call("Runtime.getIsolateId", "{}");
    const contexts = try told(&h, 0, 0);
    try testing.expectEqual(3, contexts.len);
    try testing.expectEqualStrings("mine", contexts[1].name);
    try testing.expectEqualStrings("other", contexts[2].name);
    try testing.expectEqual(contexts[1].id, try world(&h, "mine"));
    try testing.expectEqual(Made{ .pages = 0, .worlds = 0 }, try made(&h));
    // The next page has the worlds too.
    const from = h.seen.items.len;
    try h.load("data:text/html,<p>text");
    const next = try told(&h, 0, from);
    try testing.expectEqual(3, next.len);
    try testing.expectEqualStrings("mine", next[1].name);
    try testing.expectEqualStrings("text", try say(&h, try format(&h, "\"contextId\":{d},", .{next[1].id}), "document.body.textContent"));
    // One with code runs, at once and in each new document.
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"/* a */ globalThis.early = 1 // b\",\"worldName\":\"mine\",\"runImmediately\":true}");
    try testing.expectEqualStrings("1", try say(&h, try format(&h, "\"contextId\":{d},", .{next[1].id}), "early"));
}

/// The numbers that session 0 was told of contexts that are gone, since `from`, in order.
fn gone(h: *Harness, from: usize) ![]const i64 {
    h.drain();
    var list: std.ArrayList(i64) = .empty;
    for (h.seen.items[from..]) |message| {
        const method = message.value.object.get("method") orelse continue;
        if (std.mem.eql(u8, method.string, "Runtime.executionContextDestroyed")) try list.append(h.arena(), message.value.object.get("params").?.object.get("executionContextId").?.integer);
    }
    return list.items;
}

const no_code = "{\"source\":\"//# sourceURL=its:internal\",\"worldName\":\"mine\"}";

test "a page's worlds are told, and each is made when its client uses it" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", no_code);
    const from = h.seen.items.len;
    try h.load("data:text/html,<p>text");
    const contexts = try told(&h, 0, from);
    try testing.expectEqual(2, contexts.len);
    try testing.expect(contexts[0].is_default);
    try testing.expectEqualStrings("mine", contexts[1].name);
    try testing.expectEqual(contexts[1].id, try world(&h, "mine"));
    try testing.expectEqualStrings("text", try say(&h, "", "document.body.textContent"));
    try testing.expectEqual(Made{ .pages = 1, .worlds = 0 }, try made(&h));
    try testing.expectEqualStrings("text", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[1].id}), "(globalThis.mine = 1, document.body.textContent)"));
    try testing.expectEqualStrings("1 undefined", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[1].id}), "mine + ' ' + typeof its"));
    try testing.expectEqual(Made{ .pages = 1, .worlds = 1 }, try made(&h));
    try testing.expectEqual(2, (try told(&h, 0, from)).len);
}

test "a context that is made after others has the number that its client was told, in all that it says" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", no_code);
    const from = h.seen.items.len;
    try h.load("data:text/html,<p>text</p><iframe srcdoc='<p>frame'></iframe>");
    // The page's own and its world, then the frame's own and its world.
    const contexts = try told(&h, 0, from);
    try testing.expectEqual(4, contexts.len);
    for ([_]bool{ true, false, true, false }, contexts) |is_default, context| try testing.expectEqual(is_default, context.is_default);
    try testing.expect(!std.mem.eql(u8, contexts[0].frame, contexts[2].frame));
    try testing.expectEqualStrings(contexts[2].frame, contexts[3].frame);
    try testing.expectEqual(0, (try made(&h)).worlds);

    // The page's world, after the frame's own: V8 has another number for it.
    const page = try format(&h, "\"contextId\":{d},", .{contexts[1].id});
    try testing.expectEqualStrings("textframe", try say(&h, page, "document.body.firstChild.textContent + frames[0].document.body.textContent"));
    try testing.expectEqualStrings("frame", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[3].id}), "document.body.textContent"));
    try testing.expectEqualStrings("frame", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[2].id}), "document.body.textContent"));
    try testing.expectEqualStrings("text", try say(&h, try format(&h, "\"uniqueContextId\":\"{s}\",", .{contexts[1].unique}), "document.body.firstChild.textContent"));
    // By number in the other commands, and in what it says: its console, what it throws, a value with the protocol's own names in it.
    const called = try h.call("Runtime.callFunctionOn", try format(&h, "{{\"executionContextId\":{d},\"functionDeclaration\":\"function(a) {{ globalThis.kept = a; return a }}\",\"arguments\":[{{\"value\":{{\"executionContextId\":7}}}}],\"returnByValue\":true}}", .{contexts[1].id}));
    try testing.expectEqual(7, called.object.get("result").?.object.get("value").?.object.get("executionContextId").?.integer);
    var at = h.seen.items.len;
    _ = try h.call("Runtime.addBinding", try format(&h, "{{\"name\":\"bound\",\"executionContextId\":{d}}}", .{contexts[1].id}));
    _ = try say(&h, page, "(console.log(kept), bound('a'), setTimeout(() => { throw new Error('later') }))");
    const called_back = h.seen.items[try h.waitEvent("Runtime.bindingCalled", at)].value.object.get("params").?.object;
    try testing.expectEqual(contexts[1].id, called_back.get("executionContextId").?.integer);
    const logged = h.seen.items[try h.waitEvent("Runtime.consoleAPICalled", at)].value.object.get("params").?.object;
    try testing.expectEqual(contexts[1].id, logged.get("executionContextId").?.integer);
    const later = h.seen.items[try h.waitEvent("Runtime.exceptionThrown", at)].value.object.get("params").?.object.get("exceptionDetails").?.object;
    try testing.expectEqual(contexts[1].id, later.get("executionContextId").?.integer);
    // A context that comes now has a number that none had.
    at = h.seen.items.len;
    const another = try world(&h, "another");
    for (contexts) |context| try testing.expect(context.id != another);
    try testing.expectEqualStrings("text", try say(&h, try format(&h, "\"contextId\":{d},", .{another}), "document.body.firstChild.textContent"));
    try testing.expectEqual(another, (try told(&h, 0, at))[0].id);
}

test "a frame that goes takes its contexts with it, made or not" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", no_code);
    var from = h.seen.items.len;
    try h.load("data:text/html,<iframe srcdoc=one></iframe><iframe srcdoc=two></iframe>");
    const contexts = try told(&h, 0, from);
    try testing.expectEqual(6, contexts.len);
    var numbers: [2][2]i64 = undefined;
    var firsts: [2][]const u8 = undefined;
    var n: usize = 0;
    for (contexts[2..]) |context| if (context.is_default) {
        firsts[n] = context.frame;
        n += 1;
    };
    for (contexts[2..]) |context| numbers[if (std.mem.eql(u8, context.frame, firsts[0])) 0 else 1][@intFromBool(!context.is_default)] = context.id;
    // One whose world was used, and one whose was not.
    const used = try say(&h, try format(&h, "\"contextId\":{d},", .{numbers[0][1]}), "document.body.textContent");
    const place: usize = if (std.mem.eql(u8, used, "one")) 0 else 1;
    for ([_]usize{ place, 0 }, [_]usize{ 0, 1 }) |element, i| {
        from = h.seen.items.len;
        _ = try say(&h, "", try format(&h, "document.querySelectorAll('iframe')[{d}].remove()", .{element}));
        _ = try h.waitEvent("Page.frameDetached", from);
        _ = try h.call("Runtime.getIsolateId", "{}");
        try testing.expectEqualSlices(i64, &numbers[i], try gone(&h, from));
        try testing.expectEqualStrings("Cannot find context with specified id", try h.errorMessage(try h.sendOn(0, "Runtime.evaluate", try format(&h, "{{\"contextId\":{d},\"expression\":\"1\"}}", .{numbers[i][1]}))));
    }
}

test "a client is told of the contexts of frames without a script, and each is made when it is used" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Runtime.enable", "{}");
    var from = h.seen.items.len;
    try h.load("data:text/html,<iframe srcdoc=one></iframe><iframe srcdoc=two></iframe>");
    const contexts = try told(&h, 0, from);
    try testing.expectEqual(3, contexts.len);
    try testing.expectEqual(Made{ .pages = 0, .worlds = 0 }, try made(&h));
    const first = try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[1].id}), "document.body.textContent");
    try testing.expectEqualStrings(if (std.mem.eql(u8, first, "one")) "two" else "one", try say(&h, try format(&h, "\"contextId\":{d},", .{contexts[2].id}), "document.body.textContent"));
    try testing.expectEqual(Made{ .pages = 2, .worlds = 0 }, try made(&h));

    // A client that comes later hears of the same ones, waiting or made.
    from = h.seen.items.len;
    _ = try h.call("Runtime.disable", "{}");
    _ = try h.call("Runtime.enable", "{}");
    const again = try told(&h, 0, from);
    try testing.expectEqual(3, again.len);
    for (contexts) |context| {
        for (again) |other| {
            if (other.id == context.id) break;
        } else return error.ContextGone;
    }
    try testing.expectEqual(Made{ .pages = 2, .worlds = 0 }, try made(&h));
}
