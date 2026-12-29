//! What a page's process is to send later, the browser's keeps too, and sends should the page's go first (GitHub #691, #2237):
//! - a request that the page has put off until it goes, `fetchLater()`'s. It is to go out however the page ends (Fetch 4.12). The page's
//!   document sends it as it goes (dom/deferred_fetches.zig), and does not where its process goes before it: it crashes, the system ends it,
//!   the browser does as a script of it has no end;
//! - a request that outlives its page (Fetch's keepalive: a beacon, a last `fetch()`) and waits for the answer to its CORS preflight. The page's
//!   process does not stay for that once its tab has closed.
//! All else that outlives a page is with the browser's process from its start on (NetworkRelay.over).
//!
//! It goes out once. The browser's process lets go of it with the message by which the page asks for it itself
//! (`NetworkRequest.instead_of`), so there is no moment between the two; and as the page gives it up (`InternalRequest.deinit`).
//!
//! What is said is what Fetch makes of the request by then: its policies are asked at that time, and its headers are those of that time. Its
//! cookies, its proxy and its passwords are the browser's of the time that it goes out.
//!
//! Chrome's browser process has every such request alone, from its start on (KeepAliveURLLoaderService and FetchLaterLoaderFactory, content/
//! browser/loader/keep_alive_url_loader_service.h). Firefox 162 and Safari 27.3 have no fetchLater().

const std = @import("std");
const log = std.log.scoped(.put_off);
const network = @import("../network/root.zig");
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const FetchJob = @import("fetch_job.zig").FetchJob;
const http_fetch = @import("http_fetch.zig");

/// In a page's process: the browser's has `request`, populated from its client and put off, from here on, until the page sends it or `deinit`s
/// it. In one process nothing happens. Nor does it where there is no memory for it: the page has it still.
pub fn keepWithBrowser(request: *InternalRequest) void {
    if (request.network) |context| if (context.channel) |channel| {
        const id = tell(channel, request) catch |err| return log.debug("a request that was put off is the page's alone: {t}", .{err});
        if (id != 0) request.put_off = .{ .channel = channel, .id = id };
    };
}

/// Its number there; 0: it would not go out.
fn tell(channel: *network.NetworkChannel, request: *InternalRequest) !u64 {
    const allocator = request.allocator;
    const copy = try request.cloneInto(allocator);
    const job = job: {
        errdefer copy.deinit();
        // Nothing is reported of it before the page sends it.
        copy.csp_violation_reporter = null;
        copy.timing_reporter = null;
        copy.integrity_violation_reporter = null;
        copy.coep_violation_reporter = null;
        copy.document_resources = null;
        // A file's bytes are read now: this process may not be there to read them later.
        if (copy.body) |body| if (body == .body) try body.body.materializeLazy();
        break :job try FetchJob.create(allocator, copy, true, .{});
    };
    defer job.destroy();
    const its = (try job.foresee()) orelse return 0;
    defer if (its.preflight) |preflight| http_fetch.freeNetworkRequest(allocator, preflight);
    // (Of a client without a top-level site: nobody but this process could judge the answer.)
    if (its.preflight) |*preflight| if (preflight.preflight == null) return 0;
    return channel.putOff(its.request, if (its.preflight) |*preflight| preflight else null, 0);
}

/// The same for the request of `job`, if it outlives its page, whose preflight has gone out as the transfer `behind`.
pub fn keepBehindPreflight(job: *FetchJob, behind: u64) void {
    const request = job.request;
    if (!request.keepalive or request.put_off != null) return;
    if (request.network) |context| if (context.channel) |channel| {
        const preflight = job.pendingNetworkRequest() orelse return;
        if (preflight.preflight == null) return;
        const its = (job.behindPreflight() catch |err| return log.debug("a request that waits for its preflight is the page's alone: {t}", .{err})) orelse return;
        defer http_fetch.freeNetworkRequest(job.allocator, its);
        const id = channel.putOff(&its, preflight, behind);
        if (id != 0) request.put_off = .{ .channel = channel, .id = id };
    };
}
