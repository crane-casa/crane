//! Whose page or worker has a file open (storage.files.store.Holder), for the back/forward cache (HTML "back/forward cache"). A page is kept with
//! what it has open: a stream, or a handle of one of its workers. Should a page that is shown want such a file, the one that is kept is given
//! up, as for a Web Lock (html.web_locks) and a database (dom.indexeddb), for else a site whose every page opens its database finds it taken by
//! the page that it has just left.
//!
//! The whole page goes, and is loaded anew when the person goes back to it; it never comes back with a handle that is closed. Chrome 160 does so.
//! Firefox 162 and Safari 27.3 keep the page with its handle, and refuse the page that is shown (a NoModificationAllowedError; of Safari an
//! InvalidStateError) for as long as the other is kept: asked on January 1, 2027. The standard says nothing of it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const store = @import("storage").files.store;

const Keeper = struct {
    allocator: Allocator,
    /// BORROWED: it is there as long as one of its realms has a file open.
    scope: *runtime.BrowserScope,
    /// A reference: the realm's own.
    sink: *runtime.TaskSink,
    /// Compared only.
    window: *const anyopaque,
    worker: ?Worker,

    /// A reference, and the Browser's.
    const Worker = struct { link: *html.WorkerLink, registry: *html.WorkerRegistry };

    fn contend(context: *anyopaque, _: store.Id) store.Contention {
        const self: *Keeper = @ptrCast(@alignCast(context));
        if (self.worker) |worker| return if (html.worker_host.evictOwnerPages(worker.registry, self.scope, worker.link, reason)) .breaks else .stays;
        const realms = [_]*const anyopaque{self.window};
        if (!dom.bfcache.doomRealms(self.scope, &realms, reason)) return .stays;
        dom.bfcache.queueRealmEvictions(self.scope, self.sink, &realms, reason);
        return .breaks;
    }

    /// HTML's list has none for it, and a page is not told more.
    const reason: dom.bfcache.Reason = .masked;

    fn deinit(context: *anyopaque) void {
        const self: *Keeper = @ptrCast(@alignCast(context));
        if (self.worker) |worker| worker.link.release();
        self.sink.release();
        self.allocator.destroy(self);
    }
};

/// Of what `realm` is about to open. OWNED, in `allocator`, which is thread-safe. Null: it has no event loop, and is never kept.
pub fn of(realm: runtime.Context, allocator: Allocator) Allocator.Error!?store.Holder {
    const sink = realm.task_sink orelse return null;
    const scope = realm.browserScope() orelse return null;
    const worker: ?Keeper.Worker = if (realm.isWindow()) null else .{
        .registry = html.WorkerRegistry.existingOf(realm) orelse return null,
        .link = html.worker_host.linkOfScope(realm) orelse return null,
    };
    errdefer if (worker) |its| its.link.release();
    const self = try allocator.create(Keeper);
    self.* = .{ .allocator = allocator, .scope = scope, .sink = sink.retain(), .window = realm, .worker = worker };
    return .{ .context = self, .contend = Keeper.contend, .deinit = Keeper.deinit };
}
