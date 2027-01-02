//! The testing platform (decision 2, revised; docs/platform-protocol.md
//! section 9): the build machine's real OS services - darwin's or linux's -
//! plus compiled-in test capabilities, with all their state per Browser. The
//! WPT runner and the test tiers build against it.
//!
//! Step 0 of the platform protocol: the OS services are the same kit parts
//! darwin and linux compose; of the test capabilities the in-memory
//! clipboard (kit/memory_clipboard), the image decoders
//! (kit/image_decoding, decision 19) and encoder (kit/image_encoding: PNG,
//! the integrator 2026-11-12, as darwin and linux) and the media decoders
//! (kit/media_decoding: WAV linear PCM) - all three also darwin's and
//! linux's since the user's rulings D1, D2 and D4 (2026-11-09) - and the
//! fonts (fonts.zig: kit/sfnt and fixed installed faces, decision 20) are
//! here. The fake capture devices, the scripted permission policy (decision
//! 9), the dialogs, the picker queue and the console sink move in with
//! recipes step 7, with the control surface the WPT runner reaches as
//! `platform.adapter`.

const std = @import("std");
const platform = @import("platform");
const platform_options = @import("platform_options");
const posix = @import("kit_posix");
const headless = @import("kit_headless");
/// The HTML headless renderer's layout (kit/html_layout, protocol 6.9;
/// GitHub #511): on in every build - `-Dplatform-without=layout` compiles
/// its consumers out.
const html_layout = @import("kit_html_layout");
/// The remote debugging transport (protocol 6.12) over kit/posix's
/// sockets, unless devtools_transport is compiled out (`-Dcdp=false`).
const devtools_transport_built_in = for (platform_options.platform_without) |capability| {
    if (std.mem.eql(u8, capability, "devtools_transport")) break false;
} else true;
const devtools_transport = if (devtools_transport_built_in) posix else headless;
const brotli = @import("kit_brotli");
const inflate = @import("kit_inflate");
const memory_store = @import("kit_memory_store");
const curl = @import("kit_curl");
/// The platform trust store's shared rules (kit/curl/system_trust.zig).
const system_trust = curl.system_trust;
/// The bundled libcurl is in the link, and with it the zlib build.zig.zon
/// pins (kit/curl/trust.zig `enabled`: the bundled libcurl and its BoringSSL).
const bundled_zlib = curl.share.trust.enabled;
const crypto = @import("kit_crypto");
const browser_state = @import("kit_browser_state");
const memory_clipboard = @import("kit_memory_clipboard");
const environment_variables = @import("environment_variables.zig");
const VirtualClock = @import("virtual_clock.zig").VirtualClock;
const SeededRandom = @import("seeded_random.zig").SeededRandom;
const image_decoding = if (for (platform_options.platform_without) |capability| {
    if (std.mem.eql(u8, capability, "image_decoding")) break true;
} else false) headless else @import("kit_image_decoding");
/// kit/image_encoding (PNG), as darwin and linux build it in.
const image_encoding_built_in = for (platform_options.platform_without) |capability| {
    if (std.mem.eql(u8, capability, "image_encoding")) break false;
} else true;
const image_encoding = if (image_encoding_built_in) @import("kit_image_encoding") else headless;
/// kit/media_decoding (WAV linear PCM; D4), as darwin and linux build it in.
const media_decoding_built_in = for (platform_options.platform_without) |capability| {
    if (std.mem.eql(u8, capability, "media_decoding")) break false;
} else true;
const media_decoding = if (media_decoding_built_in) @import("kit_media_decoding") else headless;
const fonts = if (for (platform_options.platform_without) |capability| {
    if (std.mem.eql(u8, capability, "font_decoding")) break true;
} else false) headless else @import("fonts.zig");

/// Scripted per-Browser geolocation source and permission policy for tests.
/// Defaults to `.unavailable` / ungoverned permission (matching headless
/// darwin/linux); tests opt in via `platform.adapter.setGeolocation*`.
pub const GeolocationMode = union(enum) {
    /// Default headless state: replies with `position_unavailable`.
    unavailable,
    /// Immediately replies with the scripted position (or error).
    fixed: platform.PositionResult,
    /// Holds pending requests until delivered via `deliverPendingGeolocation`
    /// or cancelled via `cancelRequest` (e.g. timeout or document unload).
    pending,
};

const GeolocationSource = struct {
    const Pending = struct {
        request_id: platform.RequestId,
        reply: platform.Reply(platform.PositionResult),
    };

    mutex: std.Io.Mutex = .init,
    allocator: std.mem.Allocator,
    mode: GeolocationMode = .unavailable,
    permission: ?platform.PermissionState = null,
    next_watch_id: u64 = 1,
    watches: std.ArrayListUnmanaged(u64) = .empty,
    pending_requests: std.ArrayListUnmanaged(Pending) = .empty,
    current_position_calls: usize = 0,

    fn init(allocator: std.mem.Allocator) GeolocationSource {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *GeolocationSource) void {
        for (self.pending_requests.items) |p| {
            p.reply.drop(p.reply.context);
        }
        self.pending_requests.deinit(self.allocator);
        self.watches.deinit(self.allocator);
    }

    fn currentPosition(self: *GeolocationSource, requester: *const platform.Requester, reply: platform.Reply(platform.PositionResult)) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        self.current_position_calls += 1;
        const mode = self.mode;
        switch (mode) {
            .unavailable => {
                std.Io.Threaded.mutexUnlock(&self.mutex);
                const err_result: platform.PositionResult = .{ .error_code = .position_unavailable };
                reply.deliver(reply.context, &err_result);
            },
            .fixed => |pos| {
                std.Io.Threaded.mutexUnlock(&self.mutex);
                var copy = pos;
                reply.deliver(reply.context, &copy);
            },
            .pending => {
                self.pending_requests.append(self.allocator, .{
                    .request_id = requester.request_id,
                    .reply = reply,
                }) catch {
                    std.Io.Threaded.mutexUnlock(&self.mutex);
                    const err_result: platform.PositionResult = .{ .error_code = .position_unavailable };
                    reply.deliver(reply.context, &err_result);
                    return;
                };
                std.Io.Threaded.mutexUnlock(&self.mutex);
            },
        }
    }

    fn watchPosition(self: *GeolocationSource) platform.Error!platform.WatchId {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const id = self.next_watch_id;
        self.next_watch_id += 1;
        self.watches.append(self.allocator, id) catch return error.OutOfMemory;
        return .{ .id = id };
    }

    fn clearWatch(self: *GeolocationSource, id: platform.WatchId) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.watches.items, 0..) |wid, i| {
            if (wid == id.id) {
                _ = self.watches.swapRemove(i);
                return;
            }
        }
    }

    fn cancelRequest(self: *GeolocationSource, id: platform.RequestId) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        for (self.pending_requests.items, 0..) |p, i| {
            if (p.request_id == id) {
                const removed = self.pending_requests.swapRemove(i);
                std.Io.Threaded.mutexUnlock(&self.mutex);
                removed.reply.drop(removed.reply.context);
                return true;
            }
        }
        std.Io.Threaded.mutexUnlock(&self.mutex);
        return false;
    }

    fn deliverPending(self: *GeolocationSource, result: platform.PositionResult) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        var taken = self.pending_requests;
        self.pending_requests = .empty;
        std.Io.Threaded.mutexUnlock(&self.mutex);
        defer taken.deinit(self.allocator);
        var copy = result;
        for (taken.items) |p| {
            p.reply.deliver(p.reply.context, &copy);
        }
        return taken.items.len;
    }

    /// The oldest pending request's Reply, taken out: the caller completes
    /// it, as an embedder's position source may after the Browser's end.
    fn takePending(self: *GeolocationSource) ?platform.Reply(platform.PositionResult) {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (self.pending_requests.items.len == 0) return null;
        return self.pending_requests.orderedRemove(0).reply;
    }

    fn pushWatch(self: *GeolocationSource, events: platform.EventSink, result: platform.PositionResult) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        const ids = self.allocator.dupe(u64, self.watches.items) catch {
            std.Io.Threaded.mutexUnlock(&self.mutex);
            return 0;
        };
        std.Io.Threaded.mutexUnlock(&self.mutex);
        defer self.allocator.free(ids);
        for (ids) |id| {
            const event: platform.PlatformEvent = .{
                .kind = .position,
                .watch = .{ .id = id },
                .position = result,
            };
            events.post(events.context, &event);
        }
        return ids.len;
    }
};

/// A Browser's fake platform trust store (`setTrustStore`): certificates as
/// macOS's trust settings domains hold them, judged by the kit's rules - the
/// same code darwin runs over Security.framework's answers
/// (kit/curl/system_trust.zig) - so a test installs a root the way an
/// administrator or a TLS-inspecting agent does, or denies one, without
/// touching the machine's own store. Unset, the Browser's platform trust
/// store is the host's bundle file, as linux's.
const FakeTrustStore = struct {
    allocator: std.mem.Allocator,
    /// Set by `setTrustStore` (a test's control, before the Browser's first
    /// connection); OWNED.
    certificates: ?[]system_trust.CertificateTrust = null,
    /// How many times the platform was asked (systemTrustAnchors).
    calls: std.atomic.Value(u32) = .init(0),

    fn init(allocator: std.mem.Allocator) FakeTrustStore {
        return .{ .allocator = allocator };
    }

    fn set(self: *FakeTrustStore, entries: []const FakeTrustEntry) error{OutOfMemory}!void {
        self.clear();
        var certificates: std.ArrayList(system_trust.CertificateTrust) = .empty;
        errdefer {
            for (certificates.items) |*certificate| freeCertificate(self.allocator, certificate);
            certificates.deinit(self.allocator);
        }
        for (entries) |entry| {
            const index = for (certificates.items, 0..) |certificate, i| {
                if (std.mem.eql(u8, certificate.der, entry.der)) break i;
            } else blk: {
                const der = try self.allocator.dupe(u8, entry.der);
                errdefer self.allocator.free(der);
                try certificates.append(self.allocator, .{ .der = der, .self_issued = system_trust.selfIssued(der) orelse false });
                break :blk certificates.items.len - 1;
            };
            const slot = &certificates.items[index].settings[@backingInt(entry.domain)];
            if (slot.*) |old| self.allocator.free(old);
            slot.* = try self.allocator.dupe(system_trust.TrustSetting, entry.settings);
        }
        self.certificates = try certificates.toOwnedSlice(self.allocator);
    }

    fn freeCertificate(allocator: std.mem.Allocator, certificate: *system_trust.CertificateTrust) void {
        allocator.free(certificate.der);
        for (certificate.settings) |maybe| if (maybe) |settings| allocator.free(settings);
    }

    fn clear(self: *FakeTrustStore) void {
        const certificates = self.certificates orelse return;
        for (certificates) |*certificate| freeCertificate(self.allocator, certificate);
        self.allocator.free(certificates);
        self.certificates = null;
    }
};

/// One certificate's trust settings in one domain of a fake trust store
/// (`setTrustStore`). Empty settings are "always trust" - Keychain Access's
/// "Always Trust" on a root (SecTrustSettingsCopyTrustSettings' empty array).
pub const FakeTrustEntry = struct {
    /// DER.
    der: []const u8,
    domain: system_trust.Domain = .user,
    settings: []const system_trust.TrustSetting = &.{},
};

/// What this Browser's simple dialogs do (HTML 8.9.1, `runSimpleDialog`).
pub const DialogMode = enum {
    /// Dismissed at once, as headless's: the Reply is dropped inside the call.
    dismiss,
    /// Held, as a platform's native dialog the user has not answered yet: the
    /// Reply waits until a test takes it (`takeHeldDialogReply`) - which then
    /// owns it, as an embedder's dialog may outlive its Browser (the protocol
    /// lets a Reply complete after the Browser's end, section 4) - or until
    /// the Browser's platform ends, which drops it.
    hold,
};

const DialogSource = struct {
    mutex: std.Io.Mutex = .init,
    allocator: std.mem.Allocator,
    mode: DialogMode = .dismiss,
    held: std.ArrayListUnmanaged(platform.Reply(platform.DialogResult)) = .empty,
    /// Every dialog request's id, for `cancelRequest`.
    issued: std.ArrayListUnmanaged(platform.RequestId) = .empty,
    /// `cancelRequest` calls for a dialog request: a hint, which this
    /// platform only counts (a held dialog stays held).
    cancelled: usize = 0,

    fn init(allocator: std.mem.Allocator) DialogSource {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *DialogSource) void {
        for (self.held.items) |reply| reply.drop(reply.context);
        self.held.deinit(self.allocator);
        self.issued.deinit(self.allocator);
    }

    fn noteCancel(self: *DialogSource, id: platform.RequestId) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.issued.items) |issued| {
            if (issued == id) {
                self.cancelled += 1;
                return true;
            }
        }
        return false;
    }

    fn run(self: *DialogSource, id: platform.RequestId, reply: platform.Reply(platform.DialogResult)) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        self.issued.append(self.allocator, id) catch {};
        if (self.mode == .hold) {
            if (self.held.append(self.allocator, reply)) |_| {
                std.Io.Threaded.mutexUnlock(&self.mutex);
                return;
            } else |_| {}
        }
        std.Io.Threaded.mutexUnlock(&self.mutex);
        reply.drop(reply.context);
    }

    fn take(self: *DialogSource) ?platform.Reply(platform.DialogResult) {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (self.held.items.len == 0) return null;
        return self.held.orderedRemove(0);
    }

    fn count(self: *DialogSource) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.held.items.len;
    }
};

/// Clipboard requests a test holds (`setClipboardHold`), as an embedder's
/// clipboard that answers later: a held Reply is the test's once taken, and
/// one still held when the Browser's platform ends is dropped then.
const ClipboardHold = struct {
    mutex: std.Io.Mutex = .init,
    allocator: std.mem.Allocator,
    hold: bool = false,
    reads: std.ArrayListUnmanaged(platform.Reply(platform.ClipboardItems)) = .empty,
    writes: std.ArrayListUnmanaged(platform.Reply(platform.Unit)) = .empty,

    fn init(allocator: std.mem.Allocator) ClipboardHold {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *ClipboardHold) void {
        for (self.reads.items) |reply| reply.drop(reply.context);
        for (self.writes.items) |reply| reply.drop(reply.context);
        self.reads.deinit(self.allocator);
        self.writes.deinit(self.allocator);
    }

    /// Held: true. Not holding (or no room): false - the clipboard answers.
    fn holdRead(self: *ClipboardHold, reply: platform.Reply(platform.ClipboardItems)) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (!self.hold) return false;
        self.reads.append(self.allocator, reply) catch return false;
        return true;
    }

    fn holdWrite(self: *ClipboardHold, reply: platform.Reply(platform.Unit)) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (!self.hold) return false;
        self.writes.append(self.allocator, reply) catch return false;
        return true;
    }
};

extern fn crane_testing_test_name_lookups() c_uint;
extern fn crane_testing_test_name_system_lookups() c_uint;
extern fn crane_testing_set_resolver(resolver: ?*const Resolver) void;

/// getaddrinfo's type: a test's own resolver (`setResolver`).
const Resolver = fn (
    noalias node: ?[*:0]const u8,
    noalias service: ?[*:0]const u8,
    noalias hints: ?*const std.c.addrinfo,
    noalias res: *?*std.c.addrinfo,
) callconv(.c) std.c.EAI;

/// Per-Browser test state: fresh for every Browser, so nothing one test does
/// reaches the next (WebKitTestRunner's process-global mocks need a reset).
const Extra = struct {
    /// One live Browser per profile directory (kit/browser_state).
    pub const ProfileLock = posix.ProfileLock;
    /// The stores of a Browser with a profile directory (kit/browser_state):
    /// SQLite on every platform with one (the user's ruling, 2026-11-21).
    pub const persistent_store = @import("kit_sqlite");

    clipboard: memory_clipboard.Clipboard,
    /// The files a host named by path, by token (kit/posix/user_files).
    user_files: posix.user_files.Table,
    environment: environment_variables.Values,
    /// The Browser's virtual clock, when it asked for one (virtual_clock.zig).
    clock: VirtualClock,
    /// The Browser's random stream, when it has a seed (seeded_random.zig).
    random: SeededRandom,
    /// Scripted per-Browser geolocation source and permission state.
    geolocation: GeolocationSource,
    /// The Browser's simple dialogs: dismissed, or held for a test.
    dialogs: DialogSource,
    /// Clipboard requests held for a test.
    clipboard_hold: ClipboardHold,
    /// The Browser's fake platform trust store, when a test set one.
    trust_store: FakeTrustStore,
    /// The Browser's layout: a box tree per document (kit/html_layout).
    layout: html_layout.Layout,
    /// The screen `screenInfo` answers, when a test set one (null: the
    /// headless kit's). The window agent thread's, as the test that sets it.
    screen: ?platform.ScreenInfo = null,

    pub fn init(allocator: std.mem.Allocator, options: *const platform.BrowserOptions) error{OutOfMemory}!Extra {
        return .{
            .clipboard = .init(allocator),
            .user_files = .init(allocator),
            .environment = .init(allocator),
            .clock = .init(&options.platform),
            .random = .init(options.platform.random_seed),
            .geolocation = .init(allocator),
            .dialogs = .init(allocator),
            .clipboard_hold = .init(allocator),
            .trust_store = .init(allocator),
            .layout = .init(allocator),
        };
    }

    pub fn deinit(self: *Extra) void {
        self.trust_store.clear();
        self.dialogs.deinit();
        self.clipboard_hold.deinit();
        self.geolocation.deinit();
        self.clipboard.deinit();
        self.user_files.deinit();
        self.environment.deinit();
        self.layout.deinit();
    }
};

const State = browser_state.BrowserState(Extra);

fn layoutOf(browser: *platform.BrowserPlatform) *html_layout.Layout {
    return &State.of(browser).extra.layout;
}

const layout_ops = html_layout.Operations(layoutOf);

/// 6.10.3 for files a host names by path: the Browser's kit/posix token
/// table (user_files.zig). A picker's tokens would share it; there is none.
fn openUserFile(browser: *platform.BrowserPlatform, path: platform.Str, reply: platform.Reply(platform.PickedFile)) void {
    State.of(browser).extra.user_files.open(path, reply);
}

fn openUserDirectory(browser: *platform.BrowserPlatform, path: platform.Str, reply: platform.Reply(platform.PickedFiles)) void {
    State.of(browser).extra.user_files.openDirectory(path, reply);
}

fn readUserFile(browser: *platform.BrowserPlatform, file: platform.FileToken, offset: u64, length: u32, mode: platform.PickedFileReadMode, reply: platform.Reply(platform.PickedFileRead)) void {
    State.of(browser).extra.user_files.read(file, offset, length, mode, reply);
}

fn releaseUserFile(browser: *platform.BrowserPlatform, file: platform.FileToken) void {
    State.of(browser).extra.user_files.release(file);
}

/// openMediaDecoder: kit/media_decoding's, with the Browser's allocator.
fn openMedia(browser: *platform.BrowserPlatform, mime: platform.Str) platform.Error!*platform.MediaDecoder {
    if (!media_decoding_built_in) return headless.openMediaDecoder(browser, mime);
    return media_decoding.openMediaDecoder(State.of(browser).allocator, mime);
}

fn clipboardRead(browser: *platform.BrowserPlatform, requester: *const platform.Requester, types: []const platform.Str, reply: platform.Reply(platform.ClipboardItems)) void {
    _ = requester;
    const extra = &State.of(browser).extra;
    if (extra.clipboard_hold.holdRead(reply)) return;
    extra.clipboard.read(types, reply);
}

fn clipboardWrite(browser: *platform.BrowserPlatform, requester: *const platform.Requester, items: *const platform.ClipboardItems, reply: platform.Reply(platform.Unit)) void {
    const extra = &State.of(browser).extra;
    if (extra.clipboard_hold.holdWrite(reply)) return;
    // The writer's origin goes with the contents: a read reports it.
    extra.clipboard.write(requester.origin.slice(), items, reply);
}

/// The system's own domain, where a test reads it as darwin does.
// process-wide: what the fake Browsers of one test share, as macOS's roots are the process's (darwin/trust_anchors.zig); a test that sets it takes it out again
var system_roots: ?*system_trust.SystemRoots = null;

/// `certificates`, a fake store's, in the user's and the administrator's domain, with `roots` in the system's.
fn anchorsBesideRoots(allocator: std.mem.Allocator, certificates: []const system_trust.CertificateTrust, roots: []const system_trust.Listed, sink: platform.TrustAnchorSink) error{OutOfMemory}!void {
    var domains: [2]std.ArrayList(system_trust.Listed) = @splat(.empty);
    defer for (&domains) |*domain| domain.deinit(allocator);
    for (certificates) |certificate| for (&domains, certificate.settings[0..2]) |*domain, settings| {
        if (settings != null) try domain.append(allocator, .{ .der = certificate.der, .self_issued = certificate.self_issued, .settings = settings });
    };
    system_trust.anchorsOfDomains(.{ domains[0].items, domains[1].items, roots }, sink);
}

fn trustAnchorsAhead() ?platform.Thread {
    return (system_roots orelse return null).readAhead();
}

/// systemTrustAnchors: the Browser's fake trust store when a test set one
/// (`setTrustStore`), judged by the kit's rules as darwin judges macOS's;
/// otherwise the host's bundle file, as linux answers.
fn trustAnchors(allocator: std.mem.Allocator, browser: ?*platform.BrowserPlatform, sink: platform.TrustAnchorSink) void {
    if (browser) |b| {
        const store = &State.of(b).extra.trust_store;
        _ = store.calls.fetchAdd(1, .monotonic);
        if (store.certificates) |certificates| {
            const roots = system_roots orelse return system_trust.anchorsOf(certificates, sink);
            return anchorsBesideRoots(allocator, certificates, roots.get(), sink) catch {};
        }
    }
    system_trust.bundleTrustAnchors(allocator, sink);
}

pub const protocol = struct {
    pub const name = "testing";

    /// The testing platform's own per-Browser options. Step 7 adds the fake
    /// devices, the prompt policy and the console sink.
    pub const PlatformBrowserOptions = extern struct {
        /// Decision 9: an unscripted prompt grants camera and microphone (the
        /// fake devices) and denies everything else.
        grant_capture_prompts: bool = true,
        /// Opt-in deterministic execution (the approved test plan, section
        /// 5): the Browser's clock is virtual (virtual_clock.zig) - it stands
        /// still while the Browser works and moves only when its event loop
        /// is idle and a timer is due, or when a test calls `advanceClock`
        /// (Chromium's MOCK_TIME). Off, the default: real time, as every WPT
        /// run keeps (all three browsers run WPT in real time).
        virtual_clock: bool = false,
        /// The virtual clock's wall time when it starts, ms since the Unix
        /// epoch: 2026-01-01T00:00:00Z by default, so Date.now() replays too.
        virtual_clock_wall_start_ms: i64 = 1_767_225_600_000,
        /// The seed of the Browser's random stream (fillBrowserRandom), which
        /// seeds its agent's Math.random, so a run replays from it. 0, the
        /// default: no stream - the engine's and the OS's entropy, as V8's
        /// --random-seed=0.
        random_seed: u64 = 0,
    };

    pub const identity: platform.Identity = posix.identity;

    /// Crane's built-in objects and bytes pools (allocator-hardening design 4.2).
    pub const general_memory: platform.GeneralMemoryPolicy = .crane_pools;

    /// The host OS's services as darwin and linux declare them, and the test
    /// capabilities built so far.
    pub const capabilities: platform.Capabilities = blk: {
        var c = headless.capabilities;
        c.brotli = .native; // Pinned RFC 7932 codec; identical on every OS.
        // zlib's inflate for Fetch's gzip and deflate (kit/inflate/zlib.zig):
        // only where the bundled libcurl links the pinned zlib - not with
        // -Dsystem-curl, whose zlib is the system libcurl's own.
        c.deflate_decoding = if (bundled_zlib) .native else .unsupported;
        c.persistent_storage = .native;
        c.file_urls = .native;
        c.http2 = if (platform_options.http2) .native else .unsupported;
        c.resident_memory = .native;
        // The host's bundle file, or a test's fake trust settings per
        // Browser (`setTrustStore`), judged as darwin judges macOS's.
        c.system_trust_store = .emulated;
        // Reserved address space for each Browser's heap (6.11): kit/posix.
        c.address_space = .native;
        // A thread's class of service (6.4): kit/posix.
        c.thread_qos = posix.thread_qos;
        // The remote debugging transport (6.12): kit/posix's loopback
        // listener and inherited pipes.
        if (devtools_transport_built_in) c.devtools_transport = .native;
        // A process for each page (6.13): kit/posix.
        c.page_processes = .native;
        c.page_process_copies = posix.page_process_copies;
        // kit/memory_clipboard per Browser. Deviation: nothing leaves the
        // Browser and nothing another application copies arrives.
        c.clipboard = .emulated;
        // Simple dialogs per Browser (DialogSource): dismissed at once, as
        // headless's answer is, unless a test holds them (`setDialogMode`).
        // Deviation: no dialog is shown.
        c.simple_dialogs = .emulated;
        // kit/posix/user_files per Browser: the files a host names by path
        // (userFile, userDirectory - a remote end's DOM.setFileInputFiles),
        // read through their tokens. Deviation: no picker - showFilePicker
        // answers none chosen (kit/headless), so an input's picker is
        // dismissed with `cancel`, and only host-chosen files are selected.
        c.file_picker = .emulated;
        // kit/image_decoding, compiled in: PNG, BMP, GIF, JPEG, WebP, AVIF and SVG.
        c.image_decoding = .native;
        // kit/image_encoding, compiled in: PNG.
        if (image_encoding_built_in) c.image_encoding = .native;
        // kit/media_decoding, compiled in: WAV linear PCM (D4).
        if (media_decoding_built_in) c.media_decoding = .native;
        // kit/sfnt (decision 20): web fonts in Zig, and fixed default,
        // installed and system faces, so no answer depends on the machine.
        c.font_decoding = .native;
        // It is asked, and has none, so that no answer depends on the machine.
        c.font_fallback = .emulated;
        // layout: Crane never computes a box itself (D3, the user 2026-11-09
        // 22:21 UTC: geometry is a read on the compiled-in platform's
        // renderer) - kit/html_layout's below.
        // HTML's PDF viewer supported (the user, 2026-11-14: on in Crane's
        // default platforms, as in Chrome, Firefox and Safari): a PDF in a
        // navigable is the inline PDF viewer document Crane makes; drawing it
        // is the renderer's (6.9), and an embedder without one builds with
        // -Dplatform-without=pdf_viewer.
        c.pdf_viewer = .native;
        c.downloads = .native;
        // The gamepads that the embedder supplies (kit/browser_state; GitHub #276). Deviation: none of the system's own.
        c.gamepad = .emulated;
        // The HTML headless renderer's approximate layout (kit/html_layout,
        // GitHub #511; the user, 2026-12-15: on everywhere). Deviations: an
        // approximation - block and inline layout with per-face advance
        // tables (no shaping), flex, grid, floats, positioning and tables
        // approximated, no scrolling or transforms yet (geo-design 5, 6).
        c.layout = .emulated;
        // Scripted per-Browser geolocation source & permission policy (lane geo1).
        // Default: unavailable / ungoverned (matching headless darwin/linux).
        c.geolocation = .emulated;
        c.os_permissions = .emulated;
        break :blk c;
    };

    pub const createBrotliDecoder = brotli.createBrotliDecoder;
    pub const decompressBrotli = brotli.decompressBrotli;
    pub const destroyBrotliDecoder = brotli.destroyBrotliDecoder;
    pub const createBrotliEncoder = brotli.createBrotliEncoder;
    pub const compressBrotli = brotli.compressBrotli;
    pub const destroyBrotliEncoder = brotli.destroyBrotliEncoder;
    pub const createDeflateDecoder = if (bundled_zlib) inflate.zlib_inflate.createDeflateDecoder else headless.createDeflateDecoder;
    pub const decompressDeflate = if (bundled_zlib) inflate.zlib_inflate.decompressDeflate else headless.decompressDeflate;
    pub const destroyDeflateDecoder = if (bundled_zlib) inflate.zlib_inflate.destroyDeflateDecoder else headless.destroyDeflateDecoder;
    pub const createBrowserPlatform = State.create;
    pub const destroyBrowserPlatform = State.destroy;
    pub const initializeBeforeThreadCreation = posix.initializeBeforeThreadCreation;
    pub const initializePlatform = posix.initializePlatform;
    pub const deinitializePlatform = posix.deinitializePlatform;
    pub const endProcess = posix.endProcess;
    pub const defaultDataDirectory = posix.defaultDataDirectory;
    pub const defaultLogDirectory = posix.defaultLogDirectory;
    pub const defaultConfigDirectory = posix.defaultConfigDirectory;
    pub const preferredLanguages = posix.preferredLanguages;
    pub const defaultTimeZone = posix.defaultTimeZone;
    pub const localDateTime = posix.localDateTime;
    pub const logicalProcessorCount = posix.logicalProcessorCount;
    pub const deviceMemoryGiB = posix.deviceMemoryGiB;
    pub const residentMemory = posix.residentMemory;
    pub const releaseFreeMemory = posix.releaseFreeMemory;
    pub const monotonicNow = posix.monotonicNow;
    pub const wallNow = posix.wallNow;
    pub const sleepThread = posix.sleepThread;
    pub const fillRandom = posix.fillRandom;

    /// The Browser's virtual clock when it asked for one, else the OS's.
    pub fn browserClock(browser: *platform.BrowserPlatform) platform.BrowserClock {
        return State.of(browser).extra.clock.browserClock();
    }

    /// Test control: move a virtual-clock Browser's clock `nanoseconds` on
    /// (Chromium's FastForwardBy, without running what came due: the test
    /// turns the Browser's event loop next). Nothing for a real-clock one.
    pub fn advanceClock(browser: *platform.BrowserPlatform, nanoseconds: u64) void {
        State.of(browser).extra.clock.advance(nanoseconds);
    }

    /// Test control: post `event` to the Browser's EventSink on the calling
    /// thread, as a platform's observer does (docs/platform-protocol.md 7).
    /// The testing platform has no OS observer of its own - no machine's
    /// state reaches a test - so a test that wants an event posts it.
    /// The kit's trust settings rules (kit/curl/system_trust.zig), which
    /// darwin and the fake trust store judge certificates with.
    pub const TrustSetting = system_trust.TrustSetting;
    pub const TrustResult = system_trust.Result;
    pub const TrustStatus = system_trust.Status;
    pub const TrustDomain = system_trust.Domain;
    pub const CertificateTrust = system_trust.CertificateTrust;
    pub const TrustEntry = FakeTrustEntry;
    pub const trust_key_use_signature = system_trust.key_use_signature;
    pub const trust_key_use_sign_cert = system_trust.key_use_sign_cert;
    pub const trust_key_use_any = system_trust.key_use_any;

    /// What a certificate's trust settings in one domain make it.
    pub fn trustSettingsStatus(settings: []const TrustSetting, self_issued: bool) TrustStatus {
        return system_trust.statusOf(settings, self_issued);
    }

    /// What its settings across the domains make it (user, admin, system).
    pub fn trustStatusAcrossDomains(certificate: CertificateTrust) TrustStatus {
        return system_trust.statusAcrossDomains(certificate);
    }

    /// Whether the certificate `der` is self-issued (null: not a certificate).
    pub fn certificateSelfIssued(der: []const u8) ?bool {
        return system_trust.selfIssued(der);
    }

    /// Install `entries` as the Browser's platform trust store, in place of
    /// the host's bundle - before the Browser's first connection, which
    /// reads it (its trust store parses once).
    pub fn setTrustStore(browser: *platform.BrowserPlatform, entries: []const TrustEntry) error{OutOfMemory}!void {
        try State.of(browser).extra.trust_store.set(entries);
    }

    pub const SystemRoots = system_trust.SystemRoots;
    pub const ListedCertificate = system_trust.Listed;

    /// The system's own roots, beside every Browser's fake trust store; null puts none there again. A test that sets some takes them out.
    pub fn setSystemRoots(roots: ?*SystemRoots) void {
        system_roots = roots;
    }

    /// How many times the Browser's platform trust store was asked for its
    /// anchors (systemTrustAnchors).
    pub fn trustAnchorCalls(browser: *platform.BrowserPlatform) u32 {
        return State.of(browser).extra.trust_store.calls.load(.monotonic);
    }

    /// Test control: what `userPreferences` answers from now on - a user's
    /// change of their system's settings; a test posts the platform's
    /// `preferences_changed` event too, as a platform does (GitHub #598).
    pub fn setUserPreferences(browser: *platform.BrowserPlatform, preferences: platform.UserPreferences) void {
        State.of(browser).preferences = preferences;
    }

    /// The process's host lookups of names under .test so far, and those of
    /// them the machine's resolver was asked (host_lookup.c, GitHub #734). A
    /// test compares two readings: the counts are the process's.
    pub fn testNameLookups() struct { asked: u32, sent_to_system: u32 } {
        return .{ .asked = crane_testing_test_name_lookups(), .sent_to_system = crane_testing_test_name_system_lookups() };
    }

    /// The process's host lookups all go to `resolver`; null puts the
    /// platform's own answers back. A test that sets one takes it out again.
    pub fn setResolver(resolver: ?*const Resolver) void {
        crane_testing_set_resolver(resolver);
    }

    pub fn postEvent(browser: *platform.BrowserPlatform, event: *const platform.PlatformEvent) void {
        const events = State.of(browser).events;
        events.post(events.context, event);
    }

    /// Test control: platform.defaultLogDirectory's rule for an OS, a home
    /// and an $XDG_STATE_HOME given here rather than read from this
    /// process's environment (kit/posix/root.zig logDirectoryFor). OWNED.
    pub fn logDirectoryFor(allocator: std.mem.Allocator, directory: platform.DataDirectoryName, os: std.Target.Os.Tag, home: ?[]const u8, xdg_state_home: ?[]const u8) platform.Error!?[]u8 {
        return posix.logDirectoryFor(allocator, directory, os, home, xdg_state_home);
    }

    /// Test control: how many trusted certificates the host's own requests
    /// (hostRequestBlocking) read from systemTrustAnchors for no Browser
    /// (kit/curl host_request.zig).
    pub fn hostTrustAnchorCount(allocator: std.mem.Allocator) usize {
        return curl.hostTrustAnchorCount(allocator);
    }

    /// Test control: platform.defaultConfigDirectory's rule for an OS, a
    /// home and an $XDG_CONFIG_HOME, not this process's environment
    /// (kit/posix/root.zig configDirectoryFor). OWNED.
    pub fn configDirectoryFor(allocator: std.mem.Allocator, directory: platform.DataDirectoryName, os: std.Target.Os.Tag, home: ?[]const u8, xdg_config_home: ?[]const u8) platform.Error!?[]u8 {
        return posix.configDirectoryFor(allocator, directory, os, home, xdg_config_home);
    }

    /// Test control: the memory-pressure level the linux platform's observer
    /// reads from a /proc/meminfo with this text (kit/posix/meminfo.zig), or
    /// null when the text does not say. The rule is a pure function, the
    /// same on every OS.
    pub fn memoryPressureLevelOfMeminfo(text: []const u8) ?platform.MemoryPressureLevel {
        return posix.meminfo.levelOf(text);
    }

    /// Test control: the level that observer reads for a process whose
    /// machine's /proc/meminfo has this text and whose cgroup's memory files
    /// have these (each null when the file is not there): the higher of the
    /// machine's and the cgroup's, WebKit's rule (kit/posix/meminfo.zig).
    /// Null when the meminfo does not say.
    pub fn memoryPressureLevelOfMeminfoAndCgroup(text: []const u8, cgroup: posix.meminfo.CgroupFiles) ?platform.MemoryPressureLevel {
        return posix.meminfo.levelWithCgroup(text, cgroup);
    }

    /// Test control: the path of the cgroup whose memory files that
    /// observer reads, from the text of a /proc/self/cgroup (a slice of
    /// it), or null when it names none.
    pub fn memoryPressureCgroupPath(text: []const u8) ?[]const u8 {
        return posix.meminfo.cgroupPath(text);
    }

    /// Test control: what the cgroup `path` and those above it allow, their files being under `root`.
    pub fn containerAllows(root: []const u8, path: []const u8) posix.meminfo.Allowed {
        return posix.meminfo.containerAllows(root, path);
    }

    /// The seeded Browser's stream, else none.
    pub fn fillBrowserRandom(browser: *platform.BrowserPlatform, bytes: []u8) bool {
        return State.of(browser).extra.random.fill(bytes);
    }
    pub const spawnThread = posix.spawnThread;
    pub const joinThread = posix.joinThread;
    pub const detachThread = posix.detachThread;
    pub const currentThreadToken = posix.currentThreadToken;
    pub const currentProcessNumber = posix.currentProcessNumber;
    pub const attachSignalStack = posix.attachSignalStack;
    pub const detachSignalStack = posix.detachSignalStack;
    // 6.11 Address space: kit/posix's, which takes this OS's own path
    // (darwin: a VM tag per label, MADV_FREE_REUSABLE / MADV_FREE_REUSE;
    // Linux: VMA names, MADV_NOHUGEPAGE on the node cage, mprotect-only
    // commit), chosen by the target it is built for.
    pub const pageSize = posix.pageSize;
    pub const reserveAddressSpace = posix.reserveAddressSpace;
    pub const labelAddressSpace = posix.labelAddressSpace;
    pub const commitPages = posix.commitPages;
    pub const decommitPages = posix.decommitPages;
    pub const protectPages = posix.protectPages;
    pub const releaseAddressSpace = posix.releaseAddressSpace;
    pub const makeDirectoryPath = posix.makeDirectoryPath;
    pub const readFile = posix.readFile;
    pub const writeFileAtomic = posix.writeFileAtomic;
    pub const writeFilePrivate = posix.writeFilePrivate;
    pub const readFilePrivate = posix.readFilePrivate;
    pub const realPath = posix.realPath;
    pub const tempDirectory = posix.tempDirectory;
    pub const createFile = posix.createFile;
    pub const createUnnamedFile = posix.createUnnamedFile;
    pub const appendToFile = posix.appendToFile;
    pub const closeFile = posix.closeFile;
    pub const openFile = posix.openFile;
    pub const readFileAt = posix.readFileAt;
    pub const writeFileAt = posix.writeFileAt;
    pub const resizeFile = posix.resizeFile;
    pub const syncFile = posix.syncFile;
    pub const renameFile = posix.renameFile;
    pub const makePrivateDirectory = posix.makePrivateDirectory;
    pub const deleteFile = posix.deleteFile;
    pub const deleteTree = posix.deleteTree;
    pub const fileInfo = posix.fileInfo;
    pub const listDirectory = posix.listDirectory;
    pub const volumeSpace = posix.volumeSpace;
    pub const openStore = State.openStore;
    pub const closeStore = State.closeStore;
    pub const deleteStore = State.deleteStore;
    pub const beginTransaction = State.beginTransaction;
    pub const commitTransaction = State.commitTransaction;
    pub const abortTransaction = State.abortTransaction;
    pub const storeGet = State.storeGet;
    pub const storePut = State.storePut;
    pub const storeDelete = State.storeDelete;
    pub const storeDeleteRange = State.storeDeleteRange;
    pub const openCursor = State.openCursor;
    pub const cursorNext = State.cursorNext;
    pub const closeCursor = State.closeCursor;
    pub const compactStore = State.compactStore;
    pub const storeSize = State.storeSize;
    /// The host's own requests reach loopback servers only: a test's own
    /// server answers them (tests/cli/cli3_crash_report_test.zig), and no
    /// unit test touches the network. Anything else fails as unreachable.
    pub fn hostRequestBlocking(allocator: std.mem.Allocator, request: *const platform.HostRequest) platform.HostRequestError!u16 {
        if (!isLoopbackUrl(request.url)) return error.ConnectFailed;
        return curl.hostRequestBlocking(allocator, request);
    }
    pub const createEventLoopPort = curl.createEventLoopPort;
    pub const destroyEventLoopPort = curl.destroyEventLoopPort;
    pub const pollEventLoopPort = curl.pollEventLoopPort;
    pub const waitEventLoopPort = curl.waitEventLoopPort;
    pub const wakeEventLoopPort = curl.wakeEventLoopPort;
    pub const startTransfer = curl.startTransfer;
    pub const cancelTransfer = curl.cancelTransfer;
    pub const pauseTransfer = curl.pauseTransfer;
    pub const resumeTransfer = curl.resumeTransfer;
    pub const systemTrustAnchors = trustAnchors;
    pub const readTrustAnchorsAhead = trustAnchorsAhead;
    pub const openWebSocket = curl.openWebSocket;
    pub const pollWebSocketHandshake = curl.pollWebSocketHandshake;
    pub const webSocketHandshakeText = curl.webSocketHandshakeText;
    pub const receiveWebSocketFrame = curl.receiveWebSocketFrame;
    pub const webSocketWaits = curl.webSocketWaits;
    pub const sendWebSocketFrame = curl.sendWebSocketFrame;
    pub const closeWebSocket = curl.closeWebSocket;
    pub const releaseWebSocket = curl.releaseWebSocket;
    pub const digest = crypto.digest;
    pub const hmacSign = crypto.hmacSign;
    pub const hmacVerify = crypto.hmacVerify;
    pub const hkdf = crypto.hkdf;
    pub const pbkdf2 = crypto.pbkdf2;
    pub const aesEncrypt = crypto.aesEncrypt;
    pub const aesDecrypt = crypto.aesDecrypt;
    pub const ecGenerate = crypto.ecGenerate;
    pub const ecPublicKey = crypto.ecPublicKey;
    pub const ecValidatePublic = crypto.ecValidatePublic;
    pub const ecdsaSign = crypto.ecdsaSign;
    pub const ecdsaVerify = crypto.ecdsaVerify;
    pub const ecdhDerive = crypto.ecdhDerive;
    pub const okpPublicKey = crypto.okpPublicKey;
    pub const ed25519Sign = crypto.ed25519Sign;
    pub const ed25519Verify = crypto.ed25519Verify;
    pub const x25519Derive = crypto.x25519Derive;
    pub const rsaGenerate = crypto.rsaGenerate;
    pub const rsaPublicKey = crypto.rsaPublicKey;
    pub const rsaSign = crypto.rsaSign;
    pub const rsaVerify = crypto.rsaVerify;
    pub const rsaEncrypt = crypto.rsaEncrypt;
    pub const rsaDecrypt = crypto.rsaDecrypt;
    pub const layoutBox = layout_ops.layoutBox;
    pub const boxSize = layout_ops.boxSize;
    pub const currentLayout = layout_ops.currentLayout;
    pub const noteFallbacks = layout_ops.noteFallbacks;
    pub const layoutStands = layout_ops.layoutStands;
    pub const contentBox = layout_ops.contentBox;
    pub const usedBox = layout_ops.usedBox;
    pub const gridTracks = layout_ops.gridTracks;
    pub const clipAround = layout_ops.clipAround;
    pub const textPlace = layout_ops.textPlace;
    pub const textRects = layout_ops.textRects;
    pub const textBoxes = layout_ops.textBoxes;
    pub const lineEnds = layout_ops.lineEnds;
    pub const displayList = layout_ops.displayList;
    pub const elementList = layout_ops.elementList;
    pub const paintPlaces = layout_ops.paintPlaces;
    pub const boxPieces = layout_ops.boxPieces;
    pub const printList = layout_ops.printList;
    pub const textMetrics = layout_ops.textMetrics;
    pub const measureText = layout_ops.measureText;
    pub const textInk = layout_ops.textInk;
    pub const textGlyphs = layout_ops.textGlyphs;
    pub const withLetterWriter = layout_ops.withLetterWriter;
    pub const clientRects = layout_ops.clientRects;
    pub const mapRect = layout_ops.mapRect;
    pub const stickyBoxes = layout_ops.stickyBoxes;
    pub const scrollPosition = layout_ops.scrollPosition;
    pub const lastScrollPosition = layout_ops.lastScrollPosition;
    pub const setScrollPosition = layout_ops.setScrollPosition;
    pub const scrollRange = layout_ops.scrollRange;
    pub const hitTest = layout_ops.hitTest;
    pub const isRendered = layout_ops.isRendered;
    pub const renderedText = layout_ops.renderedText;
    pub const viewport = headless.viewport;

    pub fn cssEnvironmentVariable(browser: *platform.BrowserPlatform, tab: platform.TabId, variable: platform.CssEnvironmentVariable, x: u32, y: u32) ?f64 {
        return State.of(browser).extra.environment.get(browser, tab, variable, x, y);
    }

    pub fn cssEnvironmentRevision(browser: *platform.BrowserPlatform, tab: platform.TabId) u64 {
        _ = tab;
        return State.of(browser).extra.environment.revision.load(.acquire);
    }

    /// Test control: change this Browser's value (null makes it undefined).
    /// The reserved tab argument is ignored until recipes step 7.
    pub fn setCssEnvironmentVariable(browser: *platform.BrowserPlatform, tab: platform.TabId, variable: platform.CssEnvironmentVariable, x: u32, y: u32, value: ?f64) error{OutOfMemory}!void {
        try State.of(browser).extra.environment.set(browser, tab, variable, x, y, value);
        // The environment is this platform's input: its layouts compare
        // their revisions, which read it, at their next read (protocol
        // cssEnvironmentRevision; GitHub #585).
        State.of(browser).extra.layout.inputsMoved();
    }

    pub const invalidateLayout = layout_ops.invalidateLayout;
    pub const forceLayout = layout_ops.forceLayout;
    pub const setLayoutSource = layout_ops.setLayoutSource;
    pub const discardLayout = layout_ops.discardLayout;
    pub const releaseLayouts = layout_ops.releaseLayouts;

    pub fn platformPermissionState(browser: *platform.BrowserPlatform, requester: *const platform.Requester, descriptor: *const platform.PermissionDescriptor) platform.PlatformPermission {
        _ = requester;
        if (descriptor.name == .geolocation) {
            const geo = &State.of(browser).extra.geolocation;
            std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
            const perm = geo.permission;
            std.Io.Threaded.mutexUnlock(&geo.mutex);
            if (perm) |state| return .{ .governed = true, .state = state };
        }
        return .{ .governed = false, .state = .prompt };
    }

    pub const requestPermission = headless.requestPermission;

    pub fn cancelRequest(browser: *platform.BrowserPlatform, id: platform.RequestId) void {
        const extra = &State.of(browser).extra;
        if (extra.geolocation.cancelRequest(id)) return;
        if (extra.dialogs.noteCancel(id)) return;
        headless.cancelRequest(browser, id);
    }
    pub fn runSimpleDialog(browser: *platform.BrowserPlatform, requester: *const platform.Requester, request: *const platform.DialogRequest, reply: platform.Reply(platform.DialogResult)) void {
        _ = request;
        State.of(browser).extra.dialogs.run(requester.request_id, reply);
    }

    /// Test control: what this Browser's simple dialogs do.
    pub fn setDialogMode(browser: *platform.BrowserPlatform, mode: DialogMode) void {
        const dialogs = &State.of(browser).extra.dialogs;
        std.Io.Threaded.mutexLockUncancelable(&dialogs.mutex);
        defer std.Io.Threaded.mutexUnlock(&dialogs.mutex);
        dialogs.mode = mode;
    }

    /// Test control: hold this Browser's clipboard reads and writes (true) or
    /// answer them at once from its memory clipboard (false, the default).
    pub fn setClipboardHold(browser: *platform.BrowserPlatform, hold: bool) void {
        const held = &State.of(browser).extra.clipboard_hold;
        std.Io.Threaded.mutexLockUncancelable(&held.mutex);
        defer std.Io.Threaded.mutexUnlock(&held.mutex);
        held.hold = hold;
    }

    /// Test control: the oldest held clipboard read's Reply, now the caller's
    /// to complete - once, any time, after the Browser's end included.
    pub fn takeHeldClipboardRead(browser: *platform.BrowserPlatform) ?platform.Reply(platform.ClipboardItems) {
        const held = &State.of(browser).extra.clipboard_hold;
        std.Io.Threaded.mutexLockUncancelable(&held.mutex);
        defer std.Io.Threaded.mutexUnlock(&held.mutex);
        if (held.reads.items.len == 0) return null;
        return held.reads.orderedRemove(0);
    }

    /// Test control: the oldest held clipboard write's Reply, as
    /// `takeHeldClipboardRead`.
    pub fn takeHeldClipboardWrite(browser: *platform.BrowserPlatform) ?platform.Reply(platform.Unit) {
        const held = &State.of(browser).extra.clipboard_hold;
        std.Io.Threaded.mutexLockUncancelable(&held.mutex);
        defer std.Io.Threaded.mutexUnlock(&held.mutex);
        if (held.writes.items.len == 0) return null;
        return held.writes.orderedRemove(0);
    }

    /// Test control: the `cancelRequest` hints this Browser's platform got
    /// for its dialogs. Any thread.
    pub fn dialogCancelCount(browser: *platform.BrowserPlatform) usize {
        const dialogs = &State.of(browser).extra.dialogs;
        std.Io.Threaded.mutexLockUncancelable(&dialogs.mutex);
        defer std.Io.Threaded.mutexUnlock(&dialogs.mutex);
        return dialogs.cancelled;
    }

    /// Test control: the dialogs this Browser's platform holds. Any thread.
    pub fn heldDialogCount(browser: *platform.BrowserPlatform) usize {
        return State.of(browser).extra.dialogs.count();
    }

    /// Test control: the oldest held dialog's Reply, now the caller's to
    /// complete - exactly once, any time, after the Browser's end included -
    /// as an embedder's native dialog. Null with none held. Any thread.
    pub fn takeHeldDialogReply(browser: *platform.BrowserPlatform) ?platform.Reply(platform.DialogResult) {
        return State.of(browser).extra.dialogs.take();
    }
    pub const printDocument = headless.printDocument;
    pub const createTopLevelTraversable = headless.createTopLevelTraversable;
    pub const traversableChanged = headless.traversableChanged;
    pub const windowRect = headless.windowRect;
    pub const requestWindowRect = headless.requestWindowRect;
    pub const printConsoleMessage = headless.printConsoleMessage;
    pub const showFilePicker = headless.showFilePicker;
    pub const readPickedFile = readUserFile;
    pub const releasePickedFile = releaseUserFile;
    pub const userFile = openUserFile;
    pub const userDirectory = openUserDirectory;
    pub const primaryScreen = headless.primaryScreen;
    pub fn screenInfo(browser: *platform.BrowserPlatform) platform.ScreenInfo {
        return State.of(browser).extra.screen orelse headless.screenInfo(browser);
    }

    /// Test control: what `screenInfo` answers from now on (null: the
    /// headless kit's again) - a screen change, which a platform also posts
    /// as `screen_changed` (GitHub #598).
    pub fn setScreenInfo(browser: *platform.BrowserPlatform, screen: ?platform.ScreenInfo) void {
        State.of(browser).extra.screen = screen;
    }
    pub const isOnline = headless.isOnline;
    pub const userPreferences = State.userPreferences;
    pub const systemVisibility = headless.systemVisibility;
    pub const displayRefreshInterval = headless.displayRefreshInterval;
    pub const screenDetails = headless.screenDetails;
    pub const mediaCanPlayType = media_decoding.mediaCanPlayType;
    pub const openMediaDecoder = openMedia;
    pub const pushMediaData = media_decoding.pushMediaData;
    pub const mediaVideoSize = media_decoding.mediaVideoSize;
    pub const closeMediaDecoder = media_decoding.closeMediaDecoder;
    pub const imageMimeTypeSupported = image_decoding.imageMimeTypeSupported;
    pub const decodeImage = image_decoding.decodeImage;
    pub const decodeImageMetadata = image_decoding.decodeImageMetadata;
    pub const imageEncodingMimeTypeSupported = image_encoding.imageEncodingMimeTypeSupported;
    pub const encodeImage = image_encoding.encodeImage;
    pub const decodeFont = fonts.decodeFont;
    pub const openTypeFont = fonts.openTypeFont;
    pub const genericFontFace = fonts.genericFontFace;
    pub const installedFontFace = fonts.installedFontFace;
    pub const localFontFace = fonts.localFontFace;
    pub const localFontFile = fonts.localFontFile;
    pub const systemFont = fonts.systemFont;
    pub const fallbackFont = fonts.fallbackFont;
    pub const mediaDecodingInfo = headless.mediaDecodingInfo;
    pub const openCodec = headless.openCodec;
    pub const codecInput = headless.codecInput;
    pub const codecFlush = headless.codecFlush;
    pub const closeCodec = headless.closeCodec;
    pub const requestKeySystemAccess = headless.requestKeySystemAccess;
    pub const createKeySession = headless.createKeySession;
    pub const keySessionGenerateRequest = headless.keySessionGenerateRequest;
    pub const keySessionUpdate = headless.keySessionUpdate;
    pub const closeKeySession = headless.closeKeySession;
    pub const enumerateMediaDevices = headless.enumerateMediaDevices;
    pub const openCaptureSource = headless.openCaptureSource;
    pub const captureSettings = headless.captureSettings;
    pub const captureCapabilities = headless.captureCapabilities;
    pub const applyCaptureConstraints = headless.applyCaptureConstraints;
    pub const setCaptureSink = headless.setCaptureSink;
    pub const closeCaptureSource = headless.closeCaptureSource;
    pub const chooseDisplaySurface = headless.chooseDisplaySurface;
    pub const openAudioOutput = headless.openAudioOutput;
    pub const writeAudio = headless.writeAudio;
    pub const audioOutputLatency = headless.audioOutputLatency;
    pub const closeAudioOutput = headless.closeAudioOutput;
    pub const selectAudioOutput = headless.selectAudioOutput;
    pub const speechVoices = headless.speechVoices;
    pub const speak = headless.speak;
    pub const pauseSpeech = headless.pauseSpeech;
    pub const resumeSpeech = headless.resumeSpeech;
    pub const cancelSpeech = headless.cancelSpeech;
    pub const startRecognition = headless.startRecognition;
    pub const stopRecognition = headless.stopRecognition;
    pub const setMediaSession = headless.setMediaSession;
    pub const enterPictureInPicture = headless.enterPictureInPicture;
    pub const exitPictureInPicture = headless.exitPictureInPicture;
    pub const startPresentation = headless.startPresentation;
    pub const watchRemotePlaybackAvailability = headless.watchRemotePlaybackAvailability;
    pub const readClipboard = clipboardRead;
    pub const writeClipboard = clipboardWrite;
    pub const showNotification = headless.showNotification;
    pub const closeNotification = headless.closeNotification;
    pub const maxNotificationActions = headless.maxNotificationActions;
    pub const pushSubscribe = headless.pushSubscribe;
    pub const pushUnsubscribe = headless.pushUnsubscribe;
    pub const pushSubscription = headless.pushSubscription;
    pub const registerBackgroundSync = headless.registerBackgroundSync;
    pub const startBackgroundFetch = headless.startBackgroundFetch;
    pub const setAppBadge = headless.setAppBadge;
    pub const registerProtocolHandler = headless.registerProtocolHandler;
    pub const GeolocationSourceMode = GeolocationMode;

    pub fn currentPosition(browser: *platform.BrowserPlatform, requester: *const platform.Requester, options: *const platform.PositionOptions, reply: platform.Reply(platform.PositionResult)) void {
        _ = options;
        State.of(browser).extra.geolocation.currentPosition(requester, reply);
    }

    pub fn watchPosition(browser: *platform.BrowserPlatform, requester: *const platform.Requester, options: *const platform.PositionOptions) platform.Error!platform.WatchId {
        _ = requester;
        _ = options;
        return State.of(browser).extra.geolocation.watchPosition();
    }

    pub fn clearWatch(browser: *platform.BrowserPlatform, id: platform.WatchId) void {
        State.of(browser).extra.geolocation.clearWatch(id);
    }

    /// Test control: set this Browser's scripted geolocation position source mode.
    pub fn setGeolocationMode(browser: *platform.BrowserPlatform, mode: GeolocationMode) void {
        const geo = &State.of(browser).extra.geolocation;
        std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
        defer std.Io.Threaded.mutexUnlock(&geo.mutex);
        geo.mode = mode;
    }

    /// Test control: set this Browser's OS-level geolocation permission state (null = ungoverned).
    pub fn setGeolocationPermission(browser: *platform.BrowserPlatform, state: ?platform.PermissionState) void {
        const geo = &State.of(browser).extra.geolocation;
        std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
        defer std.Io.Threaded.mutexUnlock(&geo.mutex);
        geo.permission = state;
    }

    /// Test control: deliver a result to all currently pending geolocation requests.
    pub fn deliverPendingGeolocation(browser: *platform.BrowserPlatform, result: platform.PositionResult) usize {
        return State.of(browser).extra.geolocation.deliverPending(result);
    }

    /// Test control: the oldest pending single-shot request's Reply, now the
    /// caller's to complete - exactly once, any time, after the Browser's end
    /// included (platform protocol section 4). Null with none pending.
    pub fn takePendingGeolocationReply(browser: *platform.BrowserPlatform) ?platform.Reply(platform.PositionResult) {
        return State.of(browser).extra.geolocation.takePending();
    }

    /// Test control: push a position event to all active geolocation watches on this Browser.
    pub fn pushGeolocationWatch(browser: *platform.BrowserPlatform, result: platform.PositionResult) usize {
        const state = State.of(browser);
        return state.extra.geolocation.pushWatch(state.events, result);
    }

    /// Test control: number of currently active platform geolocation watches on this Browser.
    pub fn activeGeolocationWatchCount(browser: *platform.BrowserPlatform) usize {
        const geo = &State.of(browser).extra.geolocation;
        std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
        defer std.Io.Threaded.mutexUnlock(&geo.mutex);
        return geo.watches.items.len;
    }

    /// Test control: number of currently pending single-shot geolocation requests.
    pub fn pendingGeolocationRequestCount(browser: *platform.BrowserPlatform) usize {
        const geo = &State.of(browser).extra.geolocation;
        std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
        defer std.Io.Threaded.mutexUnlock(&geo.mutex);
        return geo.pending_requests.items.len;
    }

    /// Test control: how many times this Browser's layout laid a document
    /// out (kit/html_layout Layout.passes) - none until something reads
    /// geometry ([ruling geo2-28]).
    pub fn layoutPasses(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.passes;
    }

    /// Test control: the passes among `layoutPasses` that laid the whole
    /// document out (its first layout, a document-wide change, a change
    /// nothing reported) - a reported change lays out only what it reaches
    /// (kit/html_layout Layout.full_passes; GitHub #547).
    pub fn layoutFullPasses(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.full_passes;
    }

    /// Test control: a CSS environment change this platform's layout is NOT
    /// told of - the writer that forgets, which a Debug read of a layout
    /// kept clean must catch (Layout.stale_clean_reads; GitHub #585).
    pub fn setCssEnvironmentVariableUntold(browser: *platform.BrowserPlatform, tab: platform.TabId, variable: platform.CssEnvironmentVariable, x: u32, y: u32, value: ?f64) error{OutOfMemory}!void {
        try State.of(browser).extra.environment.set(browser, tab, variable, x, y, value);
    }

    /// Test control: the reads that built a box's whole metrics (layoutBox)
    /// and those that read its sizes alone (boxSize, contentBox; GitHub #585).
    pub fn layoutMetricsReads(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.metrics_reads;
    }

    pub fn layoutSizeReads(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.size_reads;
    }

    /// Test control: the geometry reads this Browser's layout answered from
    /// a layout it kept current, with no revision read (kit/html_layout
    /// Layout.clean_reads; GitHub #585).
    pub fn layoutCleanReads(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.clean_reads;
    }

    /// Test control: the clean reads whose revision had moved with no report
    /// (Layout.stale_clean_reads), counted while `setLayoutCleanCheck` says
    /// `.count`.
    pub fn layoutStaleCleanReads(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.stale_clean_reads;
    }

    /// Test control: how a clean read is checked against the revision
    /// (Layout.check_clean: Debug builds `.assert`), returning what it was.
    pub fn setLayoutCleanCheck(browser: *platform.BrowserPlatform, check: html_layout.Layout.CleanCheck) html_layout.Layout.CleanCheck {
        const layout = &State.of(browser).extra.layout;
        const was = layout.check_clean;
        layout.check_clean = check;
        return was;
    }

    /// Test control: the incremental layouts compared with a whole-document
    /// layout of the same input (Debug builds; a difference panics).
    pub fn layoutVerifications(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.verifications;
    }

    /// Test control: turn that verification on or off for this Browser's
    /// layouts, returning what it was (Debug builds verify by default): a
    /// test counting what an incremental pass ALONE reads turns it off for
    /// that read - the verification's whole-document layout reads every
    /// style inside the same pass - and puts it back with a `defer`
    /// (GitHub #586).
    pub fn setLayoutVerification(browser: *platform.BrowserPlatform, on: bool) bool {
        const layout = &State.of(browser).extra.layout;
        const was = layout.verify_incremental;
        layout.verify_incremental = on;
        return was;
    }

    /// Test control: how many times a box of this Browser's documents was
    /// laid out (not answered from its cache), over its layouts' lives.
    pub fn layoutBoxLayouts(browser: *platform.BrowserPlatform) u64 {
        var total: u64 = 0;
        for (State.of(browser).extra.layout.documents.values()) |doc| total += doc.tree.layouts;
        return total;
    }

    /// Test control: how this Browser's incremental layouts checked the
    /// styles reported to them (kit/html_layout Layout.rechecks; GitHub
    /// #637): read in full, or skipped on the source's answer that no value
    /// a box reads changed.
    pub fn layoutStyleRechecks(browser: *platform.BrowserPlatform) html_layout.Rechecks {
        return State.of(browser).extra.layout.rechecks;
    }

    /// Test control: how often the metrics of a font were asked for: never for a
    /// page that has no length in a unit of one (GitHub #1207).
    pub fn textMetricsAsked(browser: *platform.BrowserPlatform) u64 {
        return State.of(browser).extra.layout.metrics_asked;
    }

    /// Test control: how often the text of a text area or a field of this Browser
    /// was laid out (kit/html_layout control_text.zig): never for a page that asks
    /// for none of what that says (GitHub #1067).
    pub fn layoutControlTexts(browser: *platform.BrowserPlatform) u64 {
        var total: u64 = 0;
        for (State.of(browser).extra.layout.documents.values()) |doc| total += doc.control.made;
        return total;
    }

    /// Test control: how many source nodes box generation read for this
    /// Browser's documents (kit/html_layout Tree.visits), over their
    /// layouts' lives: an insertion reads the inserted node alone, not its
    /// parent's children (GitHub #584).
    pub fn layoutVisits(browser: *platform.BrowserPlatform) u64 {
        var total: u64 = 0;
        for (State.of(browser).extra.layout.documents.values()) |doc| total += doc.tree.visits;
        return total;
    }

    /// Test control: the changes Crane reported to this Browser's layout for
    /// `document` since its last layout (kit/html_layout `Report`: the node,
    /// the reason, the child), in order - what a test reads to see what the
    /// DOM and the style engine tell the layout (protocol 6.9
    /// invalidateLayout; GitHub #584). Empty for a document not laid out;
    /// valid until the next 6.9 call.
    pub fn layoutPendingReports(browser: *platform.BrowserPlatform, document: platform.LayoutNode) []const html_layout.Report {
        const doc = State.of(browser).extra.layout.documents.get(document.id) orelse return &.{};
        return doc.reports.items;
    }

    /// Test control: whether more changes were reported than the layout of `document` keeps (kit/html_layout
    /// `DocumentLayout.reports_overflowed`): `layoutPendingReports` is empty then, and the next read lays the whole document out.
    pub fn layoutReportsOverflowed(browser: *platform.BrowserPlatform, document: platform.LayoutNode) bool {
        const doc = State.of(browser).extra.layout.documents.get(document.id) orelse return false;
        return doc.reports_overflowed;
    }

    /// Test control: total calls made to `currentPosition` on this Browser.
    pub fn geolocationRequestCalls(browser: *platform.BrowserPlatform) usize {
        const geo = &State.of(browser).extra.geolocation;
        std.Io.Threaded.mutexLockUncancelable(&geo.mutex);
        defer std.Io.Threaded.mutexUnlock(&geo.mutex);
        return geo.current_position_calls;
    }
    pub const startSensor = headless.startSensor;
    pub const stopSensor = headless.stopSensor;
    pub const startDeviceOrientation = headless.startDeviceOrientation;
    pub const stopDeviceOrientation = headless.stopDeviceOrientation;
    pub const batteryStatus = headless.batteryStatus;
    pub const vibrate = headless.vibrate;
    pub const connectionInfo = headless.connectionInfo;
    pub const startPressureObserver = headless.startPressureObserver;
    pub const stopPressureObserver = headless.stopPressureObserver;
    pub const devicePosture = headless.devicePosture;
    pub const startIdleDetection = headless.startIdleDetection;
    pub const stopIdleDetection = headless.stopIdleDetection;
    pub const chooseDevice = headless.chooseDevice;
    pub const grantedDevices = headless.grantedDevices;
    pub const openDevice = headless.openDevice;
    pub const closeDevice = headless.closeDevice;
    pub const deviceRequest = headless.deviceRequest;
    pub const gamepads = State.gamepads;
    pub const supplyGamepads = State.supplyGamepads;
    pub const playGamepadEffect = State.playGamepadEffect;
    pub const stopGamepadEffect = State.stopGamepadEffect;
    pub const hearGamepadEffects = State.hearGamepadEffects;
    pub const canMakePayment = headless.canMakePayment;
    pub const showPayment = headless.showPayment;
    pub const completePayment = headless.completePayment;
    pub const abortPayment = headless.abortPayment;
    pub const createCredential = headless.createCredential;
    pub const getCredential = headless.getCredential;
    pub const platformAuthenticatorAvailable = headless.platformAuthenticatorAvailable;
    pub const requestIdentityCredential = headless.requestIdentityCredential;
    pub const canShare = headless.canShare;
    pub const share = headless.share;
    pub const contactProperties = headless.contactProperties;
    pub const selectContacts = headless.selectContacts;
    pub const requestFullscreen = headless.requestFullscreen;
    pub const exitFullscreen = headless.exitFullscreen;
    pub const requestPointerLock = headless.requestPointerLock;
    pub const exitPointerLock = headless.exitPointerLock;
    pub const lockKeys = headless.lockKeys;
    pub const unlockKeys = headless.unlockKeys;
    pub const keyboardLayoutMap = headless.keyboardLayoutMap;
    pub const requestWakeLock = headless.requestWakeLock;
    pub const releaseWakeLock = headless.releaseWakeLock;
    pub const openEyeDropper = headless.openEyeDropper;
    pub const queryLocalFonts = headless.queryLocalFonts;
    pub const showVirtualKeyboard = headless.showVirtualKeyboard;
    pub const hideVirtualKeyboard = headless.hideVirtualKeyboard;
    pub const devtoolsListen = devtools_transport.devtoolsListen;
    pub const devtoolsWakeNew = devtools_transport.devtoolsWakeNew;
    pub const devtoolsWake = devtools_transport.devtoolsWake;
    pub const devtoolsWakeClose = devtools_transport.devtoolsWakeClose;
    pub const devtoolsAccept = devtools_transport.devtoolsAccept;
    pub const devtoolsRead = devtools_transport.devtoolsRead;
    pub const devtoolsReadOrWake = devtools_transport.devtoolsReadOrWake;
    pub const devtoolsWrite = devtools_transport.devtoolsWrite;
    pub const devtoolsWriteOrWake = devtools_transport.devtoolsWriteOrWake;
    pub const devtoolsShutdown = devtools_transport.devtoolsShutdown;
    pub const devtoolsClose = devtools_transport.devtoolsClose;
    pub const devtoolsCloseListener = devtools_transport.devtoolsCloseListener;
    pub const devtoolsOpenInheritedPipe = devtools_transport.devtoolsOpenInheritedPipe;
    pub const devtoolsListenAddress = devtools_transport.devtoolsListenAddress;
    pub const devtoolsTlsServerNew = devtools_transport.devtoolsTlsServerNew;
    pub const devtoolsTlsServerClose = devtools_transport.devtoolsTlsServerClose;
    pub const devtoolsTlsAccept = devtools_transport.devtoolsTlsAccept;
    pub const devtoolsTlsRead = devtools_transport.devtoolsTlsRead;
    pub const devtoolsTlsWrite = devtools_transport.devtoolsTlsWrite;
    pub const devtoolsTlsClose = devtools_transport.devtoolsTlsClose;
    pub const startPageProcess = posix.startPageProcess;
    pub const startDrivenBrowser = posix.startDrivenBrowser;
    pub const holdOwnProgram = posix.holdOwnProgram;
    pub const letOwnProgramGo = posix.letOwnProgramGo;
    pub const pageProcessRoom = posix.pageProcessRoom;
    pub const inheritedPageChannel = posix.inheritedPageChannel;
    pub const copyPageProcess = posix.copyPageProcess;
    pub const waitForPageCopy = posix.waitForPageCopy;
    pub const copyThisProcess = posix.copyThisProcess;
    pub const waitPageProcess = posix.waitPageProcess;
    pub const killPageProcess = posix.killPageProcess;
    pub const newPageChannelPair = posix.newPageChannelPair;
    pub const pageChannelRead = posix.pageChannelRead;
    pub const pageChannelWrite = posix.pageChannelWrite;
    pub const pageChannelShutdown = posix.pageChannelShutdown;
    pub const pageChannelClose = posix.pageChannelClose;
};

// The adapter's own tests, for src-platform_adapter (build.zig; lane core1):
// Zig collects a file's test blocks only when something analyzes its import.
test {
    _ = @import("seeded_random.zig");
}

/// Whether `url` names a loopback host: http(s)://127.0.0.1, [::1] or
/// localhost, with any port and path.
fn isLoopbackUrl(url: []const u8) bool {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return false;
    const rest = url[scheme_end + 3 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    const host_port = if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| authority[at + 1 ..] else authority;
    for ([_][]const u8{ "127.0.0.1", "[::1]", "localhost" }) |host| {
        if (std.mem.eql(u8, host_port, host)) return true;
        if (host_port.len > host.len and std.mem.startsWith(u8, host_port, host) and host_port[host.len] == ':') return true;
    }
    return false;
}
