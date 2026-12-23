//! A promise kept as one hold (engine.HeldPromise; lane str652, GitHub #652):
//! what a stream's waiting read is. The owner here is an AbortController, which
//! traces none, so that each test decides itself what a collection finds;
//! tests/v8/str652_waiting_reads_test.zig has the owner that does, a reader.
//!
//! What settles one hands it out as script's own promise has it: resolved with
//! a new object of the realm - a string and a platform object among its values,
//! which are JavaScript values only once the realm has made them - or rejected.
//! One the collector emptied, because nothing traced it, settles nothing, and
//! neither does one that is dropped; either way its hold is over.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;
const rounds_lib = @import("handle_rounds.zig");

const shape: engine.DictionaryShape = .of(&.{ "done", "value" });

/// An owner with a wrapper, and what it is asked to keep.
const Kept = struct {
    page: *rounds_lib.Page,
    owner: *runtime.Instance,
    wrapper: engine.Owned,

    fn start(page: *rounds_lib.Page, origin: []const u8) !Kept {
        try page.start(origin);
        errdefer page.end();
        const owner = try interfaces.AbortController.call_constructor(page.realm);
        const wrapper = try engine.retainValue(page.realm, .{ .instance = owner });
        const global = try engine.evaluateClassicScript(page.realm, .{ .utf8 = "globalThis.told = []; globalThis" }, "", null, .{ .report = report });
        defer global.release();
        try engine.setProperty(page.realm, global.value, "owner", wrapper.value);
        return .{ .page = page, .owner = owner, .wrapper = wrapper };
    }

    fn end(self: Kept) void {
        self.wrapper.release();
        self.page.end();
    }

    /// A held promise that script has as `name`, saying in `told` how it
    /// settled.
    fn promise(self: Kept, name: []const u8) !engine.HeldPromise {
        const made = try engine.createHeldPromise(self.owner);
        errdefer engine.dropHeldPromise(made.held);
        defer made.promise.release();
        const global = try engine.evaluateClassicScript(self.page.realm, .{ .utf8 = "globalThis" }, "", null, .{ .report = report });
        defer global.release();
        try engine.setProperty(self.page.realm, global.value, name, made.promise.value);
        const source = try std.fmt.allocPrint(testing.allocator,
            \\{s}.then((r) => told.push('{s} ' + Reflect.ownKeys(r).join() + ' ' + r.done + ' ' + (r.value === owner ? 'the owner' : typeof r.value + ' ' + r.value)), (e) => told.push('{s} threw ' + (e === owner ? 'the owner' : e))); 'ok'
        , .{ name, name, name });
        defer testing.allocator.free(source);
        try rounds_lib.expectEval(self.page.realm, source, "ok");
        return made.held;
    }

    fn told(self: Kept, want: []const u8) !void {
        for (0..4) |_| try engine.performMicrotaskCheckpoint(self.page.agent);
        try rounds_lib.expectEval(self.page.realm, "told.splice(0).join('\\n')", want);
    }

    fn collect(self: Kept) void {
        for (0..2) |_| ffi.v8_Isolate_RequestGarbageCollection(self.page.isolate());
    }
};

fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

test "a held promise is resolved with a new object of its realm, whatever its values, or rejected" {
    var page: rounds_lib.Page = undefined;
    const kept = try Kept.start(&page, "https://str652-held-settles.test");
    defer kept.end();
    const Case = struct { name: []const u8, values: [2]runtime.JSValue, want: []const u8 };
    for ([_]Case{
        .{ .name = "number", .values = .{ .{ .boolean = false }, .{ .number = 1.5 } }, .want = "number done,value false number 1.5" },
        .{ .name = "nothing", .values = .{ .{ .boolean = true }, .undefined }, .want = "nothing done,value true undefined undefined" },
        .{ .name = "none", .values = .{ .{ .boolean = false }, .null }, .want = "none done,value false object null" },
        .{ .name = "text", .values = .{ .{ .boolean = false }, .fromStringRef("chunk") }, .want = "text done,value false string chunk" },
        .{ .name = "object", .values = .{ .{ .boolean = false }, .{ .instance = kept.owner } }, .want = "object done,value false the owner" },
        .{ .name = "wrapper", .values = .{ .{ .boolean = false }, kept.wrapper.value }, .want = "wrapper done,value false the owner" },
    }) |case| {
        const held = try kept.promise(case.name);
        try engine.resolveHeldPromiseWithDictionary(page.realm, held, &shape, &case.values);
        try kept.told(case.want);
    }
    try engine.rejectHeldPromise(page.realm, try kept.promise("refused"), .fromStringRef("reason"));
    try kept.told("refused threw reason");
    try engine.rejectHeldPromise(page.realm, try kept.promise("refused"), .{ .instance = kept.owner });
    try kept.told("refused threw the owner");
}

test "a promise already resolved with such an object needs no hold" {
    var page: rounds_lib.Page = undefined;
    const kept = try Kept.start(&page, "https://str652-held-settled.test");
    defer kept.end();
    for ([_]struct { runtime.JSValue, []const u8 }{ .{ .{ .number = 2 }, "number 2" }, .{ .fromStringRef("chunk"), "string chunk" }, .{ .{ .instance = kept.owner }, "the owner" } }) |case| {
        const promise = try engine.createPromiseResolvedWithDictionary(page.realm, &shape, &.{ .{ .boolean = false }, case[0] });
        defer promise.release();
        const global = try engine.evaluateClassicScript(page.realm, .{ .utf8 = "globalThis" }, "", null, .{ .report = report });
        defer global.release();
        try engine.setProperty(page.realm, global.value, "read", promise.value);
        try rounds_lib.expectEval(page.realm, "read.then((r) => told.push(r.value === owner ? 'the owner' : typeof r.value + ' ' + r.value)); 'ok'", "ok");
        try kept.told(case[1]);
    }
}

test "a held promise nothing traced is emptied by a full collection, and settles nothing" {
    var page: rounds_lib.Page = undefined;
    const kept = try Kept.start(&page, "https://str652-held-emptied.test");
    defer kept.end();
    const resolved = try kept.promise("resolved");
    const rejected = try kept.promise("rejected");
    const dropped = try kept.promise("dropped");
    kept.collect();
    // Script has all three still.
    try rounds_lib.expectEval(page.realm, "[resolved, rejected, dropped].every((p) => p instanceof Promise) + ''", "true");
    try engine.resolveHeldPromiseWithDictionary(page.realm, resolved, &shape, &.{ .{ .boolean = false }, .{ .number = 1 } });
    try engine.rejectHeldPromise(page.realm, rejected, .null);
    engine.dropHeldPromise(dropped);
    try kept.told("");
    // A hold ended is one the next promise may take.
    const next = try kept.promise("next");
    engine.dropHeldPromise(try kept.promise("dropped"));
    try engine.resolveHeldPromiseWithDictionary(page.realm, next, &shape, &.{ .{ .boolean = false }, .{ .number = 7 } });
    try kept.told("next done,value false number 7");
}
