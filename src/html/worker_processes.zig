//! The processes of shared and service workers (GitHub #691, docs/research/a-process-for-each-page.md). Where each page has a process of its own, the
//! workers of a site that several pages may have are in one more, which has no page: a `Home`. This is the browser's list of them for one browser
//! context, and of the processes that ask them for something.
//!
//! A home is made when it is first asked for, and ends when it says that nothing runs in it any more and nothing is on its way there. One that ends by
//! itself takes its workers with it, and no page; whoever waited for one of them hears that it could not start, and the next that is asked for is in a
//! new one. But a process that ends before it has said a word was told of none of them, and another one is started in its place, once (the
//! remote end's `Server.beginsAgain`).
//!
//! In all three browsers such a worker is in a content process of its site: Chrome's and Safari's takes one that has a page of the site where there is one
//! (content/browser/worker_host/shared_worker_service_impl.cc; Source/WebKit/UIProcess/WebProcessPool.cpp establishRemoteWorkerContextConnectionToNetworkProcess),
//! and so does Firefox's (dom/workers/remoteworkers/RemoteWorkerManager.cpp). One of its own costs a little memory for each site that has such a
//! worker, and gives it back with the last of them; a page of the site that ends takes no other page's worker with it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const SharedWorkerRelay = @import("shared_workers_away.zig").SharedWorkerRelay;

pub const WorkerProcesses = struct {
    /// (runtime.BrowserScope.ScopeOwner.)
    pub const scope_owner = .profile;

    /// Thread-safe.
    allocator: Allocator,
    /// Protects what follows, and every home. Taken before a link's of ports and a channel's; nothing is waited for under it.
    mutex: std.Io.Mutex = .init,
    homes: std.AutoArrayHashMapUnmanaged(u64, *Home) = .empty,
    /// The browser's ends of all the context's processes, by their numbers.
    ends: std.AutoArrayHashMapUnmanaged(u64, *SharedWorkerRelay) = .empty,
    last_number: u64 = 0,
    maker: ?Maker = null,
    /// Who has workers in the same homes: a site's service workers are their
    /// Manager's, which this module does not know (service_worker/away_host.zig).
    others: ?Others = null,

    /// Both are called with the lock held.
    pub const Others = struct {
        context: *anyopaque,
        /// `home`'s process is there.
        began: *const fn (context: *anyopaque, home: *Home) void,
        /// `home` goes, and all that ran in it.
        ended: *const fn (context: *anyopaque, home: *Home) void,
    };

    /// Who starts processes: the remote end's server.
    pub const Maker = struct {
        context: *anyopaque,
        /// Start a process for `home`: `WorkerProcesses.began` is to be called for it once it has said something, or `failed`. Any thread; returns at once.
        start: *const fn (context: *anyopaque, processes: *WorkerProcesses, home: u64) void,
        /// Nothing runs in `home`'s any more: it can end.
        end: *const fn (context: *anyopaque, processes: *WorkerProcesses, home: u64) void,
    };

    pub const Home = struct {
        number: u64,
        /// OWNED.
        site: []u8,
        /// The browser's end of its process; null: that is starting, and has said nothing yet.
        relay: ?*SharedWorkerRelay = null,
        /// What it is told once it has, oldest first.
        waiting: std.ArrayListUnmanaged(SharedWorkerRelay.Waiting) = .empty,
        /// Who has asked it for a worker, and has no answer.
        unanswered: std.ArrayListUnmanaged(Asked) = .empty,
        /// How often it was asked, and whether it has said since that no shared worker is in it.
        asked: u64 = 0,
        has_shared: bool = false,
        /// How many service workers run in it, or are on their way there.
        service_workers: u32 = 0,

        pub const Asked = struct { client: u64, number: u64 };

        fn destroy(self: *Home, allocator: Allocator) void {
            for (self.waiting.items) |its| its.free(allocator);
            self.waiting.deinit(allocator);
            self.unanswered.deinit(allocator);
            allocator.free(self.site);
            allocator.destroy(self);
        }
    };

    pub fn init(allocator: Allocator) WorkerProcesses {
        return .{ .allocator = allocator };
    }

    /// Every process of the context has gone.
    pub fn deinit(self: *WorkerProcesses) void {
        invariant.assert(self.ends.count() == 0, @src());
        for (self.homes.values()) |home| home.destroy(self.allocator);
        self.homes.deinit(self.allocator);
        self.ends.deinit(self.allocator);
    }

    pub fn lock(self: *WorkerProcesses) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    pub fn unlock(self: *WorkerProcesses) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// Who starts them from here on; null: nobody does, and what is asked for fails.
    pub fn setMaker(self: *WorkerProcesses, maker: ?Maker) void {
        self.lock();
        defer self.unlock();
        self.maker = maker;
    }

    /// `context` (`Maker`) goes, and this list may outlive it: whoever is about to ask it has done so once this returns, and nobody asks it again.
    pub fn forgetMaker(self: *WorkerProcesses, context: *const anyopaque) void {
        self.lock();
        defer self.unlock();
        if (self.maker) |maker| if (maker.context == context) {
            self.maker = null;
        };
    }

    pub fn newNumber(self: *WorkerProcesses) u64 {
        self.last_number += 1;
        return self.last_number;
    }

    /// The lock held: the home of `site`'s workers, asked for now where there is none. Null: nobody makes one.
    pub fn homeOf(self: *WorkerProcesses, site: []const u8) Allocator.Error!?*Home {
        for (self.homes.values()) |home| if (std.mem.eql(u8, home.site, site)) return home;
        const maker = self.maker orelse return null;
        try self.homes.ensureUnusedCapacity(self.allocator, 1);
        const home = try self.allocator.create(Home);
        errdefer self.allocator.destroy(home);
        home.* = .{ .number = self.newNumber(), .site = try self.allocator.dupe(u8, site) };
        self.homes.putAssumeCapacityNoClobber(home.number, home);
        maker.start(maker.context, self, home.number);
        return home;
    }

    /// `relay` is the browser's end of the process that was started for `number`, and that has said its first word. False: nobody asks for it any more.
    pub fn began(self: *WorkerProcesses, number: u64, relay: *SharedWorkerRelay) bool {
        self.lock();
        defer self.unlock();
        const home = self.homes.get(number) orelse return false;
        relay.beHome(home);
        if (self.others) |others| others.began(others.context, home);
        return true;
    }

    /// No process could be started for `number`, or none said a word. (Nothing where its process had, and it has ended with that.)
    pub fn failed(self: *WorkerProcesses, number: u64) void {
        self.lock();
        defer self.unlock();
        if (self.homes.get(number)) |home| self.homeEnded(home);
    }

    /// The lock held: nothing is in `home` any more, however that is.
    pub fn homeEnded(self: *WorkerProcesses, home: *Home) void {
        _ = self.homes.swapRemove(home.number);
        if (home.relay) |relay| relay.home = null;
        if (self.others) |others| others.ended(others.context, home);
        for (home.unanswered.items) |asked| if (self.ends.get(asked.client)) |page| page.couldNotStart(asked.number);
        home.destroy(self.allocator);
    }

    /// The lock held: `home` says that no shared worker runs in it, and that it was asked for one `asked` times.
    pub fn homeIsIdle(self: *WorkerProcesses, home: *Home, asked: u64) void {
        // Something is on its way there: it will say so again.
        if (home.asked != asked) return;
        home.has_shared = false;
        self.endIfIdle(home);
    }

    /// The lock held: `home` ends if nothing runs in it.
    pub fn endIfIdle(self: *WorkerProcesses, home: *Home) void {
        if (home.has_shared or home.service_workers != 0) return;
        const number = home.number;
        self.homeEnded(home);
        if (self.maker) |maker| maker.end(maker.context, self, number);
    }
};
