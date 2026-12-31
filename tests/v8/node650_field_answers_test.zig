//! What the binding answers from a field of an object's wrapper is what the object has, in every place that an object can be (GitHub #928).
//!
//! Some members ask nobody: a controller's `signal`, the reason of a signal, the Proxy of `adoptedStyleSheets` and each sheet in it, a
//! point's `x`. The binding hands a page what is in the field. If a field is taken for filled where it is not, or has something else
//! in it than the member's own, the page is handed the wrong object, and nothing says so. In a browser that has had an isolated world
//! the edge from a controller to its signal is no field, and the field would have given the reason of the abort for the signal.
//!
//! So each of them is read, and compared with what native code says that the object has:
//! - in a browser with no isolated world, in one that has had one before the object was made, in one that gets it between that and the
//!   object's first read, and in one that gets it after the read;
//! - when the page's script reads it first, when native code does, and when a world's script does;
//! - in the page's realm, and in a realm that was made later, when the first had read all of them;
//! - in an agent that was restored from the snapshot, and in one that was made without it;
//! - before a collection, after a young one and after full ones.
//!
//! And an object of numbers that native code makes, `getBoundingClientRect()`, is a copy of the realm's first of its interface: it has all
//! that the interface's prototype object has, also where no script of that realm has ever named the interface.
//!
//! A member that the binding begins to answer from a field fails the build of this file until a row here reads it (`answered`). Members
//! that are answered by way of the object's record are read beside them: they go wrong in the same places.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const test_process = @import("test_process.zig");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;

const Row = struct {
    interface: []const u8,
    member: []const u8,
    /// An object that has it, as the page's script makes one.
    make: []const u8,
    /// It is a value of the page's: an isolated world is not asked for it.
    of_the_page: bool = false,
};

const rows = [_]Row{
    // From a field.
    .{ .interface = "AbortController", .member = "signal", .make = "new AbortController()" },
    .{ .interface = "AbortController", .member = "signal", .make = "(() => { const c = new AbortController(); c.abort('why'); return c; })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "(() => { const c = new AbortController(); c.abort(); return c; })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "(() => { const c = new AbortController(); c.abort(new EventTarget()); return c; })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "(() => { const c = new AbortController(); c.signal.onabort = () => {}; c.abort({}); return c; })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "new TaskController()" },
    .{ .interface = "AbortController", .member = "signal", .make = "(() => { const c = new TaskController({ priority: 'background' }); c.abort('task'); return c; })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "new (class extends AbortController { constructor() { super(); this.mine = 1; } })()" },
    .{ .interface = "AbortController", .member = "signal", .make = "Object.setPrototypeOf(new AbortController(), Object.create(AbortController.prototype))" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "AbortSignal.abort('why')" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "AbortSignal.abort()" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "AbortSignal.abort({ why: 1 })" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "(() => { const c = new AbortController(); c.abort({}); return c.signal; })()" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "(() => { const c = new AbortController(), s = c.signal; c.abort(7.5); return s; })()" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "(() => { const c = new AbortController(), s = c.signal; c.abort(c); return s; })()" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "(() => { const c = new AbortController(), s = AbortSignal.any([c.signal]); c.abort(globalThis); return s; })()" },
    .{ .interface = "AbortSignal", .member = "reason", .of_the_page = true, .make = "new AbortController().signal" },
    .{ .interface = "MessageChannel", .member = "port1", .make = "new MessageChannel()" },
    .{ .interface = "MessageChannel", .member = "port2", .make = "new MessageChannel()" },
    .{ .interface = "MessageChannel", .member = "port1", .make = "(() => { const c = new MessageChannel(); c.port2.postMessage(1); return c; })()" },
    .{ .interface = "MessageChannel", .member = "port2", .make = "(() => { const c = new MessageChannel(); c.port1.onmessage = () => {}; c.port2.close(); return c; })()" },
    .{ .interface = "MessageChannel", .member = "port1", .make = "new (class extends MessageChannel { constructor() { super(); this.mine = this.port2; } })()" },
    // By the record of the object that the owner is tied to.
    .{ .interface = "Response", .member = "headers", .make = "new Response(null, { headers: { a: 'b' } })" },
    .{ .interface = "Request", .member = "headers", .make = "new Request('https://evt657.test/', { headers: { a: 'b' } })" },
    .{ .interface = "Request", .member = "signal", .make = "new Request('https://evt657.test/')" },
    .{ .interface = "URL", .member = "searchParams", .make = "new URL('https://evt657.test/?a=b')" },
    .{ .interface = "CSSStyleSheet", .member = "cssRules", .make = "new CSSStyleSheet()" },
    .{ .interface = "TransformStream", .member = "readable", .make = "new TransformStream()" },
    .{ .interface = "TransformStream", .member = "writable", .make = "new TransformStream()" },
};

/// Objects whose numbers are the wrapper's own fields (number_objects.zig): how one is made, and what each attribute is.
const Numbers = struct { interface: []const u8, make: []const u8, are: []const u8 };
const points = "{ x: 1.5, y: -0, z: NaN, w: 4 }";
const rects = "{ x: 1, y: 2.5, width: -3, height: 4, left: -2, right: 1, top: 2.5, bottom: 6.5 }";
const matrices = "{ a: 1, b: 2, c: 3.5, d: 4, e: 5, f: -6, m11: 1, m12: 2, m21: 3.5, m22: 4, m41: 5, m42: -6, m33: 1, m44: 1, m13: 0, is2D: true, isIdentity: false }";
const numbers = [_]Numbers{
    .{ .interface = "DOMPoint", .make = "new DOMPoint(1.5, -0, NaN, 4)", .are = points },
    .{ .interface = "DOMPointReadOnly", .make = "new DOMPointReadOnly(1.5, -0, NaN, 4)", .are = points },
    .{ .interface = "DOMPoint", .make = "DOMPoint.fromPoint({ x: 1.5, y: -0, z: NaN, w: 4 })", .are = points },
    .{ .interface = "DOMPoint", .make = "new (class extends DOMPoint {})(1.5, -0, NaN, 4)", .are = points },
    .{ .interface = "DOMRect", .make = "new DOMRect(1, 2.5, -3, 4)", .are = rects },
    .{ .interface = "DOMRectReadOnly", .make = "new DOMRectReadOnly(1, 2.5, -3, 4)", .are = rects },
    .{ .interface = "DOMRect", .make = "(() => { const r = new DOMRect(); r.x = 1; r.y = 2.5; r.width = -3; r.height = 4; return r; })()", .are = rects },
    .{ .interface = "DOMMatrix", .make = "new DOMMatrix([1, 2, 3.5, 4, 5, -6])", .are = matrices },
    .{ .interface = "DOMMatrixReadOnly", .make = "new DOMMatrixReadOnly([1, 2, 3.5, 4, 5, -6])", .are = matrices },
};

/// The objects of numbers that a member makes, and what interface each is of: a script of the realm may never have named that.
const made_unnamed = [_]struct { interface: []const u8, make: []const u8 }{
    .{ .interface = "DOMRect", .make = "document.documentElement.getBoundingClientRect()" },
    .{ .interface = "DOMRect", .make = "new DOMQuad().getBounds()" },
    .{ .interface = "DOMPoint", .make = "new DOMPointReadOnly(1, 2).matrixTransform()" },
    .{ .interface = "DOMMatrix", .make = "new DOMMatrixReadOnly().translate(1, 2)" },
    .{ .interface = "DOMMatrix", .make = "new DOMMatrixReadOnly([1, 2, 3, 4, 5, 6]).inverse()" },
};

/// What fields answer that native code has no other name for: `adoptedStyleSheets` is a Proxy, and so many sheets are in its fields.
const answered_by_script = [_][2][]const u8{ .{ "Document", "adoptedStyleSheets" }, .{ "ShadowRoot", "adoptedStyleSheets" } };

comptime {
    // Every member that the binding may answer from a field, by what it is there made of: a first read that fills the owner's field and
    // says so (`inOwner`), a value in a place of the wrapper's (engine.KeptValue), an observable array's Proxy, and an object's numbers.
    @setEvalBranchQuota(20_000_000);
    for (@typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Interface = @field(interfaces, decl);
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct") continue;
        // hasdecl: codegen writes the vtable and its members pub into every interface; a mixin has none
        if (!@hasDecl(Interface, "vtable")) continue;
        for (@typeInfo(Interface).@"struct".decl_names) |name| {
            const attribute = attribute: {
                if (std.mem.startsWith(u8, name, "first_")) {
                    const first = @field(Interface, name);
                    // hasdecl: the impls that say so (AbortController's `first_signal`, MessageChannel's ports) declare it pub
                    if (@TypeOf(first) == type and first != void and @hasDecl(first, "inOwner")) break :attribute name["first_".len..];
                }
                if (std.mem.startsWith(u8, name, "direct_")) {
                    const function = @typeInfo(@TypeOf(@field(Interface, name)));
                    if (function != .@"fn") continue;
                    const Returned = function.@"fn".return_type orelse continue;
                    const Answer = if (@typeInfo(Returned) == .error_union) @typeInfo(Returned).error_union.payload else Returned;
                    if (Answer == engine.KeptValue or Answer == *engine.ObservableArray) break :attribute name["direct_".len..];
                }
                continue;
            };
            if (!answered(decl, attribute)) @compileError(decl ++ "." ++ attribute ++ " is answered from a field of its object's wrapper: give it a row in tests/v8/node650_field_answers_test.zig, which reads it in every place where such an object can be");
        }
        // hasdecl: codegen writes the numbers pub, into the generated interfaces of its list alone
        if (@hasDecl(Interface, "numbers")) {
            for (numbers) |row| {
                if (std.mem.eql(u8, row.interface, decl)) break;
            } else @compileError("an object of " ++ decl ++ " has its numbers in its wrapper's fields: give it a row in tests/v8/node650_field_answers_test.zig");
        }
    }
}

fn answered(comptime interface: []const u8, comptime attribute: []const u8) bool {
    for (rows) |row| if (std.mem.eql(u8, row.interface, interface) and std.mem.eql(u8, row.member, attribute)) return true;
    for (answered_by_script) |row| if (std.mem.eql(u8, row[0], interface) and std.mem.eql(u8, row[1], attribute)) return true;
    return false;
}

const WorldIs = enum {
    none,
    made_first,
    /// What the page did with the object before went into its fields, and what it does from here on may not.
    made_before_the_first_read,
    made_after_the_first_read,
};
const FirstIs = enum { the_page, native_code, the_world };

/// A realm of the page's, and its isolated world once there is one.
const Place = struct {
    realm: runtime.Context,
    world: ?runtime.Context = null,

    fn makeWorld(self: *Place) !void {
        if (self.world == null) self.world = try engine.createWorldRealm(self.realm, &.{ .world = 9, .name = "__node650_fields__" });
    }

    /// `globalThis[name]` of `realm`, the page's or the world's, is `value` from here.
    fn give(realm: runtime.Context, name: []const u8, value: runtime.JSValue) !void {
        const global: engine.Owned = .{ .value = .fromHandle(@ptrCast(try page_mod.global(realm, "globalThis"))) };
        defer global.release();
        try engine.setProperty(realm, global.value, name, value);
    }
};

/// `member` of `object` as native code reads it: `globalThis.truth` of `realm`.
fn tellTruth(comptime row: Row, object: *runtime.Instance, realm: runtime.Context) !void {
    const said = try @field(@field(interfaces, row.interface), "get_" ++ row.member)(object);
    if (comptime @TypeOf(said) == runtime.JSValue) {
        const owned: engine.Owned = .{ .value = said };
        defer owned.release();
        try Place.give(realm, "truth", owned.value);
    } else try Place.give(realm, "truth", .{ .instance = said });
}

fn nameOf(comptime i: usize) []const u8 {
    return comptime name: {
        @setEvalBranchQuota(100_000);
        break :name std.fmt.comptimePrint("object{d}", .{i});
    };
}

/// `row`'s member of `object`, read by a script of the isolated world `world`.
fn lookFrom(world: runtime.Context, comptime row: Row, object: *runtime.Instance) !void {
    try Place.give(world, "given", .{ .instance = object });
    if (comptime row.of_the_page) {
        // (What it is there is the world's business; that it does not take it from the page's field is this one's.)
        try ok(world, "given." ++ row.member ++ "; given." ++ row.member ++ "; 'ok'");
    } else {
        try tellTruth(row, object, world);
        try ok(world, "(() => { for (let i = 0; i < 3; i++) if (!Object.is(given." ++ row.member ++ ", truth)) return 'the world has another, read ' + i + ': ' + String(given." ++ row.member ++ "); return 'ok'; })()");
    }
    try ok(world, "delete globalThis.given; delete globalThis.truth; 'ok'");
}

/// The page reads each member three times, and each time it is the object's own. So it is for the world's script.
fn look(place: *const Place) !void {
    inline for (rows, 0..) |row, i| {
        errdefer std.debug.print("{s}.{s} of {s}\n", .{ row.interface, row.member, row.make });
        const object = try page_mod.platformObject(place.realm, nameOf(i));
        try tellTruth(row, object, place.realm);
        const read = "(() => { const o = " ++ comptime nameOf(i) ++ "; for (let i = 0; i < 3; i++) if (!Object.is(o." ++ row.member ++ ", truth)) return 'the page has another, read ' + i + ': ' + String(o." ++ row.member ++ "); return 'ok'; })()";
        try ok(place.realm, read);
        if (place.world) |world| {
            try lookFrom(world, row, object);
            try ok(place.realm, read);
        }
    }
    try ok(place.realm, "delete globalThis.truth; 'ok'");
}

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn eachMemberIn(page: *Page, place: *Place, world_is: WorldIs, first_is: FirstIs) !void {
    if (world_is == .made_first) try place.makeWorld();
    inline for (rows, 0..) |row, i| {
        errdefer std.debug.print("{s}.{s} of {s}, made\n", .{ row.interface, row.member, row.make });
        try ok(place.realm, "globalThis." ++ comptime nameOf(i) ++ " = " ++ row.make ++ "; 'ok'");
    }
    if (world_is == .made_before_the_first_read) try place.makeWorld();
    inline for (rows, 0..) |row, i| {
        errdefer std.debug.print("{s}.{s} of {s}, first read\n", .{ row.interface, row.member, row.make });
        switch (first_is) {
            .the_page => try ok(place.realm, comptime nameOf(i) ++ "." ++ row.member ++ "; 'ok'"),
            .native_code => try tellTruth(row, try page_mod.platformObject(place.realm, nameOf(i)), place.realm),
            .the_world => if (place.world) |world| {
                try Place.give(world, "given", .{ .instance = try page_mod.platformObject(place.realm, nameOf(i)) });
                try ok(world, "given." ++ row.member ++ "; delete globalThis.given; 'ok'");
            },
        }
    }
    if (world_is == .made_after_the_first_read) try place.makeWorld();
    try look(place);
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    try look(place);
    for (0..2) |_| {
        ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    }
    try look(place);
}

/// The members of `rows` in a page of its own, and in a realm that is made once the page's has read them all.
fn eachMember(from_snapshot: bool) !void {
    for (std.enums.values(WorldIs)) |world_is| for (std.enums.values(FirstIs)) |first_is| {
        if (first_is == .the_world and world_is != .made_first and world_is != .made_before_the_first_read) continue;
        errdefer std.debug.print("the world: {s}; read first by {s}\n", .{ @tagName(world_is), @tagName(first_is) });
        var page = try Page.makeWith(.{ .from_snapshot = from_snapshot });
        defer page.end();
        var place: Place = .{ .realm = page.realm };
        try eachMemberIn(&page, &place, world_is, first_is);
        errdefer std.debug.print("in a realm made later\n", .{});
        var later: Place = .{ .realm = try page.frameWithDocument() };
        try eachMemberIn(&page, &later, world_is, first_is);
        // The first realm's are as they were.
        try look(&place);
    };
}

test "node650: what a page reads from the field of a wrapper is what native code says that the object has" {
    try eachMember(false);
}

/// `numbers`, and the sheets of a document and of a shadow root, by what script put there.
fn eachNumberIn(page: *const Page, place: *Place, world_is: WorldIs) !void {
    if (world_is == .made_first) try place.makeWorld();
    try ok(place.realm,
        \\globalThis.host = document.createElement('div'); globalThis.shadow = host.attachShadow({ mode: 'open' });
        \\globalThis.sheets = []; for (let i = 0; i < 13; i++) sheets.push(new CSSStyleSheet());
        \\globalThis.sheetsOf = function (root, n) {
        \\  const all = root.adoptedStyleSheets;
        \\  if (all !== root.adoptedStyleSheets) return 'a Proxy of its own each time';
        \\  if (all.length !== n) return 'length ' + all.length + ' for ' + n;
        \\  for (let k = 0; k < 3; k++) for (let i = 0; i < n; i++) if (all[i] !== sheets[i] || root.adoptedStyleSheets[i] !== sheets[i]) return 'sheet ' + i + ' of ' + n + ' is another';
        \\  return all[n] === undefined ? 'ok' : 'one more';
        \\};
        \\'ok'
    );
    inline for (numbers, 0..) |row, i| try ok(place.realm, "globalThis." ++ comptime nameOf(i) ++ " = " ++ row.make ++ "; 'ok'");
    if (world_is == .made_before_the_first_read) try place.makeWorld();
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        inline for (numbers, 0..) |row, i| {
            errdefer std.debug.print("{s} of {s}\n", .{ row.interface, row.make });
            const read = "(() => { const o = " ++ comptime nameOf(i) ++ ", are = " ++ row.are ++ "; for (let i = 0; i < 3; i++) for (const name in are) if (!Object.is(o[name], are[name])) return name + ' is ' + o[name]; return 'ok'; })()";
            try ok(place.realm, read);
            if (place.world) |world| {
                // (From here it has an instance, which its fields say no more of.)
                try Place.give(world, "given", .{ .instance = try page_mod.platformObject(place.realm, nameOf(i)) });
                try ok(world, "(() => { const are = " ++ row.are ++ "; for (let i = 0; i < 3; i++) for (const name in are) if (!Object.is(given[name], are[name])) return name + ' is ' + given[name]; delete globalThis.given; return 'ok'; })()");
                try ok(place.realm, read);
            }
        }
        inline for (.{ "shadow", "document" }) |root| {
            for ([_]usize{ 0, 1, 3, 13, 2 }) |n| {
                var source: [256]u8 = undefined;
                errdefer std.debug.print("{d} sheets of {s}\n", .{ n, root });
                try ok(place.realm, try std.fmt.bufPrint(&source, "{s}.adoptedStyleSheets = sheets.slice(0, {d}); sheetsOf({s}, {d})", .{ root, n, root, n }));
                const world = place.world orelse continue;
                try Place.give(world, "given", .{ .instance = try page_mod.platformObject(place.realm, root) });
                // (What a world's script is given for it is GitHub #1299's. The page's own is to be as it was.)
                try ok(world, "for (let i = 0; i < 3; i++) given.adoptedStyleSheets; delete globalThis.given; 'ok'");
                try ok(place.realm, try std.fmt.bufPrint(&source, "sheetsOf({s}, {d})", .{ root, n }));
            }
        }
        if (round == 0 and world_is == .made_after_the_first_read) try place.makeWorld();
        if (round == 0) ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1) else ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    }
}

fn eachNumber(from_snapshot: bool) !void {
    for (std.enums.values(WorldIs)) |world_is| {
        errdefer std.debug.print("the world: {s}\n", .{@tagName(world_is)});
        var page = try Page.makeWith(.{ .from_snapshot = from_snapshot });
        defer page.end();
        var place: Place = .{ .realm = page.realm };
        try eachNumberIn(&page, &place, world_is);
        errdefer std.debug.print("in a realm made later\n", .{});
        var later: Place = .{ .realm = try page.frameWithDocument() };
        try eachNumberIn(&page, &later, world_is);
    }
}

test "node650: the numbers and the sheets that a page reads from fields are the ones it put there" {
    try eachNumber(false);
}

/// The snapshot this build generated (build.zig passes its path).
const snapshot_path = @import("test_snapshot").path;

/// `check` in agents and realms restored from this build's snapshot, as every page of the browser gets them. Skipped, saying so, where V8
/// was started in this process before: restoring the snapshot then ends in V8.
fn fromTheSnapshot(comptime check: fn (from_snapshot: bool) anyerror!void) !void {
    if (ffi.v8_Platform_IsInitialized()) {
        std.log.warn("skipping: V8 was started in this process before this test; run it in a process of its own", .{});
        return error.SkipZigTest;
    }
    const file = try std.Io.Dir.cwd().openFile(testing.io, snapshot_path, .{});
    defer file.close(testing.io);
    const bytes = try testing.allocator.alloc(u8, (try file.stat(testing.io)).size);
    defer testing.allocator.free(bytes);
    _ = try file.readPositionalAll(testing.io, bytes, 0);
    try test_process.startSnapshot(bytes);
    defer test_process.endSnapshot();
    try check(true);
}

test "node650: what a page reads from the field of a wrapper is what the object has in an agent restored from the snapshot" {
    try fromTheSnapshot(eachMember);
}

test "node650: the numbers and the sheets that a page reads from fields are its own in an agent restored from the snapshot" {
    try fromTheSnapshot(eachNumber);
}

/// Each of `made_unnamed` in a realm of its own, in which it is the first of its interface: the page's, or one made later. It is asked what
/// it is before anybody names its interface, and what it has is that one's.
fn eachUnnamed(from_snapshot: bool) !void {
    inline for (made_unnamed) |row| for ([_]bool{ false, true }) |later| for ([_]bool{ false, true }) |in_a_world| {
        errdefer std.debug.print("{s} made by {s}; in a realm made later: {}; with a world: {}\n", .{ row.interface, row.make, later, in_a_world });
        var page = try Page.makeWith(.{ .from_snapshot = from_snapshot });
        defer page.end();
        // (The page's realm has made one before.)
        if (later) try ok(page.realm, row.make ++ "; " ++ row.make ++ "; 'ok'");
        var place: Place = .{ .realm = if (later) try page.frameWithDocument() else page.realm };
        if (in_a_world) try place.makeWorld();
        try ok(place.realm, "if (!document.documentElement) document.appendChild(document.createElement('html')); globalThis.made = []; for (let i = 0; i < 3; i++) made.push(" ++ row.make ++ "); 'ok'");
        try ok(place.realm, "(() => { const name = '" ++ row.interface ++ "';" ++
            \\  for (const [i, o] of made.entries()) {
            \\    const say = (what) => `the one made ${i} ${what}`;
            \\    if (Object.prototype.toString.call(o) !== `[object ${name}]`) return say('is ' + Object.prototype.toString.call(o));
            \\    if (typeof o.toJSON !== 'function' || !Object.keys(o.toJSON()).length) return say('has no toJSON()');
            \\    const proto = Object.getPrototypeOf(o);
            \\    if (proto === Object.prototype || proto !== Object.getPrototypeOf(made[0]) || proto.constructor?.name !== name) return say('has another prototype');
            \\  }
            \\  // Named from here on: it is the interface that they were of.
            \\  const Interface = globalThis[name];
            \\  for (const [i, o] of made.entries()) if (Object.getPrototypeOf(o) !== Interface.prototype || !(o instanceof Interface) || o.constructor !== Interface) return `the one made ${i} is of no interface that has a name`;
            \\  return 'ok';
            \\})()
        );
        const world = place.world orelse continue;
        // The world's own wrapper of it, of an interface that its script has not named either.
        try ok(place.realm, "globalThis.one = made[1]; 'ok'");
        try Place.give(world, "given", .{ .instance = try page_mod.platformObject(place.realm, "one") });
        try page_mod.expect(world, "Object.prototype.toString.call(given)", "[object " ++ row.interface ++ "]");
        try ok(world, "delete globalThis.given; 'ok'");
    };
}

test "node650: an object of numbers that native code makes is of its interface, though no script of the realm has named that" {
    try eachUnnamed(false);
}

test "node650: so is one that is made in an agent restored from the snapshot" {
    try fromTheSnapshot(eachUnnamed);
}
