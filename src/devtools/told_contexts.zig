//! The execution contexts that the clients of a tab were told of and that are still to
//! be made (GitHub #2181).
//!
//! A client that drives pages enables Runtime and asks for a world of its own as soon as
//! it has a tab, and goes to its page next. The tab's empty document has two contexts
//! then, and no script ever runs in either. Each document after it has the world as well,
//! and so has each frame in it, and a client that opens a page and asks its own script for
//! something never runs a line there. So the client is told of these contexts, and each is
//! made when something needs it: a command that names it, or that names none and means the
//! page's own; a script that reaches the Window; a node handed over.
//!
//! Chrome and Safari make a frame's own context when a client enables Runtime
//! (MainThreadDebugger::beginEnsureAllContextsInGroup; WebKit's PageRuntimeAgent::
//! reportExecutionContextCreation) and Firefox one with each document. Chrome makes a
//! world when it is asked for, and Firefox a sandbox when it is first used. A client can
//! tell the difference by what they cost alone.
//!
//! What it was told stays true. The engine keeps the name of such a context for it
//! (engine.inspectorReserveContext) and gives it to no other. A document that is left
//! takes its contexts with it, and the clients hear so of a frame's (`leaveFrame`); a page
//! that the back/forward cache keeps has them when it is shown again (`tellAll`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const isolated_worlds = @import("browser").isolated_worlds;
const protocol = @import("protocol/root.zig");
const json_rpc = @import("json_rpc.zig");
const runtime_domain = @import("domains/runtime.zig");
const contexts = @import("contexts.zig");
const frames = @import("frames.zig");
const PageSession = @import("page_session.zig").PageSession;
const BrowserSide = @import("browser_side.zig").BrowserSide;

const log = std.log.scoped(.devtools);

/// A Browser's (a supplement of its scope). On its own thread.
pub const ToldContexts = struct {
    allocator: Allocator,
    /// In the order they were told.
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

    /// The one that `matches`, with what goes with it.
    fn find(self: *ToldContexts, with: anytype, comptime matches: fn (@TypeOf(with), *const Told) bool) ?*Told {
        for (self.list.items) |*told| if (matches(with, told)) return told;
        return null;
    }

    fn remove(self: *ToldContexts, id: i64) void {
        for (self.list.items, 0..) |*told, i| if (told.name.id == id) {
            _ = self.list.orderedRemove(i);
            return;
        };
    }
};

const Told = struct {
    name: engine.InspectorContextName,
    page: Page,
    navigable: u64,
    /// The generation of its document's Window.
    window: u64,
    world: engine.WorldId,

    fn isIn(self: *const Told, bc: *frames.BrowsingContext) bool {
        return self.navigable == bc.id and self.window == generationOf(bc);
    }
};

/// A page of a tab: the number of its inspector group among the tab's (frames.zig).
const Page = struct {
    tab: u64,
    group: u16,

    /// The one that `tab` shows.
    fn shown(scope: *runtime.BrowserScope, tab: u64) Page {
        return .{ .tab = tab, .group = if (frames.ofScope(scope)) |records| records.groupOf(tab) else 0 };
    }

    fn has(self: Page, told: *const Told) bool {
        return std.meta.eql(self, told.page);
    }
};

fn generationOf(bc: *frames.BrowsingContext) ?u64 {
    return runtime.SlabAllocator.generationOf(frames.windowOf(bc) orelse return null);
}

fn navigableIn(scope: *runtime.BrowserScope, id: u64) ?*frames.BrowsingContext {
    return (dom.browser_state.existingNavigablesIn(scope) orelse return null).byId(id);
}

/// `session`'s Browser's, and the page that its tab shows; null where nobody was told of any.
fn of(session: *const PageSession) ?struct { *ToldContexts, *runtime.BrowserScope, Page } {
    const scope = (session.browser orelse return null).scope;
    const all = scope.existing(ToldContexts) orelse return null;
    if (all.list.items.len == 0) return null;
    return .{ all, scope, .shown(scope, session.tab) };
}

/// The clients of `bc`'s tab are told of its document's context in `world`, which is not
/// there, if they were not: its number. Those that enable Runtime later hear of it then
/// (`tellAll`). The document's own comes first, which is made known if it is there.
pub fn tell(side: *const BrowserSide, bc: *frames.BrowsingContext, world: engine.WorldId) ?i64 {
    const main = frames.mainRealmOf(bc) orelse return null;
    const agent = (side.browser orelse return null).agent orelse return null;
    const scope = main.browser_scope orelse return null;
    if (world != engine.main_world) {
        _ = tell(side, bc, engine.main_world) orelse return null;
    } else if (!main.waitsForEngine()) return contexts.registerTold(side.token, main, bc);
    if (nameFor(scope, bc, world)) |name| return name.id;
    const all = scope.of(ToldContexts) catch return null;
    all.token = side.token;
    all.list.ensureUnusedCapacity(all.allocator, 1) catch return null;
    const told: Told = .{
        .name = engine.inspectorReserveContext(agent) catch return null,
        .page = .shown(scope, bc.getTop().id),
        .navigable = bc.id,
        .window = generationOf(bc) orelse return null,
        .world = world,
    };
    all.list.appendAssumeCapacity(told);
    // What names it when the frame leaves the document (contexts.zig `forgetDocument`).
    if (world == engine.main_world and bc.parent != null) if (frames.ofScope(scope)) |records| records.noteContext(bc, told.name.id);
    for (side.sessions.items) |session| if (session.tab == told.page.tab and session.states.Runtime.enabled) sayCreated(session, bc, &told);
    return told.name.id;
}

/// `session` hears of every context that waits in the page that its tab shows, now that
/// the inspector has told it of the others.
pub fn tellAll(session: *PageSession) void {
    const all, const scope, const page = of(session) orelse return;
    for (all.list.items) |*told| if (page.has(told)) if (navigableIn(scope, told.navigable)) |bc| if (told.isIn(bc)) sayCreated(session, bc, told);
}

/// Runtime.executionContextCreated, as the inspector says it.
fn sayCreated(session: *PageSession, bc: *frames.BrowsingContext, told: *const Told) void {
    var buffer: [4096]u8 = undefined;
    var arena = std.heap.FixedBufferAllocator.init(&buffer);
    const its = contexts.describe(arena.allocator(), session.side.?.token, bc, worldNameOf(bc, told.world)) catch return;
    var unique: [48]u8 = undefined;
    // `frameId` last: a session that holds a frame's contexts back finds it there.
    var aux: std.json.ObjectMap = .empty;
    aux.put(arena.allocator(), "isDefault", .{ .bool = its.is_main }) catch return;
    aux.put(arena.allocator(), "type", .{ .string = its.type }) catch return;
    aux.put(arena.allocator(), "frameId", .{ .string = its.frame_id.slice() }) catch return;
    say(session, protocol.Runtime.executionContextCreated, .{ .context = .{
        .id = told.name.id,
        .origin = its.origin,
        .name = its.name,
        .uniqueId = uniqueId(&unique, &told.name),
        .auxData = .{ .object = aux },
    } });
}

/// An event goes the way of the inspector's own.
fn say(session: *PageSession, comptime E: type, params: E.Params) void {
    const message = json_rpc.encodeEvent(session.allocator, E, params, "") catch return log.warn("out of memory sending {s}", .{E.method});
    defer session.allocator.free(message);
    runtime_domain.hear(session, message);
}

fn uniqueId(buffer: *[48]u8, name: *const engine.InspectorContextName) []const u8 {
    return std.fmt.bufPrint(buffer, "{d}.{d}", .{ name.unique[0], name.unique[1] }) catch |err| invariant.unexpected(err, @src());
}

/// The name of `world`, which is `bc`'s; null for the page's own. BORROWED while it is there.
fn worldNameOf(bc: *frames.BrowsingContext, world: engine.WorldId) ?[]const u8 {
    if (world == engine.main_world) return null;
    const main = frames.mainRealmOf(bc) orelse return "";
    const worlds = isolated_worlds.existing(main.browser_scope orelse return "") orelse return "";
    return if (worlds.lookup(world)) |its| its.name else "";
}

/// Whether a context waits in the page that `session`'s tab shows.
pub fn any(session: *const PageSession) bool {
    const all, _, const page = of(session) orelse return false;
    return all.find(page, Page.has) != null;
}

/// The context with the number `id` of the page that `session`'s tab shows is made, if it
/// waits.
pub fn makeNumber(session: *const PageSession, id: i64) void {
    const all, const scope, const page = of(session) orelse return;
    for (all.list.items) |told| if (told.name.id == id) return if (page.has(&told)) make(all, scope, told);
}

/// The same of the one with the unique id `text`.
pub fn makeUnique(session: *const PageSession, text: []const u8) void {
    const all, const scope, const page = of(session) orelse return;
    var buffer: [48]u8 = undefined;
    for (all.list.items) |told| if (page.has(&told) and std.mem.eql(u8, uniqueId(&buffer, &told.name), text)) return make(all, scope, told);
}

/// `told` is made, and the inspector told of it (contexts.zig `registerWithToken`, which
/// takes it off the list).
fn make(all: *ToldContexts, scope: *runtime.BrowserScope, told: Told) void {
    // One that did not come to be is gone for good.
    defer all.remove(told.name.id);
    const bc = navigableIn(scope, told.navigable) orelse return;
    if (!told.isIn(bc)) return;
    const main = frames.mainRealmOf(bc) orelse return;
    const realm = isolated_worlds.worldRealm(main, told.world) catch |err| {
        log.warn("devtools: a world that a client was told of was not made: {}", .{err});
        return;
    };
    if (realm.engineContext() != null) _ = contexts.registerTold(all.token, realm, bc);
}

/// What the clients of `bc` were told of its document's context in `world`; null where they
/// were told nothing, or it is made.
pub fn nameFor(scope: *runtime.BrowserScope, bc: *frames.BrowsingContext, world: engine.WorldId) ?engine.InspectorContextName {
    const all = scope.existing(ToldContexts) orelse return null;
    for (all.list.items) |*told| if (told.world == world and told.isIn(bc)) return told.name;
    return null;
}

/// The inspector knows context `id` now, or never will.
pub fn forget(scope: *runtime.BrowserScope, id: i64) void {
    if (scope.existing(ToldContexts)) |all| all.remove(id);
}

/// Tab `bc` has left a page (`turn`), whose contexts go with it unless the back/forward
/// cache keeps it. Those of a page whose Window the next one has taken over are its own
/// from then on, and are made for it: the inspector is told of them again.
pub fn leavePage(scope: *runtime.BrowserScope, bc: *frames.BrowsingContext, turn: frames.Frames.Turn) void {
    const all = scope.existing(ToldContexts) orelse return;
    const left: Page = .{ .tab = bc.id, .group = turn.left };
    if (turn.left_is_kept) return;
    while (all.find(left, Page.has)) |told| {
        const its = told.*;
        if (its.isIn(bc)) make(all, scope, its) else all.remove(its.name.id);
    }
}

/// The back/forward cache has let page `group` of `tab` go.
pub fn forgetPage(scope: *runtime.BrowserScope, tab: u64, group: u16) void {
    const all = scope.existing(ToldContexts) orelse return;
    while (all.find(Page{ .tab = tab, .group = group }, Page.has)) |told| all.remove(told.name.id);
}

/// Tab `tab` is gone, with all its pages.
pub fn forgetTab(scope: *runtime.BrowserScope, tab: u64) void {
    const all = scope.existing(ToldContexts) orelse return;
    const Of = struct {
        fn it(id: u64, told: *const Told) bool {
            return told.page.tab == id;
        }
    };
    while (all.find(tab, Of.it)) |told| all.remove(told.name.id);
}

/// Frame `navigable` has left its document, or is gone: the tab's clients hear that its
/// contexts are too, as the inspector tells them of those that it knows.
pub fn leaveFrame(side: *const BrowserSide, navigable: u64) void {
    const scope = (side.browser orelse return).scope;
    const all = scope.existing(ToldContexts) orelse return;
    const Of = struct {
        fn it(id: u64, told: *const Told) bool {
            return told.navigable == id;
        }
    };
    while (all.find(navigable, Of.it)) |told| {
        const its = told.*;
        all.remove(its.name.id);
        var unique: [48]u8 = undefined;
        for (side.sessions.items) |session| if (session.tab == its.page.tab and session.states.Runtime.enabled) say(session, protocol.Runtime.executionContextDestroyed, .{
            .executionContextId = its.name.id,
            .executionContextUniqueId = uniqueId(&unique, &its.name),
        });
    }
}
