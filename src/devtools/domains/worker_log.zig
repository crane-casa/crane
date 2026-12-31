//! The Log domain on worker sessions (GitHub #1381): what the browser says of a worker - a request that a rule refused, a script that a policy kept
//! out - on the worker's own sessions, and of a dedicated worker in its page's log too, with the source "worker".
//!
//! Blink's: a worker has a log and a storage of its messages of its own, which its sessions read (InspectorLogAgent in the worker's
//! WorkerInspectorController), and what is said there goes on to the page (DedicatedWorkerObjectProxy::ReportConsoleMessage). Asked of Chrome
//! 160.0.8195.19 with 15 things that a worker can do (wpt-results/lanes/cmds1/t65-client/evidence/wlog.py): the page's entry has the worker's address and
//! its id where the message has a place in a script, and else the page's address alone; a shared worker's is on no page.
//!
//! Two things are not as there. The page's log has nothing of what the worker's script logs or throws: Runtime tells that on the worker's session, and
//! Playwright, Puppeteer and Crane's MCP server leave a worker's entries out of a page's log. And a worker in a worker has its own log alone.
//!
//! On the worker's thread, but for `PageEntry.run`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const fetch = @import("fetch");
const runtime = @import("runtime");
const json_rpc = @import("../json_rpc.zig");
const protocol = @import("../protocol/root.zig");
const L = protocol.Log;
const log_domain = @import("log.zig");
const fetch_observer = @import("../fetch_observer.zig");
const Refused = @import("../refusals.zig").Told.Said;
const WorkerRelay = @import("../worker_relay.zig").WorkerRelay;
const WorkerSession = @import("../worker_session.zig").WorkerSession;

/// Of a session.
pub const State = struct { enabled: bool = false };

/// Of a worker, in its relay.
pub const Worker = struct {
    /// What was said, for a Log.enable that comes later.
    storage: log_domain.Storage = .{},
    listener: dom.console_messages.Listener = undefined,
    /// Whose console `listener` hears.
    realm: ?runtime.Context = null,

    /// The one worker of its storage.
    const own = 0;
};

pub fn enable(session: *WorkerSession, _: L.enable.Params) !L.enable.Result {
    if (session.log.enabled) return .{};
    session.log.enabled = true;
    log_domain.replayTo(session, &session.relay.log.storage, Worker.own);
    return .{};
}

pub fn disable(session: *WorkerSession, _: L.disable.Params) !L.disable.Result {
    session.log = .{};
    return .{};
}

pub fn clear(session: *WorkerSession, _: L.clear.Params) !L.clear.Result {
    session.relay.log.storage.clearTab(session.relay.allocator, Worker.own);
    return .{};
}

/// The worker has its realm: what is said in its console is heard from now on.
pub fn realmMade(relay: *WorkerRelay, realm: runtime.Context) void {
    relay.log.listener = .{ .context = relay, .hears = hears, .violated = violated };
    relay.log.realm = realm;
    dom.console_messages.listenIn(realm, &relay.log.listener);
}

/// The worker ends, its realm still there.
pub fn workerEnded(relay: *WorkerRelay) void {
    if (relay.log.realm) |realm| dom.console_messages.listenIn(realm, null);
    relay.log.realm = null;
    relay.log.storage.deinit(relay.allocator);
}

fn hears(context: *anyopaque, global: *runtime.Instance, message: *const dom.console_messages.Message) void {
    const relay: *WorkerRelay = @ptrCast(@alignCast(context));
    var arena_state: std.heap.ArenaAllocator = .init(relay.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // As in a page's log: all of the stack while somebody hears it, and for one that comes later the place alone.
    const stack = if (global.ctx.agent) |agent| log_domain.stackOf(agent, arena, if (heardNow(relay)) 200 else 1) else null;
    tell(relay, arena, log_domain.entryOf(arena, message, stack));
}

/// (The Audits domain, whose issues these would be, is a page's.)
fn violated(_: *anyopaque, _: *runtime.Instance, _: *const dom.console_messages.Violation, _: dom.console_messages.Place) void {}

/// A request of the worker's was refused by a rule of the web's (refusals.zig).
pub fn refused(relay: *WorkerRelay, arena: Allocator, said: Refused) void {
    tell(relay, arena, log_domain.refusalOf(said, ""));
}

fn heardNow(relay: *const WorkerRelay) bool {
    return for (relay.sessions.items) |session| {
        if (session.log.enabled) break true;
    } else false;
}

/// `entry` is kept, goes to the worker's sessions, and of a dedicated worker to its page.
fn tell(relay: *WorkerRelay, arena: Allocator, entry: L.LogEntry) void {
    // Nothing is kept once `workerEnded` gave the storage back.
    if (relay.log.realm == null) return;
    relay.log.storage.add(relay.allocator, Worker.own, entry) catch {};
    for (relay.sessions.items) |session| if (session.log.enabled) session.emit(L.entryAdded, .{ .entry = entry });
    if (relay.kind != .dedicated or relay.parent != 0) return;
    var pages = entry;
    pages.source = .worker;
    pages.category = null;
    // One without a place has the page's address (`PageEntry.run`).
    if (entry.url != null) if (relay.target_id) |id| {
        pages.workerId = arena.dupe(u8, &id.text) catch null;
    };
    PageEntry.post(relay, pages);
}

/// An entry on its way to the page's log, as the worker's Network events go (worker_fetch_observer.zig `PageExtraInfo`): from the worker's thread to its
/// owner's loop, with nothing in it but what it owns. Dropped where the page has ended or nobody serves it any more.
const PageEntry = struct {
    allocator: Allocator,
    /// Browser memory, alive while the Browser's loop runs.
    network: *fetch.network.NetworkContext,
    tab: u64,
    frame: u64,
    /// The event's params, as they are sent. OWNED.
    params: []u8,

    fn post(relay: *WorkerRelay, entry: L.LogEntry) void {
        const allocator = relay.allocator;
        const network = relay.owner_network orelse return;
        const link = relay.link orelse return;
        const params = json_rpc.encodeParams(allocator, L.entryAdded, .{ .entry = entry }) catch return;
        const self = allocator.create(PageEntry) catch return allocator.free(params);
        self.* = .{ .allocator = allocator, .network = network, .tab = relay.tab, .frame = relay.frame, .params = params };
        _ = (relay.report_sink orelse link.owner_sink).post(.{ .run = run, .drop = drop, .data = self, .source = .internal });
    }

    /// The page's thread.
    fn run(data: ?*anyopaque) void {
        const self: *PageEntry = @ptrCast(@alignCast(data.?));
        defer drop(data);
        const observer = @import("browser").FetchDispatch.listenerHere(self.network) orelse return;
        const side = fetch_observer.sideOf(observer.context) orelse return;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var entry = (std.json.parseFromSliceLeaky(L.entryAdded.Params, arena, self.params, .{}) catch return).entry;
        if (entry.url == null) {
            const page = fetch_observer.pageUrlOf(arena, side, self.frame);
            if (page.len > 0) entry.url = page;
        }
        log_domain.emitToTab(side, self.tab, entry);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *PageEntry = @ptrCast(@alignCast(data.?));
        self.allocator.free(self.params);
        self.allocator.destroy(self);
    }
};
