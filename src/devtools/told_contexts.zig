//! The execution contexts of a tab's first document that its client was told of and
//! that are still to be made (GitHub #2181).
//!
//! A client that drives pages enables Runtime and asks for a world of its own as soon
//! as it has a tab, and goes to its page next. The empty document of the tab has two
//! contexts then, and no script ever runs in either. So the client is told of them, and
//! each is made when something needs it: a command that names it, or that names none
//! and means the page's own; a script that reaches the Window; a node handed over.
//!
//! Chrome and Safari make a frame's own context when a client enables Runtime
//! (MainThreadDebugger::beginEnsureAllContextsInGroup; WebKit's PageRuntimeAgent::
//! reportExecutionContextCreation) and Firefox one with each document, and each makes a
//! world when it is asked for. A client can tell the difference by what they cost alone.
//!
//! What it was told stays true. The engine keeps the name of such a context for it
//! (engine.inspectorReserveContext) and gives it to no other, and since the inspector
//! counts its contexts, what was told first is made first: a context that comes from
//! elsewhere finds all of these made (`makeBefore`). That is another page of the same
//! Browser, for the tab's own next page comes when these are forgotten.

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const isolated_worlds = @import("browser").isolated_worlds;
const protocol = @import("protocol/root.zig");
const contexts = @import("contexts.zig");
const frames = @import("frames.zig");
const PageSession = @import("page_session.zig").PageSession;
const BrowserSide = @import("browser_side.zig").BrowserSide;

const log = std.log.scoped(.devtools);

/// A Browser's (a supplement of its scope). On its own thread.
pub const ToldContexts = struct {
    allocator: Allocator,
    /// In the order they were told, which is that of their numbers.
    list: std.ArrayListUnmanaged(Told) = .empty,
    /// The Browser's devtools token (ids.zig).
    token: u64 = 0,

    pub fn init(allocator: Allocator) ToldContexts {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ToldContexts) void {
        self.list.deinit(self.allocator);
        self.* = undefined;
    }

    fn placeOf(self: *const ToldContexts, id: i64) ?usize {
        for (self.list.items, 0..) |*told, i| if (told.name.id == id) return i;
        return null;
    }

    fn firstOf(self: *const ToldContexts, navigable: u64) ?Told {
        for (self.list.items) |told| if (told.navigable == navigable) return told;
        return null;
    }
};

const Told = struct {
    name: engine.InspectorContextName,
    /// The tab.
    navigable: u64,
    /// The generation of its document's Window.
    window: u64,
    world: engine.WorldId,

    fn isOf(self: *const Told, bc: *frames.BrowsingContext, world: engine.WorldId) bool {
        return self.world == world and self.isIn(bc);
    }

    fn isIn(self: *const Told, bc: *frames.BrowsingContext) bool {
        return self.navigable == bc.id and self.window == generationOf(bc);
    }
};

fn generationOf(bc: *frames.BrowsingContext) ?u64 {
    return runtime.SlabAllocator.generationOf(frames.windowOf(bc) orelse return null);
}

fn existing(bc: *frames.BrowsingContext) ?*ToldContexts {
    const main = frames.mainRealmOf(bc) orelse return null;
    return (main.browser_scope orelse return null).existing(ToldContexts);
}

/// The clients of tab `bc`, whose document's realm waits, are told of its context in
/// `world`, if they were not: its number. The page's own comes first. Those that enable
/// Runtime later hear of it then (`tellAll`).
pub fn tell(side: *const BrowserSide, bc: *frames.BrowsingContext, world: engine.WorldId) ?i64 {
    if (world != engine.main_world and tell(side, bc, engine.main_world) == null) return null;
    const agent = (side.browser orelse return null).agent orelse return null;
    const scope = (frames.mainRealmOf(bc) orelse return null).browser_scope orelse return null;
    const all = scope.of(ToldContexts) catch return null;
    for (all.list.items) |*told| if (told.isOf(bc, world)) return told.name.id;
    // (The page's own is not there any more once it is made.)
    if (world == engine.main_world) if (engine.inspectorContextId(frames.mainRealmOf(bc).?)) |id| return id;
    all.token = side.token;
    all.list.ensureUnusedCapacity(all.allocator, 1) catch return null;
    const told: Told = .{
        .name = engine.inspectorReserveContext(agent) catch return null,
        .navigable = bc.id,
        .window = generationOf(bc) orelse return null,
        .world = world,
    };
    all.list.appendAssumeCapacity(told);
    for (side.sessions.items) |session| if (session.tab == bc.id and session.states.Runtime.enabled) say(session, bc, &told);
    return told.name.id;
}

/// `session` hears of every context of its tab `bc` that waits: it enables Runtime, whose
/// other contexts the inspector tells it of.
pub fn tellAll(session: *PageSession, bc: *frames.BrowsingContext) void {
    const all = existing(bc) orelse return;
    for (all.list.items) |*told| if (told.isIn(bc)) say(session, bc, told);
}

/// Runtime.executionContextCreated, as the inspector says it.
fn say(session: *PageSession, bc: *frames.BrowsingContext, told: *const Told) void {
    var buffer: [4096]u8 = undefined;
    var arena = std.heap.FixedBufferAllocator.init(&buffer);
    const its = contexts.describe(arena.allocator(), session.side.?.token, bc, nameOf(bc, told.world)) catch return;
    var unique: [48]u8 = undefined;
    var aux: std.json.ObjectMap = .empty;
    aux.put(arena.allocator(), "isDefault", .{ .bool = its.is_main }) catch return;
    aux.put(arena.allocator(), "type", .{ .string = its.type }) catch return;
    aux.put(arena.allocator(), "frameId", .{ .string = its.frame_id.slice() }) catch return;
    session.emit(protocol.Runtime.executionContextCreated, .{ .context = .{
        .id = told.name.id,
        .origin = its.origin,
        .name = its.name,
        .uniqueId = uniqueId(&unique, &told.name),
        .auxData = .{ .object = aux },
    } });
}

fn uniqueId(buffer: *[48]u8, name: *const engine.InspectorContextName) []const u8 {
    return std.fmt.bufPrint(buffer, "{d}.{d}", .{ name.unique[0], name.unique[1] }) catch |err| invariant.unexpected(err, @src());
}

/// The name of `world`, which is `bc`'s; null for the page's own. BORROWED while it is there.
fn nameOf(bc: *frames.BrowsingContext, world: engine.WorldId) ?[]const u8 {
    if (world == engine.main_world) return null;
    const main = frames.mainRealmOf(bc) orelse return "";
    const worlds = isolated_worlds.existing(main.browser_scope orelse return "") orelse return "";
    return if (worlds.lookup(world)) |its| its.name else "";
}

/// Whether a client of `bc` was told of a context that waits.
pub fn any(bc: *frames.BrowsingContext) bool {
    const all = existing(bc) orelse return false;
    for (all.list.items) |*told| if (told.isIn(bc)) return true;
    return false;
}

/// The context of `bc` with the number `id`, made if a client was only told of it.
pub fn makeNumber(bc: *frames.BrowsingContext, id: i64) void {
    const all = existing(bc) orelse return;
    const told = all.list.items[all.placeOf(id) orelse return];
    if (told.isIn(bc)) make(all, bc, &told);
}

/// The same of the one with the unique id `text`.
pub fn makeUnique(bc: *frames.BrowsingContext, text: []const u8) void {
    const all = existing(bc) orelse return;
    var buffer: [48]u8 = undefined;
    for (all.list.items) |told| if (told.isIn(bc) and std.mem.eql(u8, uniqueId(&buffer, &told.name), text)) return make(all, bc, &told);
}

/// The inspector is about to be told of a context: what a client was told of before it is
/// made now. `id`: the number that the client was told of that one, or null: it comes
/// after all of these.
pub fn makeBefore(scope: *runtime.BrowserScope, id: ?i64) void {
    const all = scope.existing(ToldContexts) orelse return;
    while (all.list.items.len > 0) {
        const told = all.list.items[0];
        if (id) |own| if (told.name.id >= own) return;
        const navigables = dom.browser_state.existingNavigablesIn(scope);
        const bc = (if (navigables) |list| list.byId(told.navigable) else null) orelse {
            _ = all.list.orderedRemove(0);
            continue;
        };
        make(all, bc, &told);
    }
}

/// `told` is made, and the inspector told of it (contexts.zig `registerWithToken`, which
/// takes it off the list).
fn make(all: *ToldContexts, bc: *frames.BrowsingContext, told: *const Told) void {
    // One that did not come to be is gone for good.
    defer if (all.placeOf(told.name.id)) |i| {
        _ = all.list.orderedRemove(i);
    };
    if (!told.isIn(bc)) return;
    const main = frames.mainRealmOf(bc) orelse return;
    const realm = isolated_worlds.worldRealm(main, told.world) catch |err| {
        log.warn("devtools: a world that a client was told of was not made: {}", .{err});
        return;
    };
    if (realm.engineContext() == null) return;
    contexts.registerTold(all.token, realm, bc);
}

/// What the clients of `bc` were told of its context in `world`, which has come to be:
/// the inspector knows it by that. Null: they were told nothing.
pub fn nameFor(bc: *frames.BrowsingContext, world: engine.WorldId) ?engine.InspectorContextName {
    const all = existing(bc) orelse return null;
    for (all.list.items) |*told| if (told.isOf(bc, world)) return told.name;
    return null;
}

/// The inspector knows context `id` now, or never will.
pub fn forget(scope: *runtime.BrowserScope, id: i64) void {
    const all = scope.existing(ToldContexts) orelse return;
    if (all.placeOf(id)) |i| _ = all.list.orderedRemove(i);
}

/// The document of tab `bc` is left: so are its contexts. A page that has taken over the
/// Window has them, and the inspector is told of them again.
pub fn leave(scope: *runtime.BrowserScope, bc: *frames.BrowsingContext) void {
    const all = scope.existing(ToldContexts) orelse return;
    while (all.firstOf(bc.id)) |told| make(all, bc, &told);
}

/// Tab `navigable` is gone.
pub fn forgetTab(scope: *runtime.BrowserScope, navigable: u64) void {
    const all = scope.existing(ToldContexts) orelse return;
    while (all.firstOf(navigable)) |told| forget(scope, told.name.id);
}
