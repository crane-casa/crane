//! Lane bst598 (GitHub #678): engine.assignObservableArray, the setter steps of an attribute of an observable array type (WebIDL
//! 4.5.10.10), and what an array's handler has of its own, in fields: the number of its state, and its list, value by value while there
//! is room for all of them.
//!
//! The steps are two halves. The page's value is converted to sequence<T> whole, an item before the next is asked for, and the array is
//! as it was until then; an Array that iterates by default and holds nothing but objects of T is read where its items are. Then the
//! owner's delete steps run from the last value down, its set steps from the first up, and one that throws leaves the values before it.
//!
//! The arrays here are of Blobs, whose sizes name them, and one is of any value.

const std = @import("std");
const builtin = @import("builtin");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const layout = v8.v8_layout;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const no_hooks: protocol.HostHooks = .{};

fn ignoreReport(_: ?*anyopaque, info: *const protocol.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// What the array's owner was told: each step, with the index and the Blob's size.
const Steps = struct {
    // process-wide: a test's, written and read by one test at a time
    var text: [512]u8 = undefined;
    // process-wide: as `text`
    var len: usize = 0;
    /// The index whose set step throws.
    // process-wide: as `text`
    var refuses: usize = std.math.maxInt(usize);

    fn say(comptime format: []const u8, args: anytype) void {
        len += (std.fmt.bufPrint(text[len..], format, args) catch return).len;
    }
    fn isBlob(instance: *runtime.Instance) bool {
        return instance.implements(interfaces.Blob.State);
    }
    fn sizeOf(value: *runtime.Instance) u64 {
        return interfaces.Blob.get_size(value) catch 0;
    }
    fn set(_: *runtime.Instance, index: usize, value: *runtime.Instance) anyerror!void {
        say("set {d}={d},", .{ index, sizeOf(value) });
        if (index == refuses) return error.NotAllowedError;
    }
    fn delete(_: *runtime.Instance, index: usize, value: *runtime.Instance) void {
        say("delete {d}={d},", .{ index, sizeOf(value) });
    }
    /// From which value on, where that is not the first.
    fn changed(_: *runtime.Instance, values: []const *runtime.Instance, first: usize) void {
        if (first == 0) say("now", .{}) else say("from {d}", .{first});
        for (values) |value| say(" {d}", .{sizeOf(value)});
        say(",", .{});
    }
    /// The owners told that their array is gone: how often, and the last.
    // process-wide: as `text`
    var gone: struct { times: usize = 0, owner: ?*runtime.Instance = null } = .{};
    fn collected(owner: *runtime.Instance) void {
        gone = .{ .times = gone.times + 1, .owner = owner };
    }
    const hooks: protocol.ObservableArrayHooks = .{ .set_indexed_value = &set, .delete_indexed_value = &delete, .changed = &changed, .collected = &collected };
};

/// The two arrays, for the natives below, and the owner of the first: `arrays[0]` of Blobs, `arrays[1]` of any value.
// process-wide: a test's, set and read by one test at a time
var made: struct { owner: *runtime.Instance, arrays: [2]*protocol.ObservableArray } = undefined;

/// `assign(which, value)`: the setter of an attribute whose array is that one. What the operation answers is thrown as a binding throws it.
fn assign(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const value = info.get(1);
    defer ffi.v8_Value_Dispose(value);
    protocol.assignObservableArray(made.arrays[@intCast(layout.smiArgument(info, 0).?)], .{ .handle = .{ .ptr = @ptrCast(value) } }) catch |err| switch (err) {
        error.ExceptionPending => {},
        error.TypeError => v8.conversions.throwTypeError(isolate, "not a sequence"),
        else => v8.conversions.throwDOMException(isolate, @errorName(err), ""),
    };
}

/// `refused(which)`: whether every operation refuses that array, whose name it has still.
fn refused(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const array = made.arrays[@intCast(layout.smiArgument(info, 0).?)];
    var items: std.ArrayList(*runtime.Instance) = .empty;
    defer items.deinit(testing.allocator);
    const value: ?protocol.Owned = protocol.observableArrayValue(array) catch null;
    if (value) |given| given.release();
    const all = value == null and
        std.meta.eql(protocol.assignObservableArray(array, .undefined), error.OperationFailed) and
        std.meta.eql(protocol.replaceObservableArrayItems(array, &.{}), error.OperationFailed) and
        std.meta.eql(protocol.observableArrayItems(array, testing.allocator, &items), error.OperationFailed);
    layout.returnBool(layout.isolateOf(info), info, all);
}

/// `handlerOf(proxy)`: what a DevTools client is shown of any Proxy.
fn handlerOf(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const proxy = info.get(0);
    defer ffi.v8_Value_Dispose(proxy);
    const handler = ffi.v8_Proxy_GetHandler(@ptrCast(proxy)) orelse return;
    defer ffi.v8_Value_Dispose(handler);
    _ = layout.returnHandle(info, handler);
}

/// `told()`: what the owner was told since the last question.
fn told(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const text = ffi.v8_String_NewFromUtf8(isolate, &Steps.text, @intCast(Steps.len)) orelse return;
    defer ffi.v8_String_Dispose(text);
    Steps.len = 0;
    _ = layout.returnHandle(info, @ptrCast(text));
}

/// Whether a comparison noticed that an Array's items were read a word out of place.
// process-wide: a test's verdict, set and read by one test at a time
var noticed: bool = false;

/// `moved(array)`: the items of an Array on a layout whose blocks of items begin a word late. That names memory of the block all the
/// same; the other two constants, out of place, name what may be no object.
fn moved(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const array = layout.heapObjectArgument(info, 0).?;
    const Moved = layout.MovedReads(.{ .constant = "elements_header_size", .noticed = &noticed });
    const items = Moved.packedItems(layout.isolateOf(info), array, layout.mapOf(array)).?;
    layout.returnInteger(info, @as(u32, @intCast(items.len)));
}

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        interfaces.process_hooks.startHooksForTest();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://bst598.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        errdefer protocol.destroyWindowRealm(realm, .global_detached);
        const page: Page = .{ .agent = agent, .realm = realm };
        const held = try protocol.evaluateClassicScript(realm, .{ .utf8 = "globalThis.owner = new Blob(); owner" }, "", null, .{ .report = ignoreReport });
        defer held.release();
        var begin: Begin = .{ .realm = realm, .owner = protocol.convertToPlatformObject(realm, held.value) orelse return error.NoOwner };
        try protocol.runInRealm(realm, Begin.run, &begin);
        if (begin.failed) |err| return err;
        try page.expectOk(
            \\globalThis.b = [0, 1, 2, 3, 4].map((size) => new Blob(['x'.repeat(size)]));
            \\globalThis.log = [];
            \\globalThis.text = (array) => { let t = ''; for (let i = 0; i < array.length; i++) t += array[i] instanceof Blob ? array[i].size : '?'; return t; };
            \\'ok'
        );
        return page;
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn expectOk(self: Page, source: []const u8) !void {
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(got);
        testing.expectEqualStrings("ok", got) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }
};

/// The arrays, `list` and `any` in script, and the natives.
const Begin = struct {
    realm: runtime.Context,
    owner: *runtime.Instance,
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Begin = @ptrCast(@alignCast(data.?));
        self.steps() catch |err| {
            self.failed = err;
        };
    }

    fn steps(self: *Begin) !void {
        Steps.len = 0;
        Steps.refuses = std.math.maxInt(usize);
        Steps.gone = .{};
        made = .{ .owner = self.owner, .arrays = .{
            try protocol.createObservableArray(self.realm, .{ .element = .{ .platform_object = &Steps.isBlob }, .hooks = &Steps.hooks, .owner = self.owner }),
            try protocol.createObservableArray(self.realm, .{}),
        } };
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
        const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return error.NoContext;
        defer ffi.v8_Context_Dispose(context);
        for ([_][]const u8{ "list", "any" }, made.arrays) |name, array| try exposeArray(isolate, context, name, array);
        inline for (.{ .{ "assign", assign }, .{ "refused", refused }, .{ "handlerOf", handlerOf }, .{ "told", told } } ++ if (layout.compared) .{.{ "moved", moved }} else .{}) |native| {
            const template = ffi.v8_FunctionTemplate_New(isolate, native[1], null) orelse return error.TemplateFailed;
            defer ffi.v8_FunctionTemplate_Dispose(template);
            const function = ffi.v8_FunctionTemplate_GetFunction(template, context) orelse return error.FunctionFailed;
            defer ffi.v8_Function_Dispose(function);
            try expose(isolate, context, native[0], @ptrCast(function));
        }
    }

    fn exposeArray(isolate: *ffi.Isolate, context: *ffi.Context, name: []const u8, array: *protocol.ObservableArray) !void {
        const value = try protocol.observableArrayValue(array);
        defer value.release();
        return expose(isolate, context, name, @ptrCast(@alignCast(value.value.handle.ptr)));
    }

    fn expose(isolate: *ffi.Isolate, context: *ffi.Context, name: []const u8, value: *ffi.Value) !void {
        const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
        defer ffi.v8_Object_Dispose(global);
        const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.StringFailed;
        defer ffi.v8_String_Dispose(key);
        if (!ffi.v8_Object_Set(global, context, @ptrCast(key), value)) return error.SetFailed;
    }
};

/// What is assigned to an array of the Blobs 1 and 2; then what was thrown, the array, what the page saw, and what the owner was told.
const Case = struct { []const u8, []const u8 };

const cases = [_]Case{
    .{ "[b[3], b[4]]", "- 34  delete 1=2,delete 0=1,set 0=3,set 1=4,now 3 4," },
    .{ "[]", "-   delete 1=2,delete 0=1,now," },
    .{ "new Set([b[3], b[4]])", "- 34  delete 1=2,delete 0=1,set 0=3,set 1=4,now 3 4," },
    // A value that throws while it is converted: the array is as it was, and nobody was told anything.
    .{ "[b[3], {}]", "TypeError 12  " },
    .{ "({ *[Symbol.iterator]() { log.push('a'); yield b[3]; log.push('b'); yield 7; log.push('c'); } })", "TypeError 12 a,b " },
    .{ "({ *[Symbol.iterator]() { yield b[3]; log.push(text(list)); throw new RangeError(); } })", "RangeError 12 12 " },
    .{ "({ get [Symbol.iterator]() { throw new RangeError(); } })", "RangeError 12  " },
    .{ "({ [Symbol.iterator]: 1 })", "TypeError 12  " },
    .{ "({})", "TypeError 12  " },
    .{ "1", "TypeError 12  " },
};

test "bst598 assign: a value is converted whole before the owner's steps run, and what throws leaves what the text leaves" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("assign(0, [b[1], b[2]]); told() === 'set 0=1,set 1=2,now 1 2,' && text(list) === '12' ? 'ok' : 'no'");
    for ([_]bool{ true, false }) |by_default| {
        // An iterator that some Array is given: V8 says then of none that it iterates by default.
        if (!by_default) try page.expectOk("const own = [b[1]]; own[Symbol.iterator] = function* () { yield b[4]; }; assign(0, own); told(); text(list) === '4' ? 'ok' : 'no'");
        for (cases) |case| try expectCase(page, case);
        try page.expectOk("assign(0, Array.from({ length: 17 }, () => b[3])); text(list) === '3'.repeat(17) && told().endsWith(',set 16=3,now' + ' 3'.repeat(17) + ',') ? 'ok' : text(list)");
        // An owner's step that throws: the values before it are there, and those that were are not.
        for ([_][]const u8{ "[b[3], b[4], b[0]]", "new Set([b[3], b[4], b[0]])" }) |source| {
            Steps.refuses = 1;
            defer Steps.refuses = std.math.maxInt(usize);
            try expectCase(page, .{ source, "NotAllowedError 3  delete 1=2,delete 0=1,set 0=3,set 1=4,now 3," });
        }
    }
}

fn expectCase(page: Page, case: Case) !void {
    const refuses = Steps.refuses;
    Steps.refuses = std.math.maxInt(usize);
    try page.expectOk("assign(0, [b[1], b[2]]); told(); log.length = 0; 'ok'");
    Steps.refuses = refuses;
    var source: [1600]u8 = undefined;
    try page.expectOk(try std.fmt.bufPrint(&source,
        \\{{
        \\  let threw = '-';
        \\  try {{ assign(0, {s}); }} catch (e) {{ threw = e.name; }}
        \\  const got = threw + ' ' + text(list) + ' ' + log + ' ' + told();
        \\  got === {f} ? 'ok' : got
        \\}}
    , .{ case[0], std.json.fmt(case[1], .{}) }));
}

test "bst598 assign: an array of any value takes each as it is" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("const o = {}; assign(1, [1, 'two', o, null, undefined, 1.5]); any.length === 6 && any[0] === 1 && any[1] === 'two' && any[2] === o && any[3] === null && any[4] === undefined && any[5] === 1.5 ? 'ok' : 'no'");
    try page.expectOk("assign(1, [, 2]); any.length === 2 && any[0] === undefined && 0 in any && any[1] === 2 ? 'ok' : 'no'");
    try page.expectOk("any.push(b[1]); any[1] = 'x'; any.length = 3; any.pop() === b[1] && [...any].join() === ',x' ? 'ok' : 'no'");
    try page.expectOk("assign(1, any); [...any].join() === ',x' ? 'ok' : 'no'");
    try page.expectOk("assign(1, new Map([[1, 2]])); any.length === 1 && String(any[0]) === '1,2' ? 'ok' : 'no'");
    try page.expectOk("assign(1, []); any.length === 0 && any[0] === undefined ? 'ok' : 'no'");
    // The host's own replacement.
    const held = try protocol.evaluateClassicScript(page.realm, .{ .utf8 = "b[2]" }, "", null, .{ .report = ignoreReport });
    defer held.release();
    try protocol.replaceObservableArrayItems(made.arrays[1], &.{ held.value, held.value });
    try page.expectOk("any.length === 2 && any[0] === b[2] && any[1] === b[2] ? 'ok' : 'no'");
}

test "bst598 assign: what the list keeps lives as long as the array, whatever became of the Array it was read from" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("{ const some = ['a', 'bc', 'def'].map((t) => new Blob([t])); some.forEach((s, i) => { s.mark = i; }); assign(0, some); some.length = 0; some.push(b[4]); } 'ok'");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("text(list) === '123' && list[0].mark === 0 && list[2].mark === 2 ? 'ok' : text(list)");
    // Its own items, changed one by one.
    try page.expectOk("list[1] = b[4]; list.push(b[2]); list.push(b[3]); list.pop() === b[3] && text(list) === '1432' ? 'ok' : text(list)");
    try page.expectOk("list.length = 1; list.unshift(b[4]); list.unshift(b[3]); list.reverse(); text(list) === '143' && list.includes(b[4]) && list.indexOf(b[3]) === 2 ? 'ok' : text(list)");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("text(list) === '143' && list[0].mark === 0 && Object.keys(list).join() === '0,1,2' ? 'ok' : text(list)");
}

test "bst598 assign: a trap is called on its array's handler and on nothing else, and lives as long as it does" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("assign(0, [b[1], b[2]]); globalThis.handler = handlerOf(list); handler.get(null, 'length') === 2 && handler.get(null, '1') === b[2] && handler.has(null, '1') && !handler.has(null, '2') ? 'ok' : 'no'");
    try page.expectOk(
        \\{
        \\  const others = [{}, [], list, b[1], new Proxy({}, handler), new Document().implementation.createHTMLDocument('').body.style, Object.create(handler), null, undefined, 1, globalThis];
        \\  const throws = (f) => { try { f(); return false; } catch (e) { return e instanceof TypeError; } };
        \\  Object.getOwnPropertyNames(handler).length === 8 && Object.getOwnPropertyNames(handler).every((name) => others.every((other) => throws(() => handler[name].call(other, [], '0', b[1], [])))) ? 'ok' : 'no'
        \\}
    );
    // A key of two bytes a character, and what looks like an index and is none.
    try page.expectOk(
        \\globalThis.at = (key) => handler.get([], key, []);
        \\at('length') === 2 && at('\u0661length'.slice(1)) === 2 && at('1') === b[2] && at(String(1)) === b[2] &&
        \\['01', '-0', '1.0', '+1', ' 1', '1e0', '2', '4294967294', '4294967295', '42949672951', '\u0661', '', 'len', 'Length', Symbol()].every((key) => at(key) === undefined) ? 'ok' : 'no'
    );
    // Whoever has the handler has the array: it is there still when the page has let go of the Proxy. (The two went apart when each
    // had a handle, and the array was gone for its owner though its handler answered.)
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = v8.observable_array.liveCount(isolate);
    try page.expectOk("!refused(0) ? 'ok' : 'no'");
    try testing.expectEqual(@as(usize, 0), Steps.gone.times);
    try page.expectOk("delete globalThis.list; 'ok'");
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(before, v8.observable_array.liveCount(isolate));
    try testing.expectEqual(@as(usize, 0), Steps.gone.times);
    try page.expectOk("!refused(0) && handler.get([], 'length', []) === 2 && handler.get([], '0', []) === b[1] ? 'ok' : 'no'");
    try page.expectOk("assign(0, [b[3]]); handler.get([], 'length', []) === 1 && handler.get([], '0', []) === b[3] ? 'ok' : 'no'");
    try page.expectOk("delete globalThis.handler; 'ok'");
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(before - 1, v8.observable_array.liveCount(isolate));
    try testing.expectEqual(@as(usize, 1), Steps.gone.times);
    try testing.expect(Steps.gone.owner == made.owner);
    // The state is gone now too. A Debug build finds the name in no agent's arrays; another trusts who keeps it to have forgotten it.
    if (builtin.mode == .debug) try page.expectOk("refused(0) ? 'ok' : 'no'");
}

test "bst598 assign: an owner is told once that its array is gone, and one that went before is not" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("assign(0, [b[1]]); told(); 'ok'");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(@as(usize, 0), Steps.gone.times);
    // The array in a cycle with what it has.
    try page.expectOk("{ const some = new Blob(['a']); some.its = list; assign(0, [some]); } told(); delete globalThis.list; 'ok'");
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(@as(usize, 1), Steps.gone.times);
    try testing.expect(Steps.gone.owner == made.owner);
    // Nobody is told anything of the array's end but that: no set step, no delete step.
    try page.expectOk("told() === '' ? 'ok' : 'no'");
    // The owner first, then its array.
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = v8.observable_array.liveCount(isolate);
    const held = try protocol.evaluateClassicScript(page.realm, .{ .utf8 = "new Blob()" }, "", null, .{ .report = ignoreReport });
    var second: Second = .{ .realm = page.realm, .owner = protocol.convertToPlatformObject(page.realm, held.value) orelse return error.NoOwner };
    try protocol.runInRealm(page.realm, Second.run, &second);
    held.release();
    try testing.expectEqual(before + 1, v8.observable_array.liveCount(isolate));
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("second.length === 0 ? 'ok' : 'no'");
    try page.expectOk("delete globalThis.second; 'ok'");
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(before, v8.observable_array.liveCount(isolate));
    try testing.expectEqual(@as(usize, 1), Steps.gone.times);
}

/// An array of an owner that no script has, `second` in script.
const Second = struct {
    realm: runtime.Context,
    owner: *runtime.Instance,

    fn run(data: ?*anyopaque) void {
        const self: *Second = @ptrCast(@alignCast(data.?));
        const array = protocol.createObservableArray(self.realm, .{ .element = .{ .platform_object = &Steps.isBlob }, .hooks = &Steps.hooks, .owner = self.owner }) catch return;
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return;
        const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return;
        defer ffi.v8_Context_Dispose(context);
        Begin.exposeArray(isolate, context, "second", array) catch return;
    }
};

/// 1,000 arrays of one owner, `array0` and on in script, and how many handles V8 had more when they were made.
const Many = struct {
    const count = 1000;
    realm: runtime.Context,
    owner: *runtime.Instance,
    handles: ?c_int = null,

    fn run(data: ?*anyopaque) void {
        const self: *Many = @ptrCast(@alignCast(data.?));
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return;
        const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return;
        defer ffi.v8_Context_Dispose(context);
        const before = ffi.v8_Debug_GlobalHandleCounter(isolate);
        var name: [16]u8 = undefined;
        for (0..count) |i| {
            const array = protocol.createObservableArray(self.realm, .{ .element = .{ .platform_object = &Steps.isBlob }, .hooks = &Steps.hooks, .owner = self.owner }) catch return;
            Begin.exposeArray(isolate, context, std.fmt.bufPrint(&name, "array{d}", .{i}) catch return, array) catch return;
        }
        self.handles = ffi.v8_Debug_GlobalHandleCounter(isolate) - before;
    }
};

test "bst598 assign: 1,000 arrays take 1,000 handles of V8's, and what is not kept gives its handle back" {
    const page = try Page.open();
    defer page.close();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const arrays = v8.observable_array.liveCount(isolate);
    var many: Many = .{ .realm = page.realm, .owner = made.owner };
    try protocol.runInRealm(page.realm, Many.run, &many);
    try testing.expectEqual(arrays + Many.count, v8.observable_array.liveCount(isolate));
    // V8 has room for handles in blocks, and keeps a block until the isolate ends: an array of two took twice the room (GitHub #1138).
    try testing.expectEqual(@as(?c_int, Many.count), many.handles);
    try page.expectOk("array0.push(b[1]); array999.push(b[2]); array999.its = array0; 'ok'");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("text(array0) === '1' && text(array999) === '2' && array999.its === array0 && array1.length === 0 ? 'ok' : 'no'");
    const with_all = ffi.v8_Debug_GlobalHandleCounter(isolate);
    try page.expectOk("for (let i = 1; i < 999; i++) delete globalThis['array' + i]; 'ok'");
    for (0..4) |_| protocol.requestGarbageCollection(page.agent);
    try testing.expectEqual(arrays + 2, v8.observable_array.liveCount(isolate));
    // The engine has handles of its own that a collection ends or a script begins.
    try testing.expect(with_all - ffi.v8_Debug_GlobalHandleCounter(isolate) >= Many.count - 50);
    try page.expectOk("text(array0) === '1' && text(array999) === '2' && array999.its === array0 ? 'ok' : 'no'");
}

test "bst598 assign: an owner hears from which value on its list is another one" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("assign(0, [b[1], b[2]]); told() === 'set 0=1,set 1=2,now 1 2,' ? 'ok' : 'no'");
    try page.expectOk("list.push(b[3]); const push = told(); push === 'set 2=3,from 2 1 2 3,' ? 'ok' : push");
    try page.expectOk("list[1] = b[4]; const write = told(); write === 'delete 1=2,set 1=4,from 1 1 4 3,' ? 'ok' : write");
    try page.expectOk("list.pop(); const pop = told(); pop === 'delete 2=3,from 2 1 4,' ? 'ok' : pop");
    // Its own length again changes nothing, and one of another list all of it.
    try page.expectOk("list.length = 2; told() === '' ? 'ok' : 'no'");
    try page.expectOk("list.length = 0; const none = told(); none === 'delete 1=4,delete 0=1,now,' ? 'ok' : none");
}

/// The bytes of V8's heap that objects have.
fn used(page: Page) usize {
    var bytes: usize = 0;
    ffi.v8_Isolate_GetHeapUsage(@ptrCast(@alignCast(page.agent)), &bytes, null, null);
    return bytes;
}

test "bst598 assign: the values of a short list are in its handler's own fields, and to change them makes nothing in the engine's heap" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(
        \\globalThis.few = [[b[1], b[2], b[3], b[4]], [b[4], b[0], b[1]], [], [b[2], b[2], b[2], b[2]]];
        \\globalThis.change = (times) => {
        \\  for (let i = 0; i < times; i++) { assign(0, few[i & 3]); list.push(b[3]); list[0] = b[0]; if (list.pop() !== (few[i & 3].length ? b[3] : b[0])) return 'no'; }
        \\  return 'ok';
        \\};
        \\change(3000)
    );
    protocol.requestGarbageCollection(page.agent);
    const before = used(page);
    try page.expectOk("change(20000)");
    const more = used(page) -| before;
    // (Each set made an Array of forty bytes, and each push a block with room for more of a hundred.)
    if (more > 100_000) std.debug.print("20,000 changes of a short list left {d} bytes\n", .{more});
    try testing.expect(more <= 100_000);
    // What they hold lives with the array, and what they held does not.
    try page.expectOk("few.length = 0; { const some = ['a', 'bc'].map((t) => new Blob([t])); some.forEach((s, i) => { s.mark = i; }); assign(0, some); list.push(b[4]); list.pop(); } 'ok'");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("text(list) === '12' && list[0].mark === 0 && list[1].mark === 1 && !(2 in list) && list[2] === undefined ? 'ok' : text(list)");
    try page.expectOk("{ const gone = new Blob(['a']); globalThis.weak = new WeakRef(gone); assign(0, [b[1], gone]); } 'ok'");
    try page.expectOk("list.length = 1; 'ok'");
    for (0..3) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("weak.deref() === undefined && text(list) === '1' ? 'ok' : 'no'");
}

test "bst598 assign: a list grows past what its handler has room for, and comes back" {
    const page = try Page.open();
    defer page.close();
    // Each length on the way up and down, by a set of the whole, a push, a pop, a write to an item and to the length, against a plain Array.
    try page.expectOk(
        \\let plain = [], state = 7; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
        \\const same = () => { const own = Object.keys(list); return list.length === plain.length && own.length === plain.length && plain.every((value, i) => list[i] === value && own[i] === String(i) && Object.getOwnPropertyDescriptor(list, i).value === value) && list[plain.length] === undefined && !(plain.length in list); };
        \\let wrong = '';
        \\for (let step = 0; step < 3000 && !wrong; step++) {
        \\  const kind = next(8), value = b[next(5)];
        \\  if (kind < 3) { list.push(value); plain.push(value); }
        \\  else if (kind < 5) { if (list.pop() !== plain.pop()) wrong = 'pop'; }
        \\  else if (kind === 5) { plain = Array.from({ length: next(9) }, () => b[next(5)]); assign(0, plain); plain = plain.slice(); }
        \\  else if (kind === 6 && plain.length) { const at = next(plain.length); list[at] = value; plain[at] = value; }
        \\  else if (kind === 7) { const length = next(plain.length + 1); list.length = length; plain.length = length; }
        \\  if (!wrong && !same()) wrong = `step ${step}, ${kind}: ${text(list)}, not ${text(plain)}`;
        \\}
        \\wrong || 'ok'
    );
    for (0..2) |_| protocol.requestGarbageCollection(page.agent);
    try page.expectOk("same() ? 'ok' : 'after a collection'");
    // And one of any value, small integers and holes among them.
    try page.expectOk(
        \\const odd = [1, 'two', undefined, null, 1.5, NaN, Symbol.iterator, -7]; let bad = '';
        \\for (let n = 0; n <= odd.length && !bad; n++) {
        \\  assign(1, odd.slice(0, n)); const is = (k) => any.length === k && odd.slice(0, k).every((value, i) => Object.is(any[i], value) && i in any);
        \\  if (!is(n)) bad = 'set ' + n; if (n < odd.length) { any.push(odd[n]); if (!is(n + 1)) bad = 'push ' + n; if (!Object.is(any.pop(), odd[n]) || !is(n)) bad = 'pop ' + n; }
        \\}
        \\bad || 'ok'
    );
}

test "bst598 assign: an Array's items read a word out of place are noticed" {
    if (!layout.compared) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    noticed = false;
    try page.expectOk("moved([b[1], b[2], b[3], b[4]]) === 4 ? 'ok' : 'no'");
    try testing.expect(noticed);
}
