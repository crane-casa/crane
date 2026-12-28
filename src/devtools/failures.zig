//! A request that failed, as a client is told of it: what Network.loadingFailed says of the error, and whether the log of the page says that
//! a resource failed to load (GitHub #1472). (What a rule of the web's says of a request that it refused: refusals.zig.)
//!
//! Chrome 160.0.8195.19 tells it in two places. The failure of a resource is Blink's (InspectorNetworkAgent::DidFailLoading, and
//! FrameConsole::DidFailLoading for the log), that of a document, a page's or a frame's, its browser process's
//! (NetworkHandler::LoadingComplete), which writes no line for one.

const std = @import("std");
const fetch = @import("fetch");
const N = @import("protocol/root.zig").Network;
const refusals = @import("refusals.zig");
const InternalRequest = fetch.internal.InternalRequest;
const NetError = fetch.internal.response.NetError;

pub const Failure = struct {
    /// The three of Network.loadingFailed: `canceled` is said of every failure.
    error_text: []const u8,
    canceled: bool = false,
    blocked: ?N.BlockedReason = null,
    /// "Failed to load resource", with its error.
    logged: bool = false,

    /// Of `request`, which failed with `error_text`, or was `canceled`; `refused` by a client's list of addresses (Network.setBlockedURLs), or by a
    /// rule (`refusal`).
    pub fn of(request: *const InternalRequest, error_text: []const u8, canceled: bool, refused: bool, refusal: ?refusals.Told) Failure {
        const is = struct {
            fn is(text: []const u8, comptime reason: NetError) bool {
                return std.mem.eql(u8, text, comptime reason.text());
            }
        }.is;
        // One that a client has fail as "Aborted" is a cancellation like the page's own: the error says it, whoever asked (ResourceError::
        // IsCancellation). Playwright does it with the icon of each page.
        if (canceled or is(error_text, .aborted)) return .{ .error_text = comptime NetError.aborted.text(), .canceled = true };
        // One refused by a list, or by a rule of the page's, says why, and names no error (InspectorNetworkAgent::DidBlockRequest).
        // The log hears of no document and of no CORS preflight.
        const document = request.mode == .navigate;
        const logged = !document and request.preflight_of == null;
        if (refusal) |told| if (told.error_text) |text| if (!refused) return .{ .error_text = text, .blocked = told.blocked, .logged = logged };
        const by_rule: ?N.BlockedReason = if (refused) .inspector else if (refusal) |told| told.blocked else null;
        if (by_rule) |why| return .{ .error_text = "", .blocked = why };
        if (is(error_text, .blocked_by_client)) return .{ .error_text = if (document) error_text else error_text_of_client, .blocked = .inspector, .logged = logged };
        if (is(error_text, .blocked_by_response)) return .{ .error_text = error_text, .blocked = .other, .logged = logged };
        // Nor of an answer that was blocked as opaque: a page whose trackers answer pictures with pages would have an error in its log for each
        // (GitHub #1459).
        return .{ .error_text = error_text, .logged = logged and !is(error_text, .blocked_by_orb) };
    }

    /// Blink names who blocked a resource behind the error (net::ERR_BLOCKED_BY_CLIENT with ResourceRequestBlockedReason::kInspector).
    const error_text_of_client = "net::ERR_BLOCKED_BY_CLIENT.Inspector";
};
