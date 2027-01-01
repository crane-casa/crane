//! A client's downloads, on the devtools thread (GitHub #707): Browser.setDownloadBehavior
//! and Browser.cancelDownload, and the events Browser.downloadWillBegin and
//! Browser.downloadProgress. Playwright gives each context a folder as it makes it, names the
//! files by their ids, and waits for the events (`page.on('download')`;
//! packages/playwright-core/src/server/chromium/crBrowser.ts); Puppeteer sends what its
//! `downloadBehavior` says.
//!
//! Chrome's BrowserHandler and DevToolsDownloadManagerDelegate (content/browser/devtools/
//! protocol/browser_handler.cc, devtools_download_manager_delegate.cc, Chrome
//! 160.0.8195.19; BSD-3, reproduced, not copied): the checks, their order and their words,
//! asked of it (wpt-results/lanes/cmds1/evidence/downloads/). As there, a session that asks
//! for the events hears of every context's, and what a session has said ends with it.
//!
//! The behavior is in the context's store (html.downloads.Store), which every renderer of it
//! asks as a download begins.
//!
//! Browser._craneSaveDownloads is Crane's own, for its MCP server, whose pages save into a
//! folder of the browser's while no client says anything of their context: nobody there
//! knows beforehand that a page will download. Local only, as Crane._craneDumpDocument is
//! (crane_content.zig): another client hears that there is no such method. Params:
//! `browserContextId`, `downloadPath` (absent: a new folder in the temporary directory),
//! `maxFiles` and `maxBytes`. The session hears the events of downloads from then on, and
//! that one was refused for a limit (`_craneLimit`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const html = @import("html");
const ipc = @import("ipc");
const protocol = @import("../protocol/root.zig");
const dispatch = @import("../dispatch.zig");
const params_reader = @import("../params.zig");
const json_rpc = @import("../json_rpc.zig");
const ids = @import("../ids.zig");
const targets = @import("../targets.zig");
const host_bridge = @import("../host_bridge.zig");
const browser_side = @import("../browser_side.zig");
const Server = @import("../server.zig").Server;
const Session = targets.Session;
const Store = html.downloads.Store;
const Told = html.navigation.download_events.Change;
const B = protocol.Browser;

/// How many downloads that have ended the server still knows, for a client that cancels one
/// that has just ended.
const most_ended = 1000;

/// A download that the server has heard of.
const Known = struct {
    guid: [36]u8,
    /// The context that it is of.
    group: ids.Token,
    /// The renderer that it is on its way in; null once it has ended, and for one that is `carried`.
    context: ?*targets.Context,
    /// It is on its way without one: the context's store has it (html.downloads.Carrier; GitHub #2560).
    carried: bool = false,
    /// A hyperlink's request is out, and no client has heard of it: what came first, for its page may be gone when its response comes (GitHub #2196).
    is_asked: bool = false,
    /// A client has canceled it.
    is_canceled: bool = false,
    /// The page, and the navigable in it, that it is of.
    page: ids.Token,
    frame: ids.Token,
    total: u64,
};

/// The server's: every download that is on its way, and the last that have ended.
pub const State = struct {
    known: std.ArrayListUnmanaged(Known) = .empty,

    pub fn deinit(self: *State, allocator: Allocator) void {
        self.known.deinit(allocator);
    }

    fn find(self: *State, guid: []const u8) ?*Known {
        for (self.known.items) |*one| if (std.mem.eql(u8, &one.guid, guid)) return one;
        return null;
    }

    fn forget(self: *State, one: *const Known) void {
        _ = self.known.orderedRemove(one - self.known.items.ptr);
    }
};

/// What a Browser's thread tells of a download, for this one. OWNED by the event that
/// brings it.
pub const Change = struct {
    arena: std.heap.ArenaAllocator,
    told: Told,

    pub fn copy(allocator: Allocator, told: *const Told) Allocator.Error!*Change {
        const self = try allocator.create(Change);
        errdefer allocator.destroy(self);
        self.* = .{ .arena = .init(allocator), .told = told.* };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        self.told.guid = try arena.dupe(u8, told.guid);
        self.told.url = try arena.dupe(u8, told.url);
        self.told.suggested_filename = try arena.dupe(u8, told.suggested_filename);
        if (told.path) |path| self.told.path = try arena.dupe(u8, path);
        return self;
    }

    pub fn destroy(self: *Change) void {
        const allocator = self.arena.child_allocator;
        self.arena.deinit();
        allocator.destroy(self);
    }
};

/// A download of renderer `context` was asked for, began, went on or ended.
pub fn changed(server: *Server, context: *targets.Context, change: *const Change) void {
    const told = &change.told;
    const state = &server.downloads;
    const known = state.find(told.guid);
    // What a page says of one that is its no more, or never was, is not heard.
    if (known) |one| if (one.context != context) return;
    switch (told.state) {
        .asked => if (known == null) add(server, context, told),
        .given_up => if (known) |one| if (one.is_asked) {
            state.forget(one);
            server.retireIfUnused(context);
        },
        .begins => {
            if (known == null) add(server, context, told) else if (!known.?.is_asked) return;
            const one = state.find(told.guid) orelse return;
            one.is_asked = false;
            one.total = told.total;
            for (server.sessions.items) |session| if (session.download_events) session.emit(B.downloadWillBegin, .{
                .frameId = one.frame.slice(),
                .guid = told.guid,
                .url = told.url,
                .suggestedFilename = told.suggested_filename,
            });
        },
        .in_progress, .completed, .canceled => {
            const one = known orelse return;
            if (one.is_asked) return;
            wentOn(server, one, told);
            if (told.state == .in_progress) return;
            // A renderer with no tab was kept for this.
            server.retireIfUnused(context);
        },
    }
}

fn add(server: *Server, context: *targets.Context, told: *const Told) void {
    const state = &server.downloads;
    if (state.known.items.len >= most_ended) for (state.known.items) |*one| if (one.context == null and !one.carried) {
        state.forget(one);
        break;
    };
    const page = server.pageTargetOf(context, told.tab);
    state.known.append(server.allocator, .{
        .guid = told.guid[0..36].*,
        .group = context.group().id,
        .context = context,
        .is_asked = told.state == .asked,
        .page = if (page) |target| target.id else ids.frameId(context.side.token, 0),
        .frame = ids.frameId(context.side.token, if (server.isIts(context, told.tab, told.navigable)) told.navigable else 0),
        .total = told.total,
    }) catch {};
}

/// `known` has gone on, or has ended.
fn wentOn(server: *Server, known: *Known, told: *const Told) void {
    progress(server, if (told.refused) |limit| @tagName(limit) else null, .{
        .guid = told.guid,
        .totalBytes = @floatFromInt(told.total),
        .receivedBytes = @floatFromInt(told.received),
        .state = progressOf(told.state),
        .filePath = told.path,
    });
    if (told.state == .in_progress) return;
    known.context = null;
    known.carried = false;
}

/// `state` of one that has begun, as both domains say it.
pub fn progressOf(state: Told.State) @FieldType(B.downloadProgress.Params, "state") {
    return switch (state) {
        .asked, .given_up, .begins, .in_progress => .inProgress,
        .completed => .completed,
        .canceled => .canceled,
    };
}

fn progress(server: *Server, limit: ?[]const u8, params: B.downloadProgress.Params) void {
    for (server.sessions.items) |session| {
        if (!session.download_events) continue;
        if (limit != null and session.link.is_local) session.emit(LocalProgress, .{ .guid = params.guid, .totalBytes = params.totalBytes, .receivedBytes = params.receivedBytes, .state = params.state, ._craneLimit = limit }) else session.emit(B.downloadProgress, params);
    }
}

/// Browser.downloadProgress as the MCP server hears that a limit was reached.
const LocalProgress = struct {
    pub const method = B.downloadProgress.method;
    pub const Params = struct {
        guid: []const u8,
        totalBytes: f64,
        receivedBytes: f64,
        state: @FieldType(B.downloadProgress.Params, "state"),
        _craneLimit: ?[]const u8,
    };
};

/// Whether a download is on its way in renderer `context`, or was asked for there, which goes on when the tab that
/// asked for it has closed.
pub fn busy(server: *const Server, context: *const targets.Context) bool {
    for (server.downloads.known.items) |one| if (one.context == context) return true;
    return false;
}

/// What `from`'s page has begun to download is `to`'s from here on, with its process (Server.leaveUnseen).
pub fn moved(server: *Server, from: *const targets.Context, to: *targets.Context) void {
    for (server.downloads.known.items) |*one| if (one.context == from) {
        one.context = to;
    };
}

/// Renderer `context` has gone, and its downloads with it, but for what it does not need any more (`Carried`).
pub fn rendererGone(server: *Server, context: *const targets.Context) void {
    for (server.downloads.known.items) |*one| if (one.context == context) {
        one.context = null;
        if (!one.is_asked) progress(server, null, .{ .guid = &one.guid, .totalBytes = @floatFromInt(one.total), .receivedBytes = 0, .state = .canceled });
    };
}

/// BrowserHandler::FindBrowserContext.
fn contextOf(session: *Session, id: ?[]const u8) error{ Protocol, OutOfMemory }!*targets.Context {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    return server.findContext(id) orelse session.failWithCode(.invalid_params, try std.fmt.allocPrint(session.arena.?, "Failed to find browser context for id {s}", .{id orelse ""}));
}

pub fn setDownloadBehavior(session: *Session, params: B.setDownloadBehavior.Params, reply: dispatch.Reply(B.setDownloadBehavior)) !void {
    const context = try contextOf(session, params.browserContextId);
    const behavior: ?Store.Behavior = switch (params.behavior) {
        .default => null,
        .deny => .deny,
        .allow => .allow,
        .allowAndName => .allow_and_name,
    };
    const saves = behavior == .allow or behavior == .allow_and_name;
    if (saves and params.downloadPath == null) return session.failWithCode(.invalid_params, "downloadPath not provided");
    session.download_events = params.eventsEnabled orelse false;
    const folder = if (saves) params.downloadPath.? else "";
    try say(session, context, .{ .folder = folder, .by = session.id.text, .what = .{ .ask = behavior } }, .{ .link = reply.link, .id = reply.id });
}

/// Page.setDownloadBehavior on the session of a page that is a process of its own (GitHub #691):
/// Browser.setDownloadBehavior for its context (domains/page.zig has it for a page of this one).
pub const DevtoolsThread = struct {
    const P = protocol.Page;

    pub fn setDownloadBehavior(session: *Session, params: P.setDownloadBehavior.Params) !P.setDownloadBehavior.Result {
        const saves = params.behavior == .allow;
        if (saves and params.downloadPath == null) return session.failWithCode(.invalid_params, "downloadPath not provided");
        const target = session.target orelse return session.fail("Target is closing");
        try say(session, target.context.group(), .{ .folder = if (saves) params.downloadPath.? else "", .by = session.id.text, .what = .{ .ask = switch (params.behavior) {
            .default => null,
            .deny => .deny,
            .allow => .allow,
        } } }, null);
        return .{};
    }
};

const save_downloads = "Browser._craneSaveDownloads";

/// dispatch.zig's raw entry of the Browser domain, for Browser._craneSaveDownloads.
pub fn dispatchRaw(session: *Session, arena: Allocator, command: *const json_rpc.Command) bool {
    if (!std.mem.eql(u8, command.method, save_downloads) or !session.link.is_local) return false;
    saveDownloads(session, arena, command) catch |err| switch (err) {
        error.Protocol => dispatch.sendError(session.link, command.id, session.failure.code, session.failure.message(), null),
        error.OutOfMemory => dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null),
    };
    return true;
}

fn saveDownloads(session: *Session, arena: Allocator, command: *const json_rpc.Command) error{ Protocol, OutOfMemory }!void {
    const Params = struct { browserContextId: ?[]const u8 = null, downloadPath: ?[]const u8 = null, maxFiles: u32, maxBytes: u64 };
    const params = params_reader.readOwn(Params, arena, command.params) catch return session.failWithCode(.invalid_params, "Invalid parameters");
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    const context = server.findContext(params.browserContextId) orelse return session.failWithCode(.invalid_params, "Failed to find browser context");
    session.download_events = true;
    const answer: Answer = .{ .link = session.link.retain(), .id = command.id };
    errdefer answer.drop();
    try say(session, context, .{ .folder = params.downloadPath orelse "", .by = session.id.text, .what = .{ .own = .{ .max_files = params.maxFiles, .max_bytes = params.maxBytes } } }, answer);
}

/// `session` has it that way in `context` until it ends. `answer` is the caller's still on an
/// error.
fn say(session: *Session, context: *targets.Context, said: Said, answer: ?Answer) error{OutOfMemory}!void {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    for (session.download_contexts.items) |one| {
        if (one.eql(context.id.slice())) break;
    } else try session.download_contexts.append(server.allocator, context.id);
    try said.make(context, answer);
}

pub fn cancelDownload(session: *Session, params: B.cancelDownload.Params) !B.cancelDownload.Result {
    const context = try contextOf(session, params.browserContextId);
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    const known = server.downloads.find(params.guid);
    if (known == null or known.?.is_asked or !known.?.group.eql(context.group().id.slice())) return session.failWithCode(.invalid_params, "No download item found for the given GUID");
    // (Its page may have let go of it already: `Carried.Task`.)
    known.?.is_canceled = true;
    if (known.?.context) |renderer| try CancelTask.post(renderer.side, known.?.guid) else if (known.?.carried) cancelCarried(context, known.?);
    return .{};
}

fn cancelCarried(context: *targets.Context, known: *const Known) void {
    const profile = context.group().profile orelse return;
    const store = profile.scope.existing(Store) orelse return;
    if (comptime ipc.built_in) _ = store.carrier.cancel(&known.guid);
}

/// The downloads that the browser's process brings to their end without a page's (html.downloads.Carrier; GitHub #2560), on the devtools
/// thread: a browser context's whose pages are processes of their own.
pub const Carried = struct {
    /// This server hears of those of `profile`.
    pub fn watch(server: *Server, profile: *host_bridge.Profile) Allocator.Error!void {
        (try profile.scope.of(Store)).carrier.setWatcher(.{ .context = server, .carried = carried, .changed = wentOnWithout });
    }

    /// It hears of none any more: they end.
    pub fn leave(server: *Server, profile: *host_bridge.Profile) void {
        if (comptime ipc.built_in) if (profile.scope.existing(Store)) |store| store.carrier.forgetWatcher(server);
    }

    fn carried(context: *anyopaque, guid: *const [36]u8) void {
        const server: *Server = @ptrCast(@alignCast(context));
        _ = server.postTask(Task, .{ .guid = guid.* });
    }

    fn wentOnWithout(context: *anyopaque, told: *const Told) void {
        const server: *Server = @ptrCast(@alignCast(context));
        _ = server.postTask(Task, .{ .guid = told.guid[0..36].*, .change = Change.copy(server.allocator, told) catch return });
    }

    const Task = struct {
        guid: [36]u8,
        /// Null: its page's process has let go of it. OWNED.
        change: ?*Change = null,

        pub fn run(task: *Task, server: *Server) void {
            defer task.drop(server.allocator);
            const known = server.downloads.find(&task.guid) orelse return;
            const change = task.change orelse {
                const context = known.context orelse return;
                known.context = null;
                known.carried = true;
                if (known.is_canceled) cancelCarried(context, known);
                // A renderer with no tab was kept for this.
                return server.retireIfUnused(context);
            };
            // The sessions of its page hear of it there, wherever that is now (domains/page.zig `WentOnTask`).
            for (server.target_list.items) |target| if (target.id.eql(known.page.slice())) if (target.context.side.remote) |remote| {
                remote.tell(.{ .download_went_on = .{ .tab = target.tab, .guid = task.guid, .state = change.told.state, .received = change.told.received, .total = change.told.total } }) catch {};
            };
            wentOn(server, known, &change.told);
        }

        pub fn drop(task: *Task, _: Allocator) void {
            if (task.change) |change| change.destroy();
        }
    };
};

/// `session` ends: what it has said is said no more.
pub fn sessionEnded(server: *Server, session: *Session) void {
    defer session.download_contexts.clearAndFree(server.allocator);
    for (session.download_contexts.items) |id| {
        const context = server.findContext(id.slice()) orelse continue;
        (Said{ .folder = "", .by = session.id.text, .what = .end }).make(context, null) catch {};
    }
}

/// Each is answered with an empty result.
const Answer = dispatch.Reply(B.setDownloadBehavior);

/// What a session says of the downloads of a context, for its store.
const Said = struct {
    /// "" for none.
    folder: []const u8,
    by: Store.Client,
    what: union(enum) { ask: ?Store.Behavior, own: Store.Own, end },

    /// Say it in `context`, and answer. `answer` is the caller's still if it cannot be said.
    fn make(self: Said, context: *targets.Context, answer: ?Answer) error{OutOfMemory}!void {
        // The Profile's store is asked and set on any thread: a page that is at work does not
        // hold the answer up.
        if (context.profile) |profile| {
            try self.makeIn(profile.scope);
            if (answer) |one| one.ok(.{});
            return;
        }
        try Task.post(context.side, self, answer);
    }

    fn makeIn(self: Said, scope: anytype) error{OutOfMemory}!void {
        const store = try scope.of(Store);
        switch (self.what) {
            .ask => |behavior| try store.ask(behavior, self.folder, self.by),
            .own => |own| try store.setOwn(.{ .folder = if (self.folder.len == 0) null else self.folder, .max_files = own.max_files, .max_bytes = own.max_bytes }, self.by),
            .end => store.forget(self.by),
        }
    }

    /// In the store of a Browser with no Profile, on its thread.
    const Task = struct {
        side: *browser_side.BrowserSide,
        said: Said,
        answer: ?Answer,

        fn post(side: *browser_side.BrowserSide, said: Said, answer: ?Answer) error{OutOfMemory}!void {
            const task = try side.allocator.create(Task);
            errdefer side.allocator.destroy(task);
            task.* = .{ .side = undefined, .said = said, .answer = answer };
            task.said.folder = try side.allocator.dupe(u8, said.folder);
            task.side = side.retain();
            // In a pause of the thread's too. A Browser that is gone drops the
            // task, which answers.
            _ = host_bridge.postSessionMessage(side.host, task, run, drop);
        }

        fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
            const task: *Task = @ptrCast(@alignCast(context.?));
            defer task.free();
            task.said.makeIn(browser.scope) catch {
                if (task.answer) |answer| answer.fail(.internal_error, "Out of memory");
                return;
            };
            if (task.answer) |answer| answer.ok(.{});
        }

        fn drop(context: ?*anyopaque) void {
            const task: *Task = @ptrCast(@alignCast(context.?));
            defer task.free();
            if (task.answer) |answer| answer.fail(.internal_error, "Internal error");
        }

        fn free(task: *Task) void {
            const side = task.side;
            defer side.release();
            side.allocator.free(task.said.folder);
            side.allocator.destroy(task);
        }
    };
};

/// Cancel a download, on the thread of the Browser that it is in.
pub const CancelTask = struct {
    side: *browser_side.BrowserSide,
    guid: [36]u8,

    pub fn post(side: *browser_side.BrowserSide, guid: [36]u8) error{OutOfMemory}!void {
        if (side.remote) |remote| return remote.tell(.{ .cancel_download = guid }) catch {};
        const task = try side.allocator.create(CancelTask);
        task.* = .{ .side = side.retain(), .guid = guid };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *CancelTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        html.downloads.cancel(browser.scope, &task.guid);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *CancelTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        defer side.release();
        side.allocator.destroy(task);
    }
};
