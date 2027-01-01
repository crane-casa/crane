//! HTML 4.6.6 "Downloading resources": "download the hyperlink", from its request on, and
//! "handle as a download" for its response and for a navigation's (GitHub #707).
//!
//! What is kept is the user agent's call: a client says for its context what becomes of
//! downloads, or the browser has a folder of its own (downloads/store.zig). The body goes to the
//! file as it comes, so that a download holds no more of itself than one piece
//! (downloads/saved_file.zig); without a place for it the fetch ends at its headers, step
//! 5.2's "the download is canceled by the user agent". Either way the Browser's hook hears
//! of it (navigation/download_events.zig).
//!
//! A download is its Browser's and not its page's, a hyperlink's from its request on and a
//! navigation's from its response on: it goes on when the document that asked has gone, and
//! its tab, as in all three browsers (Blink's DownloadManagerImpl has the URLLoader; Gecko's
//! nsExternalHelperAppService and WebKit's DownloadProxy are not the page's either). A page
//! often starts one and goes on to its next page. It ends with the Browser, and nothing is
//! left of its file then. Where its page is a process of its own the browser's has the rest of
//! its body as soon as there is some (downloads/carried.zig), and that process may go.
//!
//! A hyperlink's request has the mode and the destination of the spec, not one browser's
//! (golden rule 2, mechanism by mechanism): for <a download> Chrome 157 sends
//! Sec-Fetch-Mode "navigate" and Sec-Fetch-Dest "empty", Firefox 160 "navigate" and
//! "document", Safari 27.2 neither header (fetch/metadata/generated/
//! element-a.https.sub.html, wpt.fyi runs 4786307730243584 / 4877168468033536 /
//! 6479119966273536). The mode has a majority (navigate) but the destination has none, so
//! no one browser's behaviour is the majorities' and the spec decides both: "no-cors" and "".
//!
//! WebDriver BiDi's events (steps 2, 3 and 5's "download will begin" and "download end") are
//! not sent: Crane has no BiDi session.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const invariant = @import("invariant");
const fetch = @import("fetch");
const dom = @import("dom");
const platform = @import("platform");
const html_core = @import("html_core");

pub const file_name = @import("downloads/file_name.zig");
pub const SavedFile = @import("downloads/saved_file.zig").SavedFile;
pub const Store = @import("downloads/store.zig").Store;
pub const Keeper = @import("downloads/keeper.zig").Keeper;
/// The two ends of the downloads of a page that is a process of its own (GitHub #691).
pub const DownloadChannel = @import("downloads/away.zig").DownloadChannel;
pub const DownloadRelay = @import("downloads/away.zig").DownloadRelay;
/// The downloads that the browser's process brings to their end without a page's.
pub const Carrier = @import("downloads/carried.zig").Carrier;
const isWorthTelling = @import("downloads/carried.zig").isWorthTelling;

const events = html_core.navigation.download_events;
const fetch_integration = html_core.navigation.fetch_integration;
const document_type = html_core.navigation.document_type;
const Navigables = html_core.window.browsing_context.Navigables;
const StreamedBody = fetch_integration.StreamedBody;
const AsyncFetch = fetch.algorithms.AsyncFetch;

const log = std.log.scoped(.downloads);

/// Who asked for a download.
pub const Asker = struct {
    /// The Browser that it is, and its loop.
    scope: *runtime.BrowserScope,
    loop: ?runtime.EventLoop,
    /// The navigable that was to show the response, or whose document has the hyperlink,
    /// and its tab.
    navigable: u64,
    tab: u64,
    /// "Interface origin": that of the document that asked, serialized; null for the
    /// browser itself.
    origin: ?[]const u8 = null,
    /// The hyperlink's `download` attribute.
    filename: ?[]const u8 = null,

    /// `navigable`, one of the Browser of `realm`. Null for a realm that no Browser made.
    pub fn of(realm: runtime.Context, navigable: *html_core.BrowsingContext) ?Asker {
        return .{ .scope = realm.browserScope() orelse return null, .loop = realm.getOptionalEventLoop(), .navigable = navigable.id, .tab = navigable.getTop().id };
    }
};

/// What came for it, or did not. Every slice BORROWED.
pub const Response = struct {
    /// Its URL, or of the request that nothing came for.
    url: []const u8,
    /// Null for a network error.
    status: ?u16,
    content_disposition: ?[]const u8 = null,
    /// The essence of its type, or "".
    mime_type: []const u8 = "",
    /// The length that it says, or null.
    length: ?u64 = null,
    body: Body = .none,

    pub const Body = union(enum) {
        none,
        whole: []const u8,
        /// `handle` has it from here on.
        arriving: *StreamedBody,
    };
};

/// "Handle as a download" `response`, which `asker` asked for.
pub fn handle(asker: Asker, response: Response) void {
    _ = handleAs(newGuid(), asker, response);
}

/// The same for the download `guid`. Whether there is one now, or was.
fn handleAs(guid: Guid, asker: Asker, response: Response) bool {
    var body = response.body;
    defer if (body == .arriving) body.arriving.release();
    begin(guid, asker, response, &body) catch |err| {
        log.warn("nothing is saved of {s}: {t}", .{ response.url, err });
        return false;
    };
    return true;
}

/// `body` is `.none` once the download has it.
fn begin(guid: Guid, asker: Asker, response: Response, body: *Response.Body) !void {
    const live = try asker.scope.of(Live);
    const allocator = live.allocator;
    // 1.
    const suggested = try file_name.suggested(allocator, .{
        .url = response.url,
        .content_disposition = response.content_disposition,
        .mime_type = response.mime_type,
        .proposed = asker.filename,
        .trusted = if (asker.origin) |origin| try isOf(allocator, origin, response.url) else true,
    });
    var self: *Download = undefined;
    {
        errdefer allocator.free(suggested);
        const url = try allocator.dupe(u8, response.url);
        errdefer allocator.free(url);
        try live.list.ensureUnusedCapacity(allocator, 1);
        self = try allocator.create(Download);
        self.* = .{ .live = live, .scope = asker.scope, .loop = asker.loop, .guid = guid, .navigable = asker.navigable, .tab = asker.tab, .url = url, .suggested = suggested, .total = response.length orelse if (response.body == .whole) response.body.whole.len else 0 };
        live.list.appendAssumeCapacity(self);
    }
    // 2. The host's, in the place of WebDriver BiDi's.
    self.tell(.begins, null);
    self.tell(.in_progress, null);
    // 3-5.
    self.save(response, body) catch |err| {
        log.debug("a download of {s} is canceled: {t}", .{ response.url, err });
        self.cancel();
    };
}

/// "Get the suggested filename" steps 4-5: whether what is at `url` is of `origin`, a
/// document's origin serialized. A document's own `download` attributes are heard for no
/// more than that (HTMLIFrameElement, downloadHyperlink).
pub fn isOf(allocator: Allocator, origin: []const u8, url: []const u8) Allocator.Error!bool {
    if (std.mem.startsWith(u8, url, "data:")) return true;
    // Two opaque origins are not the same one; but a blob that one made is no other's, and
    // the fetch gives it to nobody else (blob_url.BlobURLEntry.read).
    if (std.mem.eql(u8, origin, "null") and !std.mem.startsWith(u8, url, "blob:")) return false;
    const its = fetch.internal.origins.serializedOriginOf(allocator, url) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else false;
    defer allocator.free(its);
    return std.mem.eql(u8, its, origin);
}

/// A UUID, version 4 (RFC 9562 5.4).
const Guid = [36]u8;

fn newGuid() Guid {
    var bytes: [16]u8 = undefined;
    platform.fillRandom(&bytes);
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    var out: [36]u8 = undefined;
    _ = std.fmt.bufPrint(&out, "{x}-{x}-{x}-{x}-{x}", .{ bytes[0..4], bytes[4..6], bytes[6..8], bytes[8..10], bytes[10..16] }) catch |err| invariant.unexpected(err, @src());
    return out;
}

/// "Download the hyperlink" steps 9-10: fetch `url` - urlString - for the download that
/// `asker` asked for, its client `window`'s settings object (the entry settings object: the
/// document whose hyperlink was activated). A request that cannot start is no download.
pub fn fetchHyperlink(window: *runtime.Instance, asker: Asker, url: []const u8, referrer_policy: fetch.internal.ReferrerPolicy) void {
    Hyperlink.start(window, asker, url, referrer_policy) catch |err| log.debug("a download did not start: {t}", .{err});
}

/// The fetch of a hyperlink's download until its response is there, one of its Browser's
/// `Live`.
const Hyperlink = struct {
    live: *Live,
    arena: std.heap.ArenaAllocator,
    /// Its strings are in the arena.
    asker: Asker,
    fetch: ?*AsyncFetch = null,
    /// The download's that comes of it.
    guid: Guid,
    is_download: bool = false,

    fn start(window: *runtime.Instance, asker: Asker, url: []const u8, referrer_policy: fetch.internal.ReferrerPolicy) !void {
        const live = try asker.scope.of(Live);
        const allocator = live.allocator;
        // 9. "Let request be a new request whose URL is urlString, client is entry settings
        //    object, initiator is "download", destination is the empty string, referrer
        //    policy is referrerPolicy, and whose use-URL-credentials flag is set."
        const request = try fetch.internal.InternalRequest.init(allocator, url);
        var owned: ?*fetch.internal.InternalRequest = request;
        errdefer if (owned) |unsent| unsent.deinit();
        request.initiator = .download;
        request.destination = .empty;
        request.referrer_policy = referrer_policy;
        request.use_url_credentials = true;
        var client = try dom.global_settings.requestClient(window);
        defer client.deinit();
        try fetch.internal.populateRequestFromClient(request, client.request);
        try leaveDocument(request, asker.tab);

        // 10. "Fetch request, with processResponse set to the following steps given
        //     response response: handle as a download response with subject's node navigable
        //     and null."
        try live.requests.ensureUnusedCapacity(allocator, 1);
        const self = try allocator.create(Hyperlink);
        self.* = .{ .live = live, .arena = .init(allocator), .asker = asker, .guid = newGuid() };
        live.requests.appendAssumeCapacity(self);
        errdefer self.destroy();
        const arena = self.arena.allocator();
        if (asker.origin) |origin| self.asker.origin = try arena.dupe(u8, origin);
        if (asker.filename) |filename| self.asker.filename = try arena.dupe(u8, filename);
        // The fetch owns the request from here, failure included.
        owned = null;
        self.fetch = try AsyncFetch.startStreaming(allocator, request, .{}, dom.agent_fetches.of(window.ctx), .{ .context = self, .done = done, .alive = alive, .gone = gone });
        // It goes on though its tab closes in this very task, and its Browser with the last one (GitHub #2196).
        self.tell(.asked);
    }

    fn tell(self: *const Hyperlink, state: events.Change.State) void {
        events.tell(self.asker.scope.existingTable(.navigables, Navigables), &.{
            .guid = &self.guid,
            .navigable = self.asker.navigable,
            .tab = self.asker.tab,
            .url = "",
            .suggested_filename = "",
            .state = state,
        });
    }

    /// The document that `request` was made for may go, and is told nothing of it. So the
    /// request has no Window (fetch.internal.Traversable), and a copy of what the requests of
    /// its tab say of the user agent, and of what they are kept away from, as a navigation's has.
    /// (Chrome 160 asks for a download whatever a client's rules say: GitHub #1534.)
    fn leaveDocument(request: *fetch.internal.InternalRequest, tab: u64) !void {
        const said = fetch.algorithms.http_fetch.userAgentOverrideOf(request);
        try request.setOverrideSnapshotWithNetwork(said.user_agent, said.accept_language, said.extra_headers, said.network_rules);
        try request.setOverrideSnapshotUserAgentMetadata(said.user_agent_metadata);
        request.traversable_for_user_prompts = .{ .traversable = .{ .tab = tab } };
        request.csp_violation_reporter = null;
        request.integrity_violation_reporter = null;
        request.coep_violation_reporter = null;
        request.timing_reporter = null;
        request.document_resources = null;
    }

    /// Until its Browser ends (`cancelAll`).
    fn alive(_: *anyopaque) bool {
        return true;
    }

    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Hyperlink = @ptrCast(@alignCast(context));
        defer self.destroy();
        const its_fetch = self.fetch.?;
        var result: ?fetch.algorithms.FetchResult = outcome catch null;
        defer if (result) |*one| one.deinit();
        self.hand(its_fetch, if (result) |*one| one else null) catch |err| {
            log.warn("nothing is saved of a hyperlink: {t}", .{err});
        };
    }

    /// The response is a download's from here on, and so is `its_fetch` where its body is
    /// still arriving; it ends here otherwise.
    fn hand(self: *Hyperlink, its_fetch: *AsyncFetch, result: ?*fetch.algorithms.FetchResult) !void {
        var ends: ?*AsyncFetch = its_fetch;
        // terminate() frees the fetch and calls nothing back.
        defer if (ends) |one| one.terminate();
        const arena = self.arena.allocator();
        var said: Response = .{ .url = try arena.dupe(u8, its_fetch.requestCurrentUrl()), .status = null };
        if (result) |one| {
            // A body that has all come already, or has failed, which is a network error's.
            if (!fetch_integration.bodyArriving(one.response)) try fetch_integration.settleBody(one);
            const response = one.response;
            if (response.response_type != .@"error") {
                const headers = &response.header_list;
                said = .{
                    .url = if (response.url()) |url| try arena.dupe(u8, url) else said.url,
                    .status = response.status,
                    .content_disposition = try headers.get(arena, "Content-Disposition"),
                    .mime_type = try document_type.essence(arena, try fetch_integration.extractedContentType(arena, headers) orelse ""),
                    .length = try lengthOf(arena, headers),
                };
                if (response.body) |body| if (body.pipe) |pipe| {
                    const arriving = try StreamedBody.create(self.live.allocator, pipe, .{ .context = its_fetch, .alive = alive });
                    body.pipe = null;
                    ends = null;
                    arriving.adopt(its_fetch);
                    said.body = .{ .arriving = arriving };
                } else {
                    said.body = .{ .whole = body.getBytes() };
                };
            }
        }
        self.is_download = handleAs(self.guid, self.asker, said);
    }

    /// The fetch has ended without a word: its agent has.
    fn gone(context: *anyopaque) void {
        const self: *Hyperlink = @ptrCast(@alignCast(context));
        self.destroy();
    }

    fn destroy(self: *Hyperlink) void {
        const requests = &self.live.requests;
        _ = requests.swapRemove(std.mem.indexOfScalar(*Hyperlink, requests.items, self).?);
        if (self.fetch != null and !self.is_download) self.tell(.given_up);
        const allocator = self.live.allocator;
        self.arena.deinit();
        allocator.destroy(self);
    }
};

/// How many bytes the body has that `headers` are of, or null: they do not say, or say it of
/// what is not what arrives (its codings are undone).
pub fn lengthOf(allocator: Allocator, headers: *const fetch.internal.HeaderList) Allocator.Error!?u64 {
    const coding = try headers.get(allocator, "Content-Encoding");
    if (coding) |value| {
        allocator.free(value);
        return null;
    }
    const text = try headers.get(allocator, "Content-Length") orelse return null;
    defer allocator.free(text);
    return std.fmt.parseInt(u64, text, 10) catch null;
}

/// "Handle as a download" the response of a navigation that makes no document, which `asker`
/// asked for and which says that it is `length` long. Its body goes with it.
pub fn handleNavigation(asker: Asker, response: *fetch_integration.NavigationFetchResult, length: ?u64) void {
    const mime_type: ?[]u8 = document_type.essence(response.allocator, response.content_type orelse "") catch null;
    defer if (mime_type) |one| response.allocator.free(one);
    handle(asker, .{
        .url = response.final_url,
        .status = response.status,
        .content_disposition = if (response.headers) |headers| headers.get("content-disposition") else null,
        .mime_type = mime_type orelse "",
        .length = length,
        .body = if (if (response.body_stream) |handoff| handoff.take() else null) |arriving| .{ .arriving = arriving } else .{ .whole = response.body orelse "" },
    });
}

/// The downloads of a Browser that are on their way, and the requests of those to come: its
/// supplement, on its thread.
pub const Live = struct {
    allocator: Allocator,
    list: std.ArrayListUnmanaged(*Download) = .empty,
    requests: std.ArrayListUnmanaged(*Hyperlink) = .empty,

    pub fn init(allocator: Allocator) Live {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Live) void {
        invariant.assert(self.list.items.len == 0 and self.requests.items.len == 0, @src());
        self.list.deinit(self.allocator);
        self.requests.deinit(self.allocator);
    }

    fn find(self: *const Live, guid: []const u8) ?*Download {
        for (self.list.items) |one| if (std.mem.eql(u8, &one.guid, guid)) return one;
        return null;
    }
};

/// The download `guid` of the Browser of `scope` is canceled, if it is on its way.
pub fn cancel(scope: *runtime.BrowserScope, guid: []const u8) void {
    const live = scope.existing(Live) orelse return;
    (live.find(guid) orelse return).cancel();
}

/// The Browser of `scope` ends: so do its downloads, while its fetches are there.
pub fn cancelAll(scope: *runtime.BrowserScope) void {
    const live = scope.existing(Live) orelse return;
    while (live.requests.getLastOrNull()) |one| {
        one.fetch.?.terminate();
        one.destroy();
    }
    while (live.list.getLastOrNull()) |one| one.cancel();
}

/// One that is on its way to its file.
const Download = struct {
    live: *Live,
    scope: *runtime.BrowserScope,
    loop: ?runtime.EventLoop,
    guid: [36]u8,
    navigable: u64,
    tab: u64,
    /// OWNED, both.
    url: []u8,
    suggested: []u8,
    total: u64,
    received: u64 = 0,
    /// `received` when the host heard of it last.
    told: u64 = 0,
    /// Its file, until all of it is there.
    file: ?Keeper = null,
    body: ?*StreamedBody = null,
    /// The browser's process takes the rest of its body: how much of it is this one's to write (Keeper.carry).
    until: ?u64 = null,
    /// That one has it now, and tells of it too: there is nothing more to do here.
    is_carried: bool = false,
    /// No more of its body is written: what came could not be.
    broken: bool = false,
    refused: ?events.Change.Limit = null,
    /// The task that ends it, until it is queued. OWNED.
    end_task: ?*EndTask = null,

    fn save(self: *Download, response: Response, body: *Response.Body) !void {
        // What comes with an error is not the file that was asked for. Chrome saves none of
        // it either ("File wasn't available on site"); Firefox and Safari have its text
        // under the file's name.
        if (!fetch.internal.isOkStatus(response.status orelse return error.NetworkError)) return error.NoSuccess;
        if (comptime platform.capabilities.downloads == .unsupported) return error.NotSupported;
        const allocator = self.live.allocator;
        self.file = Keeper.open(allocator, try self.scope.of(Store), &self.guid, self.suggested) catch |err| {
            if (err == error.TooMany) self.refused = .files;
            return err;
        };
        switch (body.*) {
            .none => self.complete(),
            .whole => |bytes| {
                try self.write(bytes);
                self.complete();
            },
            .arriving => |arriving| {
                self.end_task = try allocator.create(EndTask);
                self.end_task.?.* = .{ .live = self.live, .guid = self.guid };
                self.body = arriving;
                body.* = .none;
                arriving.handTo(.{ .context = self, .alive = alive });
                const pipe = arriving.reader() orelse return error.NetworkError;
                pipe.consumer = .{ .context = self, .notify = arrived };
                if (arriving.transferAway()) |transfer| self.until = self.file.?.carry(transfer, self.total);
                self.read();
            },
        }
    }

    /// For as long as its fetch goes on: whoever ends it lets the body go.
    fn alive(_: *anyopaque) bool {
        return true;
    }

    /// The body's pipe has something new, in the network's turn of the loop. The bytes are
    /// written here, so that no more of them are held than came at once; its end is a task's,
    /// for the fetch that tells is not over yet.
    fn arrived(context: *anyopaque) void {
        const self: *Download = @ptrCast(@alignCast(context));
        self.read();
    }

    fn read(self: *Download) void {
        const pipe = self.body.?.reader() orelse return;
        if (self.is_carried) return;
        if (!self.broken and pipe.hasBytes()) self.take(pipe) catch |err| {
            log.debug("a download of {s} is canceled: {t}", .{ self.url, err });
            self.broken = true;
        };
        if (!self.broken) if (self.until) |until| if (self.received >= until) {
            self.is_carried = true;
            self.file.?.carried();
            self.file = null;
            return self.endSoon();
        };
        if (self.broken or pipe.state != .open) self.endSoon();
    }

    fn take(self: *Download, pipe: *fetch.internal.BodyPipe) !void {
        const bytes = try pipe.take();
        defer pipe.allocator.free(bytes);
        try self.write(bytes);
        if (isWorthTelling(self.received, self.told, self.total)) self.tell(.in_progress, null);
    }

    fn write(self: *Download, bytes: []const u8) !void {
        self.file.?.append(bytes) catch |err| {
            if (err == error.TooMuch) self.refused = .bytes;
            return err;
        };
        self.received += bytes.len;
    }

    fn endSoon(self: *Download) void {
        const loop = self.loop orelse return;
        const task = self.end_task orelse return;
        self.end_task = null;
        loop.queueTask(.{ .callback = EndTask.run, .context = task, .drop = EndTask.drop, .source = .networking });
    }

    /// Its body has ended, or it cannot be written.
    const EndTask = struct {
        live: *Live,
        guid: [36]u8,

        fn run(context: ?*anyopaque) void {
            const task: *EndTask = @ptrCast(@alignCast(context.?));
            defer drop(context);
            const self = task.live.find(&task.guid) orelse return;
            if (self.is_carried) return self.destroy();
            const pipe = self.body.?.reader();
            if (self.broken or pipe == null or pipe.?.state != .closed) return self.cancel();
            self.complete();
        }

        fn drop(context: ?*anyopaque) void {
            const task: *EndTask = @ptrCast(@alignCast(context.?));
            task.live.allocator.destroy(task);
        }
    };

    /// Step 5.3: all of it is there.
    fn complete(self: *Download) void {
        var file = self.file.?;
        self.file = null;
        const path = file.finish() catch |err| {
            log.debug("a download of {s} is canceled: {t}", .{ self.url, err });
            return self.cancel();
        };
        const allocator = self.live.allocator;
        defer if (path) |one| allocator.free(one);
        self.tell(.completed, path);
        self.destroy();
    }

    /// Step 5.2. Nothing is left of its file when the host hears of it.
    fn cancel(self: *Download) void {
        if (self.is_carried) return self.destroy();
        if (self.file) |*file| file.discard();
        self.file = null;
        self.received = 0;
        self.tell(.canceled, null);
        self.destroy();
    }

    fn destroy(self: *Download) void {
        const list = &self.live.list;
        _ = list.swapRemove(std.mem.indexOfScalar(*Download, list.items, self).?);
        if (self.body) |body| body.release();
        if (self.file) |*file| file.discard();
        if (self.end_task) |task| EndTask.drop(task);
        const allocator = self.live.allocator;
        allocator.free(self.url);
        allocator.free(self.suggested);
        allocator.destroy(self);
    }

    fn tell(self: *Download, state: events.Change.State, path: ?[]const u8) void {
        self.told = self.received;
        events.tell(self.scope.existingTable(.navigables, Navigables), &.{
            .guid = &self.guid,
            .navigable = self.navigable,
            .tab = self.tab,
            .url = self.url,
            .suggested_filename = self.suggested,
            .state = state,
            .received = self.received,
            .total = self.total,
            .path = path,
            .refused = if (state == .canceled) self.refused else null,
        });
    }
};
