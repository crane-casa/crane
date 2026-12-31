//! The agent's inspector on V8 (engine_protocol.zig section 4.2b
//! [inspector_protocol]; tmp/plans/cdp-part1-design.md 3.4; the user's ruling
//! D3, 2026-11-21): V8's own v8_inspector, as Chrome's - Blink's
//! MainThreadDebugger owns its isolate's V8Inspector and is its client, and
//! DevToolsSession hands every method V8InspectorSession::canDispatchMethod
//! accepts to V8 (third_party/blink/renderer/core/inspector/
//! main_thread_debugger.cc, devtools_session.cc; BSD-3 - reproduced, not
//! copied).
//!
//! - ONE inspector per agent (V8 allows one per isolate): `Inspector`, on the
//!   agent's record (protocol_agents.inspectorOf), made on the first need -
//!   the console's first REPL evaluation (protocol_repl.zig) or a host's
//!   first session or registration - and ended in the agent's end's two
//!   steps: `end` (every host session disconnected, every registered context
//!   forgotten while the contexts exist), then `destroy` (the V8Inspector
//!   deleted, after the agent's last microtask checkpoints, before its
//!   isolate is disposed).
//! - CONTEXTS are registered by the HOST (`register`, engine.
//!   inspectorContextCreated), never by the adapter at a realm's making: a
//!   realm is made before its document commits, and CDP clients drop a
//!   context reported before executionContextsCleared (lane cdph's notes,
//!   tmp/plans/cdph-inspector-notes.md: the host registers at commit). Each
//!   registration is on its realm's finalizer list, so the realm's end tells
//!   V8 while the context exists. A context belongs to one group: registering
//!   it in another moves it.
//! - HOST SESSIONS (`Session`, engine.inspectorConnect): a V8InspectorSession
//!   in the host's group whose messages go to the host's channel as JSON, which
//!   the adapter writes (inspector_json.zig). What V8 does not save of a
//!   session with its state, the breakpoints by URL, the adapter keeps
//!   (inspector_breakpoints.zig).
//!   -Dcdp=false compiles them out (the capability is unsupported, so no
//!   operation of this file but the REPL's `inspectorOf` is referenced; the
//!   C++ session machinery behind them is reached only from here, and the
//!   linker drops it); the REPL's use of the inspector stays.
//! - WRAP: a value becomes a remote object of a session as in Blink, by the
//!   session's own wrapObject (v8_wrapper.cpp CraneInspectorSession::Wrap): no
//!   script of the page's or of Crane's is asked for it (GitHub #1416).
//! - CONSOLE: Crane's console is the Console Standard's namespace, not V8's,
//!   so V8 never sees a console call. Each realm keeps V8's own console object
//!   (interface_bindings.installNamespaces, -Dcdp), and the Logger
//!   step calls its method with the same arguments (`consoleMessage`): V8's
//!   console delegate - the inspector's V8Console - stores and reports the
//!   message exactly as Chrome's does.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const platform = @import("platform");

const ffi = @import("ffi.zig");
const support = @import("protocol_support.zig");
const realm_finalizers = @import("realm_finalizers.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;
const context_manager = @import("context_manager.zig");
const held_objects = @import("held_objects.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const waiting_agent = @import("waiting_agent.zig");
const realm_entry = @import("realm_entry.zig");
const inspector_json = @import("inspector_json.zig");
const inspector_own_script = @import("inspector_own_script.zig");
const inspector_breakpoints = @import("inspector_breakpoints.zig");
const Numbers = @import("inspector_context_numbers.zig").Numbers;
const Breakpoints = inspector_breakpoints.Breakpoints;

const Context = engine.Context;
const JSValue = engine.JSValue;
const Error = engine.Error;

const log = std.log.scoped(.protocol_inspector);

/// The console's own group: realms the console evaluates in that no host
/// registered (protocol_repl.zig). Above every group a host numbers (CDP
/// numbers its tabs from 1).
pub const repl_group: c_int = 0x7fff_fff0;

/// THE agent's inspector.
pub const Inspector = struct {
    allocator: std.mem.Allocator,
    isolate: *ffi.Isolate,
    native: *ffi.Inspector,
    /// What V8's client asks the host (v8_wrapper.cpp CraneInspectorHooks),
    /// at a stable address: the C++ side copies it.
    hooks: ffi.InspectorHooks = undefined,
    /// engine.installInspectorClient; null: none.
    client: ?*const engine.InspectorClient = null,
    /// The realms registered and not forgotten, each on its realm's list.
    realms: std.ArrayListUnmanaged(*Registered) = .empty,
    /// The host sessions connected.
    sessions: std.ArrayListUnmanaged(*Session) = .empty,
    /// The host's groups (engine.InspectorGroup, a tab's id) as V8's int
    /// group ids, numbered from 1 in the order the host first names them
    /// (`v8Group`); never `repl_group`.
    groups: std.AutoHashMapUnmanaged(engine.InspectorGroup, c_int) = .empty,
    next_group: c_int = 1,
    /// The last context id that V8 gave out. It counts from 1.
    last_id: c_int = 0,
    /// The last one that is taken: V8's, or one that a host keeps for a context
    /// that is to come (`reserve`).
    last_taken: c_int = 0,
    /// The contexts that V8 has another id for than the host's.
    numbers: Numbers = .{},
    /// Whether V8 is told of a context that the host has told the sessions of
    /// already: they do not hear V8's executionContextCreated of it (`onSend`).
    is_known: bool = false,
    /// `end` ran: nothing is registered or connected any more.
    ended: bool = false,
    /// How many stacks `inspectorCaptureStack` asked V8 to capture (tests
    /// read it: tests/v8/inspector_bridge_test.zig).
    capture_asks: u64 = 0,

    pub fn create(allocator: std.mem.Allocator, isolate: *ffi.Isolate, client: ?*const engine.InspectorClient) Error!*Inspector {
        const self = try allocator.create(Inspector);
        errdefer allocator.destroy(self);
        // What it calls itself, its contexts and every object that a client has a name for is no other agent's: a
        // client has sessions on pages of several processes, and may still have the names of a page that crashed,
        // which the next one is not to answer to.
        const native = ffi.v8_Inspector_New(isolate, fillRandom) orelse return error.OperationFailed;
        self.* = .{ .allocator = allocator, .isolate = isolate, .native = native, .client = client };
        self.hooks = .{
            .host = self,
            .run_if_waiting = runIfWaiting,
            .run_message_loop_on_pause = runMessageLoopOnPause,
            .quit_message_loop_on_pause = quitMessageLoopOnPause,
            .default_context = defaultContext,
            .value_subtype = valueSubtype,
            .held_subtype = heldSubtype,
            .description = description,
            .any_interface = anyInterface,
            .begin_user_gesture = beginUserGesture,
        };
        ffi.v8_Inspector_SetHooks(native, &self.hooks);
        return self;
    }

    /// The agent's end, step 1 (protocol_agents.endAgent, before its record
    /// is forgotten): every host session's V8 session goes - a host that did
    /// not disconnect its own hears nothing more, and its later
    /// `inspectorDisconnect` frees only the record - and every registered
    /// context is forgotten while it exists.
    pub fn end(self: *Inspector) void {
        if (self.ended) return;
        self.ended = true;
        for (self.sessions.items) |session| session.endNative();
        while (self.realms.pop()) |registered| {
            unlinkRegistered(registered);
            self.numbers.remove(registered.id);
            self.allocator.destroy(registered);
        }
        ffi.v8_Inspector_DetachContexts(self.native);
        ffi.v8_Inspector_SetHooks(self.native, null);
    }

    /// The agent's end, step 2 (after its last microtask checkpoints, before
    /// its isolate is disposed, with the isolate entered): the V8Inspector
    /// goes - the console's sessions went before it (protocol_repl) - then
    /// this.
    pub fn destroy(self: *Inspector) void {
        if (!self.ended) self.end();
        // Sessions a host never disconnected: their records go with the agent.
        while (self.sessions.pop()) |session| session.free();
        ffi.v8_Inspector_Delete(self.native);
        self.realms.deinit(self.allocator);
        self.sessions.deinit(self.allocator);
        self.groups.deinit(self.allocator);
        self.numbers.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// V8's group id for the host's `group`, numbered on first use.
    pub fn v8Group(self: *Inspector, group: engine.InspectorGroup) Error!c_int {
        if (self.groups.get(group)) |known| return known;
        if (self.next_group >= repl_group) return error.OperationFailed;
        const id = self.next_group;
        try self.groups.put(self.allocator, group, id);
        self.next_group += 1;
        return id;
    }

    /// The host's group of V8's `id`, if it is one (not the console's).
    fn hostGroup(self: *const Inspector, id: c_int) ?engine.InspectorGroup {
        var it = self.groups.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* == id) return entry.key_ptr.*;
        }
        return null;
    }

    /// Whether the agent is a tab's: one of the realms known here is a Window's.
    fn hasWindows(self: *const Inspector) bool {
        for (self.realms.items) |registered| if (registered.realm.isWindow()) return true;
        return false;
    }

    fn registeredOf(self: *Inspector, realm: Context) ?*Registered {
        for (self.realms.items) |registered| {
            if (registered.realm == realm) return registered;
        }
        return null;
    }

    fn registeredById(self: *Inspector, id: c_int) ?*Registered {
        for (self.realms.items) |registered| {
            if (registered.id == id) return registered;
        }
        return null;
    }

    /// The id and the unique id of a context that is to come (engine.inspectorReserveContext).
    fn reserve(self: *Inspector) engine.InspectorContextName {
        self.last_taken += 1;
        var name: engine.InspectorContextName = .{ .id = self.last_taken, .unique = undefined };
        ffi.v8_Inspector_DrawUnique(self.native, &name.unique);
        return name;
    }

    /// Make `realm` known in `group` (`InspectorContext`); its context id. A
    /// realm known in another group is forgotten there first.
    pub fn register(self: *Inspector, info: RegisterInfo) Error!c_int {
        if (self.ended) return error.OperationFailed;
        const realm = info.realm;
        // First: who hears that a realm has its context now may make it known (WindowRealmOptions.engine_made).
        const engine_ctx = realm.engineContext() orelse return error.OperationFailed;
        if (self.registeredOf(realm)) |known| {
            if (known.group == info.group) return known.id;
            self.forget(known);
        }
        const list = realm_finalizers.listOf(realm);
        if (list) |l| if (l.ended) return error.OperationFailed;
        const context: *ffi.Context = @ptrCast(@alignCast(engine_ctx));
        const registered = try self.allocator.create(Registered);
        errdefer self.allocator.destroy(registered);
        try self.realms.ensureUnusedCapacity(self.allocator, 1);
        try self.numbers.ensureRoom(self.allocator);
        const id: c_int = if (info.known_as) |name| @intCast(name.id) else self.last_taken + 1;
        // V8 gives the next one, and passes over those that others were promised. Where
        // it is past this one, it has one here that nobody else has.
        const native = if (id > self.last_id) id else self.last_taken + 1;
        self.is_known = info.known_as != null;
        defer self.is_known = false;
        const got = ffi.v8_Inspector_ContextCreated(self.native, context, info.group, info.name.ptr, info.name.len, info.origin.ptr, info.origin.len, info.aux_data.ptr, info.aux_data.len, native - self.last_id - 1, if (info.known_as) |*name| &name.unique else null);
        if (got == 0) return error.OperationFailed;
        invariant.assert(got == native, @src());
        self.last_id = native;
        self.last_taken = @max(self.last_taken, native);
        if (native != id) self.numbers.add(id, native);
        registered.* = .{ .inspector = self, .realm = realm, .id = id, .native = native, .group = info.group, .is_default = info.is_default };
        if (list) |l| {
            l.add(&registered.node) catch {
                self.contextGone(id, native);
                return error.OperationFailed;
            };
            registered.cache = cacheOfList(l);
            registered.cache.?.inspector_registrations += 1;
        }
        self.realms.appendAssumeCapacity(registered);
        return id;
    }

    /// Forget `registered`: contextDestroyed, off its realm's list.
    fn forget(self: *Inspector, registered: *Registered) void {
        unlinkRegistered(registered);
        self.remove(registered);
        const id = registered.id;
        const native = registered.native;
        self.allocator.destroy(registered);
        self.contextGone(id, native);
    }

    /// contextDestroyed, which says the context's id to the sessions once more.
    fn contextGone(self: *Inspector, id: c_int, native: c_int) void {
        ffi.v8_Inspector_ContextDestroyed(self.native, native);
        self.numbers.remove(id);
    }

    fn remove(self: *Inspector, registered: *Registered) void {
        for (self.realms.items, 0..) |item, i| {
            if (item != registered) continue;
            _ = self.realms.swapRemove(i);
            return;
        }
    }

    /// Every realm of `group` forgotten, and V8's resetContextGroup:
    /// Runtime.executionContextsCleared.
    pub fn resetGroup(self: *Inspector, group: c_int) void {
        var i: usize = self.realms.items.len;
        while (i > 0) {
            i -= 1;
            const registered = self.realms.items[i];
            if (registered.group != group) continue;
            unlinkRegistered(registered);
            _ = self.realms.swapRemove(i);
            self.numbers.remove(registered.id);
            self.allocator.destroy(registered);
        }
        ffi.v8_Inspector_ResetGroup(self.native, group);
    }
};

/// What `Inspector.register` takes: engine.InspectorContext with the
/// adapter's group type.
pub const RegisterInfo = struct {
    realm: Context,
    group: c_int,
    name: []const u8 = "",
    origin: []const u8 = "",
    aux_data: []const u8 = "",
    is_default: bool = false,
    known_as: ?engine.InspectorContextName = null,
};

/// The realm adapter state a realm's finalizer list belongs to
/// (WrapperCache.finalizers).
fn cacheOfList(list: *realm_finalizers.List) *WrapperCache {
    return @alignCast(@fieldParentPtr("finalizers", list));
}

/// Take `registered` off its realm's list, and out of the realm's count of
/// registrations (WrapperCache.inspector_registrations).
fn unlinkRegistered(registered: *Registered) void {
    if (registered.node.list != null) {
        if (registered.cache) |cache| cache.inspector_registrations -= 1;
        registered.cache = null;
    }
    registered.node.unlink();
}

/// Whether the agent's inspector may know `realm`, read from the realm's
/// own adapter state with no lock (WrapperCache.inspector_registrations):
/// false when no registration of it stands, so the caller returns before
/// the agent registry's locked lookup (protocol_agents.recordOf, about
/// 127 ns) that finding the inspector is. True - the lookup goes on, and
/// is counted (WrapperCache.inspector_lookups) - when one does, and for a
/// realm with no wrapper cache (a context a test made by hand, one already
/// retired), which has no count.
pub fn mayBeRegistered(realm: Context) bool {
    if (realm.waitsForEngine()) return false;
    const list = realm_finalizers.listOf(realm) orelse return true;
    const cache = cacheOfList(list);
    if (cache.inspector_registrations == 0) return false;
    cache.inspector_lookups += 1;
    return true;
}

/// A realm the inspector knows: on its realm's list until it ends.
const Registered = struct {
    inspector: *Inspector,
    realm: Context,
    /// The host's.
    id: c_int,
    /// V8's, the same but where `Inspector.numbers` says so.
    native: c_int,
    group: c_int,
    is_default: bool,
    node: realm_finalizers.Node = .{ .drop = realmEnded },
    /// The realm adapter state whose list `node` is on, and whose count of
    /// registrations (WrapperCache.inspector_registrations) this is one of;
    /// null when it is on none.
    cache: ?*WrapperCache = null,

    /// The realm ended (realm_finalizers.List.drain; unlinked already): the
    /// inspector forgets its context now, while it exists.
    fn realmEnded(node: *realm_finalizers.Node) void {
        const self: *Registered = @fieldParentPtr("node", node);
        // The drain took it off the list (its `list` is null now): its
        // count, on the cache that is draining it - never through the realm,
        // which a cache's own end outlives.
        if (self.cache) |cache| cache.inspector_registrations -= 1;
        self.cache = null;
        const inspector = self.inspector;
        inspector.remove(self);
        const id = self.id;
        const native = self.native;
        inspector.allocator.destroy(self);
        inspector.contextGone(id, native);
    }
};

/// A host's session (engine.InspectorSession).
pub const Session = struct {
    inspector: *Inspector,
    /// Null once the agent's end took V8's session (`Inspector.end`).
    native: ?*ffi.InspectorSession,
    channel: engine.InspectorChannel,
    group: c_int,
    /// Its client's breakpoints by URL.
    breakpoints: Breakpoints,
    /// The command that changes them, while V8 has it.
    changing: ?*inspector_breakpoints.Command = null,

    /// V8's session goes: nothing more reaches the channel. (Inside a command of its own, V8's goes when that is over.)
    fn endNative(self: *Session) void {
        const native = self.native orelse return;
        self.native = null;
        ffi.v8_InspectorSession_Delete(native);
    }

    /// The session goes: V8's first, then this.
    fn free(self: *Session) void {
        self.endNative();
        self.breakpoints.deinit(self.inspector.allocator);
        self.inspector.allocator.destroy(self);
    }
};

/// In V8's answer to a command whose script was ended, as `inspector_json` writes
/// it. Its quotes are in no string that a page made.
const cut_off = "\"error\":{\"code\":-32000,\"message\":\"Execution was terminated\"";

fn sessionOf(session: *engine.InspectorSession) *Session {
    return @ptrCast(@alignCast(session));
}

/// A session's message out (CraneInspectorSession's channel): to the host, as
/// JSON. None once the agent of a tab is killed - its script reached its memory
/// limit, or the host ended it: V8's inspector would answer the command that was
/// running "Execution was terminated", where the renderer of a browser is gone
/// and answers nothing. The host has the command still, for the tab's crash.
/// Nobody has a worker's, which are answered until its end, as Chrome answers
/// what a worker was sent before it was terminated (GitHub #1587) - but for the
/// one whose script its end cut off. That one has no answer in Chrome 160, in
/// any of the ways that a worker can end (wpt-results/lanes/cmds1/evidence/hunt/
/// workergone.txt): its client hears that the worker is detached, and the error
/// before that told it of a page that navigated (GitHub #1958).
fn onSend(host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void {
    const session: *Session = @ptrCast(@alignCast(host orelse return));
    const is_ended = protocol_agents.memoryLimitExceeded(session.inspector.isolate);
    if (is_ended and session.inspector.hasWindows()) return;
    const allocator = session.inspector.allocator;
    var json: std.ArrayList(u8) = .empty;
    defer json.deinit(allocator);
    inspector_json.write(allocator, &json, bytes[0..length]) catch |err| {
        log.err("a message of the inspector is lost: {t}", .{err});
        return;
    };
    if (is_ended and std.mem.indexOf(u8, json.items, cut_off) != null) return;
    session.inspector.numbers.toHost(allocator, &json) catch |err| {
        log.err("a message of the inspector is lost: {t}", .{err});
        return;
    };
    if (session.inspector.is_known and std.mem.startsWith(u8, json.items, "{\"method\":\"Runtime.executionContextCreated\"")) return;
    const own = ffi.v8_KeptAnswers_ScriptId(session.inspector.isolate);
    if (own != 0) inspector_own_script.hide(&json, own);
    // Before the host hears the answer: the session's state, which it may ask for then, has the change.
    if (session.changing) |command| if (command.hear(allocator, json.items)) {
        session.changing = null;
        command.apply(allocator, &session.breakpoints) catch log.warn("a breakpoint will not outlive its page: out of memory", .{});
    };
    session.channel.send(session.channel.context, json.items);
}

// ---- V8InspectorClient's answers (CraneInspectorHooks) ----

fn inspectorOfHost(host: ?*anyopaque) ?*Inspector {
    return @ptrCast(@alignCast(host orelse return null));
}

/// (Not V8's own stream, nor a seeded Browser's, which a page's Math.random goes on from.)
fn fillRandom(bytes: [*]u8, length: usize) callconv(.c) void {
    platform.fillRandom(bytes[0..length]);
}

fn runIfWaiting(host: ?*anyopaque, group: c_int) callconv(.c) void {
    const inspector = inspectorOfHost(host) orelse return;
    const client = inspector.client orelse return;
    const steps = client.runIfWaitingForDebugger orelse return;
    steps(client.host, inspector.hostGroup(group) orelse return);
}

fn runMessageLoopOnPause(host: ?*anyopaque, group: c_int) callconv(.c) void {
    const inspector = inspectorOfHost(host) orelse return;
    const client = inspector.client orelse return;
    const steps = client.runMessageLoopOnPause orelse return;
    steps(client.host, inspector.hostGroup(group) orelse return);
}

fn quitMessageLoopOnPause(host: ?*anyopaque) callconv(.c) void {
    const inspector = inspectorOfHost(host) orelse return;
    const client = inspector.client orelse return;
    const steps = client.quitMessageLoopOnPause orelse return;
    steps(client.host);
}

/// V8InspectorClient::beginUserGesture: the realm that the client's script runs in is
/// the current one.
fn beginUserGesture(host: ?*anyopaque) callconv(.c) void {
    const inspector = inspectorOfHost(host) orelse return;
    const client = inspector.client orelse return;
    const steps = client.beginUserGesture orelse return;
    steps(client.host, context_manager.currentRealm(inspector.isolate) orelse return);
}

/// V8InspectorClient::ensureDefaultContextInGroup: the realm the host
/// registered as `group`'s default, its record's own handle (BORROWED).
fn defaultContext(host: ?*anyopaque, group: c_int) callconv(.c) ?*ffi.Context {
    const inspector = inspectorOfHost(host) orelse return null;
    for (inspector.realms.items) |registered| {
        if (registered.group != group or !registered.is_default) continue;
        const engine_ctx = registered.realm.engine_ctx orelse return null;
        return @ptrCast(@alignCast(engine_ctx));
    }
    return null;
}

/// V8InspectorClient::valueSubtype for a platform object: the host's answer
/// (engine.InspectorClient.valueSubtype), NUL-terminated for the C++ side.
fn valueSubtype(host: ?*anyopaque, instance: *anyopaque) callconv(.c) ?[*:0]const u8 {
    const inspector = inspectorOfHost(host) orelse return null;
    const client = inspector.client orelse return null;
    const steps = client.valueSubtype orelse return null;
    return subtypeText(steps(client.host, @ptrCast(@alignCast(instance))));
}

/// The same of a held object, which has no instance (held_objects.zig): the
/// host's answer for its interface (engine.InspectorClient.interfaceSubtype).
fn heldSubtype(host: ?*anyopaque, object: *ffi.Object) callconv(.c) ?[*:0]const u8 {
    const inspector = inspectorOfHost(host) orelse return null;
    const client = inspector.client orelse return null;
    const steps = client.interfaceSubtype orelse return null;
    return subtypeText(steps(client.host, held_objects.interfaceOf(inspector.isolate, object) orelse return null));
}

/// One of the protocol's subtypes, as static NUL-terminated text.
fn subtypeText(subtype: ?[]const u8) ?[*:0]const u8 {
    const text = subtype orelse return null;
    inline for (.{ "node", "array", "error", "blob", "trustedtype" }) |known| {
        if (std.mem.eql(u8, text, known)) return known;
    }
    return null;
}

/// V8InspectorClient::descriptionForValueSubtype: the host's answer into the
/// C++ side's buffer.
fn description(host: ?*anyopaque, instance: *anyopaque, buffer: [*]u8, capacity: usize) callconv(.c) usize {
    const inspector = inspectorOfHost(host) orelse return 0;
    const client = inspector.client orelse return 0;
    const steps = client.descriptionForValueSubtype orelse return 0;
    const written = steps(client.host, @ptrCast(@alignCast(instance)), buffer[0..capacity]) orelse return 0;
    return written.len;
}

/// The templates of the isolate's interfaces, for what the isolate's heap
/// query leaves out (v8_wrapper.cpp isInspectableHeapObject).
fn anyInterface(host: ?*anyopaque, data: ?*anyopaque, asks: *const fn (data: ?*anyopaque, template: *ffi.FunctionTemplate) callconv(.c) bool) callconv(.c) bool {
    const inspector = inspectorOfHost(host) orelse return false;
    const storage = isolate_templates.getTemplateStorage(inspector.isolate) orelse return false;
    var registered = storage.registered.valueIterator();
    while (registered.next()) |interface| if (asks(data, interface.template)) return true;
    return false;
}

// ============================================================================
// The operations
// ============================================================================

/// The inspector of `agent` if it has one: one that waits for its isolate has none.
fn existingOfAgent(agent: *engine.Agent) ?*Inspector {
    return protocol_agents.existingInspectorOf(waiting_agent.existingIsolate(agent) orelse return null);
}

/// The inspector of `agent`, made with its first use, and its isolate with it.
fn ofAgent(agent: *engine.Agent) ?*Inspector {
    return protocol_agents.inspectorOf(waiting_agent.isolateOf(agent) orelse return null);
}

/// The inspector of `realm`'s agent if it has one (never made here).
fn existingOfRealm(realm: Context) ?*Inspector {
    const isolate = realm_entry.agentOf(realm) orelse return null;
    return protocol_agents.existingInspectorOf(isolate);
}

/// engine.installInspectorClient.
pub fn installInspectorClient(agent: *engine.Agent, client: ?*const engine.InspectorClient) void {
    protocol_agents.setInspectorClient(agent, client);
}

/// A session of `agent`'s inspector for `group`, made from what
/// `inspectorSessionState` gave, or a new one.
fn connect(agent: *engine.Agent, group: engine.InspectorGroup, channel: engine.InspectorChannel, saved: ?[]const u8) Error!*Session {
    if (group == 0) return error.OperationFailed;
    const inspector = ofAgent(agent) orelse return error.OperationFailed;
    if (inspector.ended) return error.OperationFailed;
    const allocator = inspector.allocator;
    const session = try allocator.create(Session);
    errdefer allocator.destroy(session);
    try inspector.sessions.ensureUnusedCapacity(allocator, 1);
    const v8_group = try inspector.v8Group(group);
    var from: Breakpoints.Saved = if (saved) |bytes|
        Breakpoints.split(allocator, bytes) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.OperationFailed
    else
        .{ .state = inspector_json.session_state, .breakpoints = .{} };
    errdefer from.breakpoints.deinit(allocator);
    const natives = try from.breakpoints.natives(allocator);
    defer allocator.free(natives);
    session.* = .{ .inspector = inspector, .native = null, .channel = channel, .group = v8_group, .breakpoints = from.breakpoints };
    session.native = ffi.v8_InspectorSession_New(inspector.native, v8_group, onSend, session, from.state.ptr, from.state.len, natives.ptr, natives.len) orelse return error.OperationFailed;
    inspector.sessions.appendAssumeCapacity(session);
    return session;
}

/// engine.inspectorConnect.
pub fn inspectorConnect(agent: *engine.Agent, group: engine.InspectorGroup, channel: engine.InspectorChannel) Error!*engine.InspectorSession {
    return @ptrCast(try connect(agent, group, channel, null));
}

/// engine.inspectorConnectWithState: V8's session made from `state` (V8Inspector::
/// connect's savedState), so its agents restore themselves; the agent's own
/// near-heap-limit callback goes back on top after it, as after a dispatched
/// Debugger.enable - a restored debugger adds V8's (memory_limit.zig, GH #418).
pub fn inspectorConnectWithState(agent: *engine.Agent, group: engine.InspectorGroup, channel: engine.InspectorChannel, state: []const u8) Error!*engine.InspectorSession {
    const session = try connect(agent, group, channel, state);
    protocol_agents.raiseMemoryLimitCallback(session.inspector.isolate);
    return @ptrCast(session);
}

/// engine.inspectorSessionState: V8InspectorSession::state(), and the
/// breakpoints by URL that it leaves out.
pub fn inspectorSessionState(opaque_session: *engine.InspectorSession, allocator: std.mem.Allocator) Error![]u8 {
    const session = sessionOf(opaque_session);
    const native = session.native orelse return error.OperationFailed;
    const Sink = struct {
        allocator: std.mem.Allocator,
        breakpoints: *const Breakpoints,
        copy: ?[]u8 = null,
        failed: bool = false,
        fn take(host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(host.?));
            self.copy = self.breakpoints.join(self.allocator, bytes[0..length]) catch {
                self.failed = true;
                return;
            };
        }
    };
    var sink: Sink = .{ .allocator = allocator, .breakpoints = &session.breakpoints };
    ffi.v8_InspectorSession_State(native, Sink.take, &sink);
    if (sink.failed) return error.OutOfMemory;
    return sink.copy orelse error.OperationFailed;
}

/// engine.inspectorDisconnect.
pub fn inspectorDisconnect(opaque_session: *engine.InspectorSession) void {
    const session = sessionOf(opaque_session);
    const inspector = session.inspector;
    for (inspector.sessions.items, 0..) |item, i| {
        if (item != session) continue;
        _ = inspector.sessions.swapRemove(i);
        break;
    }
    session.free();
}

/// engine.inspectorDispatch.
pub fn inspectorDispatch(opaque_session: *engine.InspectorSession, command: []const u8) void {
    const session = sessionOf(opaque_session);
    if (command.len == 0) return;
    const native = session.native orelse return;
    const allocator = session.inspector.allocator;
    const translated = session.inspector.numbers.toV8(allocator, command) catch |err| return log.err("a command for the inspector is lost: {t}", .{err});
    defer if (translated) |text| allocator.free(text);
    const message = translated orelse command;
    // The client may go away inside its command: the debugger paused what it runs, and the pause's loop took the client's
    // detach (GitHub #890). `session` is freed then, and V8's goes when the command is over (v8_InspectorSession_Delete).
    const isolate = session.inspector.isolate;
    // Asked of every message, and few have it.
    const debugger = std.mem.indexOf(u8, message, "\"Debugger.") != null;
    const outer = protocol_agents.beginDispatch(isolate);
    if (!debugger or !changeBreakpoints(session, native, message)) ffi.v8_InspectorSession_Dispatch(native, message.ptr, message.len);
    protocol_agents.endInterruptedAbortAfterDispatch(isolate, outer);
    // [memory_limit] Debugger.enable added the inspector's near-heap-limit
    // callback (V8Debugger::enable), which V8 would call instead of the
    // agent's - pause, raise to four times the initial limit, then end the
    // process at the next: the agent's goes back on top, so a debugged agent
    // is killed as any other (memory_limit.zig; GH #418). Only for that
    // method: a message names it in its "method" member.
    if (debugger and std.mem.indexOf(u8, message, "\"Debugger.enable\"") != null) protocol_agents.raiseMemoryLimitCallback(isolate);
}

/// Pass `message` on if it changes the session's breakpoints by URL (`onSend` notes
/// what it did); false when it is another. (Such a command runs no script, so
/// the session is there when it is done.)
fn changeBreakpoints(session: *Session, native: *ffi.InspectorSession, message: []const u8) bool {
    const allocator = session.inspector.allocator;
    var command = inspector_breakpoints.Command.of(allocator, message) orelse return false;
    defer command.deinit(allocator);
    session.changing = &command;
    ffi.v8_InspectorSession_Dispatch(native, message.ptr, message.len);
    session.changing = null;
    return true;
}

/// engine.inspectorCanDispatch.
pub fn inspectorCanDispatch(method: []const u8) bool {
    if (method.len == 0) return false;
    return ffi.v8_Inspector_CanDispatch(method.ptr, method.len);
}

/// engine.inspectorContextCreated.
pub fn inspectorContextCreated(context: *const engine.InspectorContext) Error!i64 {
    if (context.group == 0) return error.OperationFailed;
    const isolate = realm_entry.agentOf(context.realm) orelse return error.OperationFailed;
    const inspector = protocol_agents.inspectorOf(isolate) orelse return error.OperationFailed;
    const id = try inspector.register(.{
        .realm = context.realm,
        .group = try inspector.v8Group(context.group),
        .name = context.name,
        .origin = context.origin,
        .aux_data = context.aux_data,
        .is_default = context.is_default,
        .known_as = context.known_as,
    });
    return id;
}

/// engine.inspectorReserveContext.
pub fn inspectorReserveContext(agent: *engine.Agent) Error!engine.InspectorContextName {
    const inspector = ofAgent(agent) orelse return error.OperationFailed;
    if (inspector.ended) return error.OperationFailed;
    return inspector.reserve();
}

/// engine.inspectorContextDestroyed.
pub fn inspectorContextDestroyed(realm: Context) void {
    const inspector = existingOfRealm(realm) orelse return;
    const registered = inspector.registeredOf(realm) orelse return;
    inspector.forget(registered);
}

/// engine.inspectorResetGroup.
pub fn inspectorResetGroup(agent: *engine.Agent, group: engine.InspectorGroup) void {
    const inspector = existingOfAgent(agent) orelse return;
    // A group the host never named has no context to clear.
    const v8_group = inspector.groups.get(group) orelse return;
    inspector.resetGroup(v8_group);
}

/// engine.inspectorContextId.
pub fn inspectorContextId(realm: Context) ?i64 {
    // With no lock where no registration stands (`mayBeRegistered`).
    if (!mayBeRegistered(realm)) return null;
    const inspector = existingOfRealm(realm) orelse return null;
    const registered = inspector.registeredOf(realm) orelse return null;
    return registered.id;
}

/// engine.inspectorRealmOfContextId.
pub fn inspectorRealmOfContextId(agent: *engine.Agent, id: i64) ?Context {
    const inspector = existingOfAgent(agent) orelse return null;
    const narrow = std.math.cast(c_int, id) orelse return null;
    const registered = inspector.registeredById(narrow) orelse return null;
    return registered.realm;
}

/// What CraneInspectorSession::Wrap hands back - the whole response, in V8's
/// binary form - or a text, copied.
const Captured = struct {
    allocator: std.mem.Allocator,
    bytes: ?[]u8 = null,
    failed: bool = false,

    fn sink(host: ?*anyopaque, utf8: [*]const u8, length: usize) callconv(.c) void {
        const self: *Captured = @ptrCast(@alignCast(host orelse return));
        self.bytes = self.allocator.dupe(u8, utf8[0..length]) catch {
            self.failed = true;
            return;
        };
    }
};

/// engine.inspectorWrap: the value as a remote object of the session, of
/// `realm`'s context and in `object_group`: its JSON, OWNED by `allocator`.
pub fn inspectorWrap(opaque_session: *engine.InspectorSession, realm: Context, value: JSValue, object_group: []const u8, allocator: std.mem.Allocator) Error![]u8 {
    const session = sessionOf(opaque_session);
    const registered = session.inspector.registeredOf(realm) orelse return error.OperationFailed;
    if (registered.group != session.group) return error.OperationFailed;
    const entered = try support.enter(realm);
    defer entered.leave();
    // A platform object as its wrapper in the realm's world (the realm is
    // entered: protocol_support.relevantWrapper reads its world).
    const held = try support.ownGlobal(entered, value);
    defer ffi.v8_Global_Dispose(held);
    const native = session.native orelse return error.OperationFailed;
    var captured: Captured = .{ .allocator = allocator };
    defer if (captured.bytes) |bytes| allocator.free(bytes);
    if (!ffi.v8_InspectorSession_Wrap(native, held, object_group.ptr, object_group.len, Captured.sink, &captured)) return error.OperationFailed;
    if (captured.failed) return error.OutOfMemory;
    var object: std.ArrayList(u8) = .empty;
    errdefer object.deinit(allocator);
    inspector_json.write(allocator, &object, captured.bytes orelse return error.OperationFailed) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return error.OperationFailed,
    };
    return object.toOwnedSlice(allocator);
}

/// engine.inspectorUnwrap.
pub fn inspectorUnwrap(opaque_session: *engine.InspectorSession, object_id: []const u8) Error!?engine.InspectorUnwrapped {
    const session = sessionOf(opaque_session);
    if (object_id.len == 0) return null;
    var key: ?*anyopaque = null;
    const native = session.native orelse return null;
    const value = ffi.v8_InspectorSession_Unwrap(native, object_id.ptr, object_id.len, &key) orelse return null;
    const realm = context_manager.getByKey(@intFromPtr(key orelse {
        ffi.v8_Global_Dispose(value);
        return null;
    })) orelse {
        ffi.v8_Global_Dispose(value);
        return null;
    };
    return .{ .value = support.owned(value), .realm = realm };
}

/// engine.inspectorUnwrapWithGroup.
pub fn inspectorUnwrapWithGroup(opaque_session: *engine.InspectorSession, object_id: []const u8, allocator: std.mem.Allocator) Error!?engine.InspectorUnwrappedWithGroup {
    const session = sessionOf(opaque_session);
    if (object_id.len == 0) return null;
    var key: ?*anyopaque = null;
    const native = session.native orelse return null;
    var captured: Captured = .{ .allocator = allocator };
    const value = ffi.v8_InspectorSession_UnwrapWithGroup(native, object_id.ptr, object_id.len, &key, Captured.sink, &captured) orelse {
        if (captured.bytes) |b| allocator.free(b);
        return null;
    };
    if (captured.failed) {
        ffi.v8_Global_Dispose(value);
        if (captured.bytes) |b| allocator.free(b);
        return error.OutOfMemory;
    }
    const realm = context_manager.getByKey(@intFromPtr(key orelse {
        ffi.v8_Global_Dispose(value);
        if (captured.bytes) |b| allocator.free(b);
        return null;
    })) orelse {
        ffi.v8_Global_Dispose(value);
        if (captured.bytes) |b| allocator.free(b);
        return null;
    };
    return .{ .value = support.owned(value), .realm = realm, .object_group = captured.bytes };
}

/// engine.inspectorFunctionLocation.
pub fn inspectorFunctionLocation(realm: Context, callback: JSValue) Error!?engine.InspectorFunctionLocation {
    const entered = try support.enter(realm);
    defer entered.leave();
    const held = try support.ownGlobal(entered, callback);
    defer ffi.v8_Global_Dispose(held);
    var script_id: i32 = 0;
    var line: i32 = 0;
    var column: i32 = 0;
    const effective = ffi.v8_Function_InspectorLocation(entered.context(), held, &script_id, &line, &column) orelse return null;
    return .{
        .effective_function = support.owned(effective),
        .script_id = script_id,
        .line_number = line,
        .column_number = column,
    };
}

/// engine.inspectorConsoleMessage: V8's own console[method](...args) in
/// `realm` (the realm kept it at its making, -Dcdp), so V8's console delegate
/// - the inspector's - reports and stores the message as Chrome's does.
pub fn inspectorConsoleMessage(realm: Context, method: []const u8, args: []const JSValue) void {
    // Nothing - not even the agent registry's locked lookup - for a realm
    // no registration stands for (see below: V8 drops its call), read from
    // the realm itself (`mayBeRegistered`; lane tpc: the lookup was most of
    // what a console call cost a Browser with no session after daa01f91a).
    if (!mayBeRegistered(realm)) return;
    const inspector = existingOfRealm(realm) orelse return;
    if (inspector.ended or method.len == 0) return;
    // Nothing for a realm the inspector does not know (no contextCreated):
    // V8's console delegate drops such a call itself - ConsoleHelper::
    // reportCall returns when the calling context's group is 0
    // (src/inspector/v8-console.cc:124 at 15.7.112.43; V8InspectorImpl::
    // contextGroupId answers 0 for a context id contextCreated never named) -
    // so a call that cannot be reported or stored costs no handles, entry or
    // call into the engine's console (lane tpc: about a microsecond per
    // console call with -Dcdp, on every Browser with no session). Every
    // registration goes through Inspector.register (the host's
    // inspectorContextCreated, the console's replContextOf), so `realms` is
    // the inspector's whole list.
    if (inspector.registeredOf(realm) == null) return;
    const entered = support.enter(realm) catch return;
    defer entered.leave();
    // Each argument as a handle of the realm - a platform object as its
    // wrapper in the realm's world (protocol_support.relevantWrapper reads
    // the entered realm's world). At most 32: the console's own bound.
    var handles: [32]*ffi.Value = undefined;
    var count: usize = 0;
    defer for (handles[0..count]) |h| ffi.v8_Global_Dispose(h);
    for (args) |value| {
        if (count == handles.len) break;
        handles[count] = support.ownGlobal(entered, value) catch continue;
        count += 1;
    }
    ffi.v8_Context_EngineConsoleCall(entered.context(), method.ptr, method.len, &handles, count);
}

/// engine.inspectorExceptionThrown.
pub fn inspectorExceptionThrown(realm: Context, exception: JSValue, details: *const engine.InspectorExceptionDetails) u32 {
    // Nothing for a realm no registration stands for, read with no lock
    // (`mayBeRegistered`): V8 drops the report itself - V8InspectorImpl::
    // exceptionThrown returns 0 for context group 0 (v8-inspector-impl.cc:379
    // at 15.7.112.43) - and every reported exception of a Browser with no
    // session paid the agent registry's locked lookup for it.
    if (!mayBeRegistered(realm)) return 0;
    const inspector = existingOfRealm(realm) orelse return 0;
    if (inspector.ended) return 0;
    if (inspector.registeredOf(realm) == null) return 0;
    const entered = support.enter(realm) catch return 0;
    defer entered.leave();
    const held = support.ownGlobal(entered, exception) catch null;
    defer if (held) |h| ffi.v8_Global_Dispose(h);
    const stack: ?*const ffi.InspectorStack = if (details.stack) |captured| CapturedStack.of(captured).native else null;
    const detailed = details.detailed_message orelse details.message;
    // An `engine.ErrorInfo` of this adapter's is of V8's record (protocol_scripts.protocolErrorInfo).
    const thrown: ?*const ffi.V8ErrorInfo = if (details.thrown_at) |site| @ptrCast(@alignCast(site)) else null;
    return ffi.v8_Inspector_ExceptionThrown(inspector.native, entered.context(), held, details.message.ptr, details.message.len, detailed.ptr, detailed.len, details.url.ptr, details.url.len, details.page_url.ptr, details.page_url.len, details.line, details.column, stack, thrown);
}

/// What engine.inspectorKeepException hands out.
const KeptException = struct {
    realm: Context,
    /// Its own Global of the thrown value; null for none.
    value: ?*ffi.Value,
    /// The script that threw and the stack there, alone.
    thrown: ?*ffi.V8ErrorInfo,
    /// Its texts are in `texts`.
    details: engine.InspectorExceptionDetails,
    texts: []u8,
};

/// engine.inspectorKeepException.
pub fn inspectorKeepException(realm: Context, exception: JSValue, details: *const engine.InspectorExceptionDetails) ?*engine.InspectorException {
    if (!mayBeRegistered(realm)) return null;
    const isolate = realm_entry.agentOf(realm) orelse return null;
    const inspector = existingOfRealm(realm) orelse return null;
    if (inspector.ended or inspector.registeredOf(realm) == null) return null;
    // A stack that was captured is the caller's; nobody who keeps an exception has one.
    invariant.assert(details.stack == null, @src());
    const entered = support.enter(realm) catch return null;
    defer entered.leave();
    const allocator = realm.allocator;
    const detailed = details.detailed_message orelse details.message;
    const texts = std.mem.concat(allocator, u8, &.{ details.message, detailed, details.url, details.page_url }) catch return null;
    const kept = allocator.create(KeptException) catch {
        allocator.free(texts);
        return null;
    };
    const site: ?*const ffi.V8ErrorInfo = if (details.thrown_at) |site| @ptrCast(@alignCast(site)) else null;
    kept.* = .{
        .realm = realm,
        .value = support.ownGlobal(entered, exception) catch null,
        .thrown = if (site) |its| ffi.v8_ErrorInfo_KeepSite(isolate, its) else null,
        .details = details.*,
        .texts = texts,
    };
    var at: usize = 0;
    inline for (.{ "message", "detailed_message", "url", "page_url" }, .{ details.message, detailed, details.url, details.page_url }) |name, text| {
        @field(kept.details, name) = texts[at..][0..text.len];
        at += text.len;
    }
    kept.details.thrown_at = if (kept.thrown) |its| @ptrCast(its) else null;
    return @ptrCast(kept);
}

/// engine.inspectorTellException.
pub fn inspectorTellException(exception: *const engine.InspectorException) u32 {
    const kept: *const KeptException = @ptrCast(@alignCast(exception));
    return inspectorExceptionThrown(kept.realm, if (kept.value) |value| .{ .handle = .{ .ptr = value } } else .undefined, &kept.details);
}

/// engine.inspectorReleaseException.
pub fn inspectorReleaseException(exception: *engine.InspectorException) void {
    const kept: *KeptException = @ptrCast(@alignCast(exception));
    const allocator = kept.realm.allocator;
    if (kept.value) |value| ffi.v8_Global_Dispose(value);
    ffi.v8_FreeErrorInfo(kept.thrown);
    allocator.free(kept.texts);
    allocator.destroy(kept);
}

/// What engine.inspectorCaptureStack hands out: V8's stack (C++, freed by
/// v8_InspectorStack_Delete) in a record of the realm's allocator, so a
/// capture its holder never releases is the allocator's leak - the Browser's
/// leak-checking allocator in a test names it.
const CapturedStack = struct {
    allocator: std.mem.Allocator,
    native: *ffi.InspectorStack,

    fn of(stack: *const engine.InspectorStack) *const CapturedStack {
        return @ptrCast(@alignCast(stack));
    }
};

/// engine.inspectorCaptureStack: the running script's stack, as V8's
/// inspector captures one (V8Inspector::captureStackTrace) - for a report
/// made after the call returned, as Blink's V8Initializer::
/// PromiseRejectHandler captures its SourceLocation.
pub fn inspectorCaptureStack(realm: Context) ?*engine.InspectorStack {
    // Nothing for a realm the inspector does not know (no contextCreated):
    // V8 captures nothing for it - V8Debugger::captureStackTrace returns
    // nullptr when the current context's group is 0 (src/inspector/
    // v8-debugger.cc:1431 at 15.7.112.43; V8InspectorImpl::contextGroupId
    // answers 0 for a context id contextCreated never named) - and the
    // report the stack was for is dropped too (V8InspectorImpl::
    // exceptionThrown returns 0 for group 0, v8-inspector-impl.cc:379). The
    // realm is the current one (protocol_agents.onPromiseReject), the
    // context V8 asks about, and every registration goes through
    // Inspector.register. Blink's V8Initializer::PromiseRejectHandler
    // captures at every rejection because every Blink context is in a group
    // (MainThreadDebugger::ContextCreated); a Browser with no session
    // registers none. Read first from the realm itself, with no lock
    // (WrapperCache.inspector_registrations): finding the agent's inspector
    // is the agent registry's locked lookup (protocol_agents.recordOf,
    // about 127 ns), which every unhandled rejection paid for nothing (lane
    // tpc cost pairs: promises.unhandled 1.049x time before the guard, 1.039x
    // with the guard behind that lookup).
    if (!mayBeRegistered(realm)) return null;
    const inspector = existingOfRealm(realm) orelse return null;
    if (inspector.ended) return null;
    if (inspector.registeredOf(realm) == null) return null;
    inspector.capture_asks += 1;
    const native = ffi.v8_Inspector_CaptureStack(inspector.native) orelse return null;
    const captured = realm.allocator.create(CapturedStack) catch {
        ffi.v8_InspectorStack_Delete(native);
        return null;
    };
    captured.* = .{ .allocator = realm.allocator, .native = native };
    return @ptrCast(captured);
}

/// engine.inspectorReleaseStack.
pub fn inspectorReleaseStack(stack: *engine.InspectorStack) void {
    const captured: *CapturedStack = @ptrCast(@alignCast(stack));
    ffi.v8_InspectorStack_Delete(captured.native);
    captured.allocator.destroy(captured);
}

/// engine.inspectorExceptionRevoked.
pub fn inspectorExceptionRevoked(realm: Context, exception_id: u32, message: []const u8) void {
    if (exception_id == 0) return;
    const inspector = existingOfRealm(realm) orelse return;
    if (inspector.ended) return;
    const entered = support.enter(realm) catch return;
    defer entered.leave();
    ffi.v8_Inspector_ExceptionRevoked(inspector.native, entered.context(), exception_id, message.ptr, message.len);
}

/// engine.inspectorStackTrace.
pub fn inspectorStackTrace(agent: *engine.Agent, max_frames: u32, allocator: std.mem.Allocator) Error!?[]u8 {
    const inspector = existingOfAgent(agent) orelse return null;
    if (inspector.ended) return null;
    var captured: Captured = .{ .allocator = allocator };
    if (!ffi.v8_Inspector_StackTrace(inspector.native, max_frames, Captured.sink, &captured)) {
        if (captured.bytes) |bytes| allocator.free(bytes);
        return null;
    }
    if (captured.failed) return error.OutOfMemory;
    return captured.bytes;
}

// ============================================================================
// The console's REPL (protocol_repl.zig)
// ============================================================================

/// V8's context id and the group the console evaluates `realm` in: the host's
/// registration when the realm has one, else the console's own group's,
/// made now (named "crane-console", as before the fold).
pub fn replContextOf(inspector: *Inspector, realm: Context) Error!struct { id: c_int, group: c_int } {
    if (inspector.registeredOf(realm) == null) _ = try inspector.register(.{ .realm = realm, .group = repl_group, .name = "crane-console" });
    const registered = inspector.registeredOf(realm) orelse return error.OperationFailed;
    return .{ .id = registered.native, .group = registered.group };
}
