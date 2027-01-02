//! Crane's platform protocol: module `platform`.
//!
//! Everything platform-specific - the OS services Crane needs on every target
//! and the capabilities a browser offers pages - is reached through this one
//! module, bound at build time to one platform implementation, as the
//! JavaScript engine is (docs/engine-protocol.md). The signatures and doc
//! comments here ARE the contract; docs/platform-protocol.md summarises it and
//! never overrides it. Consumers write:
//!
//!     const platform = @import("platform");
//!     const start = platform.monotonicNow();
//!
//! Dispatch is static. build.zig binds `platform_impl` to the platform
//! `-Dplatform=` (or `-Dplatform-module=`) selects, whose root declares
//! `pub const protocol`; each operation below is an inline function whose body
//! calls that namespace's function of the same name, so a call site compiles
//! to a direct call: no table, no optional unwrap, no run-time host object.
//!
//! The contract is checked at compile time whenever this module is used (the
//! `comptime` block at the end). Every public inline function here is an
//! operation, and the implementation must declare a function of the same name
//! with exactly the same parameter and return types - every operation,
//! including those gated on a capability it lacks (kit/headless answers those;
//! the gate keeps them from being called). It must also declare `name`,
//! `capabilities`, `identity`, `general_memory` and `PlatformBrowserOptions`
//! (contract 1.3). A missing or mis-typed declaration is a compile error in
//! this file that names it, whether or not anything calls it
//! (docs/lessons/architecture-a-forwarding-facade-checks-only-what-gets-called.md).
//!
//! Capabilities are tri-state and comptime-known: `.native`, `.emulated` (with
//! its deviations listed at the platform's constant) or `.unsupported` (Crane
//! takes the spec's unsupported path). `-Dplatform-without=<capability>,...`
//! forces a capability `.unsupported` whatever the platform declares. A gated
//! operation compiles only inside a check, and the `else` is the spec's
//! unsupported path:
//!
//!     if (platform.capabilities.geolocation != .unsupported) {
//!         platform.currentPosition(browser, &requester, &options, reply);
//!     } else {
//!         // Geolocation: POSITION_UNAVAILABLE to the error callback.
//!     }
//!
//! so an unsupported capability compiles out on both sides.
//!
//! `platform` is a LEAF: it imports only std, `platform_impl` and
//! `platform_options` (this graph's -Dplatform-* choices) - and, until the
//! TRANSITIONAL section near the end goes, the `clock` bridge. Its types are its
//! own; fetch, storage, webcrypto, html and the impls convert at their edge.
//! Everything that crosses is C-representable (contract 1.4): records are
//! `extern struct`s, enums have explicit integer tags, strings are `Str` and
//! byte runs `Bytes`, callbacks are `callconv(.c)` with a context pointer.
//! Error unions, optionals and slices appear only at the Zig surface.
//!
//! Status: platform protocol step 0 (docs/platform-protocol-recipes.md). Every
//! operation of the contract is declared and checked; the built-in platforms
//! implement today's behaviour or alias kit/headless. Nothing outside
//! src/platform/ calls it yet - step 1 moves the first callers.

const std = @import("std");
/// What is seen of a page, as a list of commands (src/picture/display_list): `displayList` writes one.
pub const display_list = @import("display_list");
const calculation = @import("calculation");
const impl = @import("platform_impl").protocol;
const platform_options = @import("platform_options");

/// The bound implementation itself, for surfaces only one platform has (the
/// testing platform's control surface, contract section 9). Code that uses it
/// compiles on that platform only, so only tests/ may use it; lint-platform
/// counts `platform.adapter` anywhere else.
pub const adapter = impl;

// ============================================================================
// 2. Types and ownership
// ============================================================================

/// A borrowed or owned UTF-8 string: pointer and length. BORROWED for the call
/// unless an operation says it returns one OWNED (then allocated with the
/// allocator passed in).
pub const Str = extern struct {
    ptr: [*]const u8 = "".ptr,
    len: usize = 0,

    pub const empty: Str = .{};

    pub fn from(text: []const u8) Str {
        return .{ .ptr = text.ptr, .len = text.len };
    }

    pub fn slice(self: Str) []const u8 {
        return self.ptr[0..self.len];
    }
};

/// A borrowed or owned run of bytes: pointer and length (the rules of `Str`).
pub const Bytes = extern struct {
    ptr: [*]const u8 = "".ptr,
    len: usize = 0,

    pub const empty: Bytes = .{};

    pub fn from(bytes: []const u8) Bytes {
        return .{ .ptr = bytes.ptr, .len = bytes.len };
    }

    pub fn slice(self: Bytes) []const u8 {
        return self.ptr[0..self.len];
    }
};

/// A list of strings, BORROWED like `Str`.
pub const StrList = extern struct {
    ptr: [*]const Str = &[_]Str{},
    len: usize = 0,

    pub fn from(items: []const Str) StrList {
        return .{ .ptr = items.ptr, .len = items.len };
    }

    pub fn slice(self: StrList) []const Str {
        return self.ptr[0..self.len];
    }
};

/// A time on the monotonic clock, arbitrary origin: HR-Time 2.1's monotonic
/// clock. Never decreases.
pub const Instant = extern struct {
    ns: u64,
};

/// A time on the wall clock, nanoseconds since the Unix epoch: HR-Time 2.1's
/// wall clock. It jumps.
pub const WallTime = extern struct {
    ns_since_epoch: i64,
};

/// Gregorian calendar fields in the platform's local time zone. Months and
/// days are one-based; hours use the 24-hour clock.
pub const LocalDateTime = extern struct {
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,
};

/// What an OS operation fails with. `NotSupported` only from an operation
/// whose capability is `.unsupported`. Network failures are `HttpError`
/// (6.7), storage failures `StoreError` (6.6), crypto failures `CryptoError`
/// (6.8).
pub const Error = error{
    OutOfMemory,
    NotSupported,
    AccessDenied,
    NotFound,
    AlreadyExists,
    NoSpace,
    Io,
    Canceled,
    Busy,
};

/// A value with no content: the payload of a `Reply` that only says "done".
pub const Unit = extern struct {
    reserved: u8 = 0,
};

/// Opaque per-Browser platform state (section 3). OWNED by the Browser:
/// `createBrowserPlatform` / `destroyBrowserPlatform`. Every per-Browser
/// operation takes it first.
pub const BrowserPlatform = opaque {};

/// Names a pending request for `cancelRequest`; unique per Browser.
pub const RequestId = u64;
/// A top-level traversable (a tab) of a Browser.
pub const TabId = u64;
/// A navigable (a frame) of a Browser.
pub const FrameId = u64;

/// Who asks, BORROWED for the call: the inputs of the permission key
/// (Permissions 3.2) and the checks a capability's spec makes. No realm or
/// engine value crosses.
pub const Requester = extern struct {
    request_id: RequestId,
    tab: TabId,
    frame: FrameId,
    /// Serialized origin of the relevant settings object.
    origin: Str,
    /// Serialized origin of its top-level traversable's active document.
    top_level_origin: Str,
    secure_context: bool,
    transient_activation: bool,
};

/// One asynchronous answer (section 4). OWNED by the platform from the call
/// until it calls exactly one of `deliver` / `drop`, once, from any thread,
/// at any time after the call - before the operation returns included, and
/// after the Browser's end included. Crane never runs the request's steps
/// inside either: both post a task to the requesting agent's event loop.
/// A caller that does not wait for its Reply hands the platform a
/// src/html/platform_reply_link.zig `Link` as the context (host-allocated,
/// its Browser-side owner held weakly): never a block of the Browser's heap
/// (GH #396; src/platform/AGENTS.md).
pub fn Reply(comptime T: type) type {
    return extern struct {
        context: *anyopaque,
        /// The value is BORROWED for the call; Crane copies what it keeps.
        deliver: *const fn (context: *anyopaque, value: *const T) callconv(.c) void,
        /// No answer: canceled, or the platform cannot answer. Crane takes the
        /// spec's failure path.
        drop: *const fn (context: *anyopaque) callconv(.c) void,
    };
}

/// One event loop's OS side - its sockets, its wait, its wake (6.7). OWNED by
/// the event loop; used on its thread only, except `wakeEventLoopPort`.
pub const EventLoopPort = opaque {};
/// An HTTP transfer, OWNED by its port until its client's last callback or
/// `cancelTransfer`.
pub const Transfer = opaque {};
/// A WebSocket transport, OWNED by its caller until `releaseWebSocket`.
pub const WebSocket = opaque {};
/// Storage engine handles (6.6), OWNED until closed / committed or aborted.
pub const Store = opaque {};
pub const StoreTransaction = opaque {};
pub const StoreCursor = opaque {};
/// Capability objects, OWNED by Crane from a successful open until its close.
pub const MediaDecoder = opaque {};
pub const Codec = opaque {};
pub const CaptureSource = opaque {};
pub const AudioOutput = opaque {};
pub const DeviceHandle = opaque {};
pub const SensorHandle = opaque {};

/// A file the user picked (6.10.3), OWNED until `releasePickedFile`.
pub const FileToken = extern struct {
    id: u64,
};

/// A thread, OWNED by the spawner until `joinThread`.
pub const Thread = extern struct {
    handle: usize,
};

/// A thread's alternate signal stack, OWNED by the thread that attached it
/// until `detachSignalStack`. `handle` 0: none was made.
pub const SignalStack = extern struct {
    handle: usize = 0,
};

// ============================================================================
// 3. Per-Browser state
// ============================================================================

/// An explicit proxy (docs/instances.md: explicit proxies only for 0.1).
pub const ProxyConfig = extern struct {
    /// e.g. "http://proxy.example:8080"; empty: no proxy for that scheme.
    http: Str = .{},
    https: Str = .{},
    /// Comma-separated hosts that bypass the proxy.
    no_proxy: Str = .{},
};

/// The platform's own per-Browser options (3.2), declared by each platform.
pub const PlatformBrowserOptions = impl.PlatformBrowserOptions;

/// What a Browser asks of its platform state (3.1).
pub const BrowserOptions = struct {
    /// Where the Browser's stores live. Null: in memory, nothing written to
    /// disk (decision 12).
    profile_dir: ?Str = null,
    /// Empty: the platform's default (from `identity`).
    user_agent: Str = .{},
    /// Null: the platform's (OS) preference list.
    preferred_languages: ?[]const Str = null,
    proxy: ?ProxyConfig = null,
    /// Added to the platform's trust store (the WPT runner's cacert.pem).
    extra_trust_anchors_pem: Bytes = .{},
    /// The user's preferences the Browser's media queries answer (Media
    /// Queries 5 section 12; `userPreferences`, 6.10.4): the embedder's, never
    /// read from the operating system (main's ruling icon2-1, 2026-11-29).
    /// The default is light, no-preference and no forced colors on every OS:
    /// deterministic, and what headless Chrome answers on Linux, whose
    /// headless Ozone platform makes no LinuxUiDelegate and so reads no GTK
    /// theme (Chromium ui/ozone/platform/headless/ozone_platform_headless.cc,
    /// ui/linux/linux_ui_factory.cc GetLinuxUi). A host's emulation (CDP
    /// Emulation.setEmulatedMedia) overrides it per tab.
    preferences: UserPreferences = .{},
    /// Whether the platform watches the system's memory for this Browser and posts
    /// `memory_pressure` when it runs short. False: its host tells it. Where pages are processes of
    /// their own the browser's watches for all of them (GitHub #691), as WebKit's UI process does.
    watches_memory: bool = true,
    platform: PlatformBrowserOptions = .{},
};

/// Make a Browser's platform state. `events` is BORROWED by the platform
/// until `destroyBrowserPlatform` returns. The result is OWNED by the Browser.
pub inline fn createBrowserPlatform(allocator: std.mem.Allocator, options: *const BrowserOptions, events: EventSink) Error!*BrowserPlatform {
    return impl.createBrowserPlatform(allocator, options, events);
}

/// End a Browser's platform state. Pending Replies are still completed
/// (section 4): a platform completes or drops every Reply it was given.
pub inline fn destroyBrowserPlatform(browser: *BrowserPlatform) void {
    return impl.destroyBrowserPlatform(browser);
}

// ============================================================================
// 5. Capabilities
// ============================================================================

/// How a platform has a capability.
pub const Support = enum(u8) {
    /// The platform does it.
    native,
    /// Built on what the platform has, with deviations listed at its constant.
    emulated,
    /// Crane takes the spec's unsupported path.
    unsupported,
};

/// Every capability a platform may lack (contract section 5). Each field's
/// comment is the unsupported path.
pub const Capabilities = struct {
    /// Stores in memory; StorageManager.persisted() false (Storage 5).
    persistent_storage: Support,
    /// Fetch 4.3 scheme fetch "file": a network error.
    file_urls: Support,
    /// Only `extra_trust_anchors_pem` is trusted.
    system_trust_store: Support,
    /// HTTP-network fetch step 8.3: an HTTP/2-only request is a network error.
    http2: Support,
    /// HTTP/1.1 and HTTP/2 only.
    http3: Support,
    /// Compression Streams rejects "brotli" with TypeError; no br content decoding.
    brotli: Support,
    /// Fetch's gzip and deflate content codings decode with Zig's slower
    /// std.compress.flate (src/fetch/content_coding/flate.zig).
    deflate_decoding: Support,
    /// Threads run at the default priority.
    thread_qos: Support,
    /// Diagnostics report no resident memory.
    resident_memory: Support,
    /// Reserved address space (6.11): a Browser's heap. Without it
    /// `Browser.init` fails with NotSupported - no page sees the difference.
    address_space: Support,
    /// CSSOM View with no layout box: zero boxes, no hit (6.9).
    layout: Support,
    /// A permission request in the prompt state is denied.
    os_permissions: Support,
    /// HTML 8.9.1 "cannot show simple dialogs".
    simple_dialogs: Support,
    /// The printing steps end without output.
    printing: Support,
    /// No files chosen (`cancel`; AbortError for File System Access), and
    /// no file a host names by path (`userFile` drops).
    file_picker: Support,
    /// Every popup allowed; window rects ignored.
    windows: Support,
    /// canPlayType answers "".
    media_decoding: Support,
    /// HTML's "PDF viewer supported" (8.9.1.6) is false: navigator
    /// .pdfViewerEnabled is false, navigator.plugins and navigator.mimeTypes
    /// are empty, and a PDF a navigation fetches is handed off to external
    /// software (a download; "load a document" step 2). Supported, a PDF in a
    /// navigable is "a document to display a user agent page or PDF viewer
    /// inline" (HTML 7.5.7): Crane makes that document - an opaque origin, a
    /// full-size embed - and never parses the PDF's bytes; drawing it is the
    /// renderer's, as all drawing is (6.9).
    pdf_viewer: Support,
    /// HTML "handle as a download" step 5.1, "implementation-defined steps to
    /// save response for later use": the files of 6.5 that are written a piece
    /// at a time (createFile), in a folder that a client or the host names
    /// (html.downloads.Store). Unsupported, nothing is saved - step 5.2's "the
    /// download is canceled by the user agent" ends each download once its
    /// response arrives. The request itself is still made (HTML "download the
    /// hyperlink" steps 9-10).
    downloads: Support,
    /// Every image is broken: HTML "update the image data" finds the image
    /// cannot be decoded and fires error.
    image_decoding: Support,
    /// Every serialization of a bitmap as a file is null (HTML 4.12.5.5's
    /// encoder error): toDataURL answers "data:,", and toBlob's callback
    /// gets null.
    image_encoding: Support,
    /// No web font loads (CSS Font Loading 2.2 step 5.2's failure), no face
    /// has metrics - so cap, rcap, ex, ch and ic take CSS Values 4's
    /// fallbacks - and the system font keywords take CSS Fonts 4 2.7's
    /// initial values.
    font_decoding: Support,
    /// A character that neither the page's own fonts nor the renderer's have is shown as an empty frame ("indicate by some means that a character is not being displayed", CSS Fonts 4 5.2 step 8),
    /// and is as wide as a letter usually is.
    font_fallback: Support,
    /// NotSupportedError.
    webcodecs: Support,
    media_capabilities: Support,
    encrypted_media: Support,
    /// enumerateDevices() empty; getUserMedia NotFoundError.
    camera: Support,
    microphone: Support,
    /// getDisplayMedia NotAllowedError.
    screen_capture: Support,
    /// No output device: media plays silently.
    audio_output: Support,
    /// No voices; recognition "service-not-allowed".
    speech_synthesis: Support,
    speech_recognition: Support,
    /// Clipboard API read and write reject with NotAllowedError.
    clipboard: Support,
    /// Never shown; permission "denied".
    notifications: Support,
    /// The API's no-service rejection.
    push: Support,
    background_sync: Support,
    background_fetch: Support,
    /// POSITION_UNAVAILABLE.
    geolocation: Support,
    /// NotReadableError (every sensor type).
    sensors: Support,
    /// No events.
    device_orientation: Support,
    /// No device chosen (NotFoundError).
    usb: Support,
    hid: Support,
    serial: Support,
    bluetooth: Support,
    nfc: Support,
    midi: Support,
    /// No gamepads.
    gamepad: Support,
    /// The API's rejection (NotSupportedError / NotAllowedError / AbortError).
    payment: Support,
    webauthn: Support,
    identity_credentials: Support,
    share: Support,
    contacts: Support,
    /// The request fails as its spec says.
    fullscreen: Support,
    pointer_lock: Support,
    keyboard_lock: Support,
    wake_lock: Support,
    /// Each spec's default or rejection (6.10).
    idle_detection: Support,
    battery: Support,
    vibration: Support,
    badging: Support,
    eyedropper: Support,
    local_fonts: Support,
    keyboard_map: Support,
    screen_details: Support,
    presentation: Support,
    remote_playback: Support,
    picture_in_picture: Support,
    media_session: Support,
    network_information: Support,
    compute_pressure: Support,
    device_posture: Support,
    virtual_keyboard: Support,
    protocol_handlers: Support,
    /// The remote debugging transport (6.12): the Chrome DevTools Protocol's
    /// listener and connections. Unsupported, there is no remote debugging -
    /// the console's --remote-debugging-port and WebDriver's se:cdp answer
    /// that this build has none (iOS; `-Dcdp=false` compiles it out).
    devtools_transport: Support,
    /// Every page runs in the program's own process, each Browser on a thread
    /// of it (6.13): a page that ends its process ends every page.
    page_processes: Support,
    /// A page's process is the program started once more, and holds all that it
    /// makes at its start for itself (6.13). Unsupported wherever
    /// `page_processes` is (`withoutCapabilities`).
    page_process_copies: Support,
};

pub const Capability = std.meta.FieldEnum(Capabilities);

/// The platform's declaration with every capability `-Dplatform-without`
/// names forced to `.unsupported`. A name that is no capability is a compile
/// error, so a typo cannot silently keep a capability in.
pub fn withoutCapabilities(declared: Capabilities, comptime without: []const []const u8) Capabilities {
    var result = declared;
    inline for (without) |capability| {
        if (!@hasField(Capabilities, capability)) @compileError("-Dplatform-without names `" ++ capability ++
            "`, which is not a platform capability (src/platform/protocol.zig Capabilities)");
        @field(result, capability) = .unsupported;
    }
    // A copy of a page's process is a process for a page.
    if (result.page_processes == .unsupported) result.page_process_copies = .unsupported;
    return result;
}

/// The capabilities of the platform this build selected.
pub const capabilities: Capabilities = withoutCapabilities(impl.capabilities, platform_options.platform_without);

/// The platform this build selected, for messages ("darwin", "testing").
pub const name: []const u8 = impl.name;

/// Who supplies a Browser's general memory (objects and bytes partitions;
/// allocator-hardening design 4.2). Not a `Support` tri-state: there is no
/// "unsupported" general memory.
pub const GeneralMemoryPolicy = enum(u8) {
    /// Crane's built-in objects and bytes pools inside the Browser's
    /// reservation (the default on platforms with reserved address space).
    crane_pools,
    /// The platform's own allocator (e.g. a future iOS typed-zone adapter, or
    /// a headless platform without reserved address space).
    platform_allocator,
};

/// How this platform supplies a Browser's general memory at build time.
pub const general_memory: GeneralMemoryPolicy = impl.general_memory;

/// A gated operation reached where the platform lacks its capability: a
/// compile error that says so, and how to write the call.
fn gate(comptime capability: Capability, comptime operation: []const u8) void {
    if (@field(capabilities, @tagName(capability)) == .unsupported) @compileError("platform." ++ operation ++
        " needs platform.capabilities." ++ @tagName(capability) ++ ", which the " ++ name ++
        " platform does not have in this build: call it inside `if (platform.capabilities." ++
        @tagName(capability) ++ " != .unsupported)`, which compiles the call out where it is unsupported");
}

/// As `gate`, for an operation any one of several capabilities serves
/// (enumerateMediaDevices: camera or microphone).
fn gateAny(comptime any: []const Capability, comptime operation: []const u8) void {
    for (any) |capability| {
        if (@field(capabilities, @tagName(capability)) != .unsupported) return;
    }
    var names: []const u8 = "";
    for (any, 0..) |capability, i| names = names ++ (if (i == 0) "" else " or ") ++ @tagName(capability);
    @compileError("platform." ++ operation ++ " needs platform.capabilities." ++ names ++
        ", which the " ++ name ++ " platform does not have in this build: check one of them first");
}

// ============================================================================
// 6.1 Process and identity
// ============================================================================

/// What the process asks of `initializePlatform`.
pub const PlatformOptions = extern struct {
    /// The fonts of the machine are not asked (`fallbackFont` has none): a page has the same picture and the same widths on every machine.
    without_font_fallback: bool = false,
    /// This process has no page, and none of a page's workers: they are processes of their own (`page_processes`). kit/posix on glibc: the
    /// allocator has one arena for all of its threads then (`shareMallocArenas`).
    without_pages: bool = false,
};

/// The storage engine a platform uses by default (6.6).
pub const StorageEngine = enum(u8) { memory, sqlite, leveldb, other };

/// Comptime identity constants (HTML 8.10.1.1 Client identification).
pub const Identity = extern struct {
    /// navigator.platform.
    navigator_platform: Str,
    /// The OS token of the default User-Agent ("Macintosh; Intel Mac OS X").
    ua_os_token: Str,
    /// navigator.oscpu.
    oscpu: Str,
    /// File API's native line ending ("\n" or "\r\n").
    native_line_ending: Str,
    path_separator: u8,
    storage_engine: StorageEngine,
};

/// The platform's comptime identity.
pub const identity: Identity = impl.identity;

/// Resident memory, for diagnostics (tools) only.
pub const MemoryReading = extern struct {
    resident_bytes: u64,
};

/// The platform's part of a process start that must come before the process
/// makes any thread: per-process state that a thread takes when it first
/// runs, so one made earlier never has it. A host calls it first in its
/// `main`, on the main thread, beside `attachSignalStack` and before the
/// engine's own (engine.initializeBeforeThreadCreation, whose platform starts
/// the engine's worker threads) - before it, or anything it starts, a test
/// runner included, creates a thread. Later calls change nothing.
///
/// Before the program opens a file, too: a standard stream that it was started
/// without is there from now on and takes what is written to it, so that no
/// file of the program's is taken for the stream (kit/posix
/// `openMissingStreams`).
///
/// kit/posix on glibc: the C library's allocator gets two arenas that every
/// thread shares - the main one and one more - behind each thread's own small
/// cache (mallopt(M_ARENA_MAX, 2); kit/posix `shareMallocArenas` says why two).
/// glibc gives a thread its arena at its first malloc, and V8's workers
/// allocate as they start: a cap set later, in `initializePlatform`, left the
/// 2 to 5 arenas they had already made, and every later thread spread over
/// them (lane retain1, server1, 2026-12-01). Chromium configures its allocator
/// in the same place, early in its content main before it starts a thread
/// (content/app/content_main_runner_impl.cc ContentMainRunnerImpl::Initialize
/// calls base/allocator/partition_alloc_support.cc
/// PartitionAllocSupport::ReconfigureEarlyish; Chromium c7cf1363e2f5).
/// Nothing on another C library or OS.
pub inline fn initializeBeforeThreadCreation() void {
    impl.initializeBeforeThreadCreation();
}

/// Once, before any Browser: what is truly per process (curl_global_init,
/// the process Io and its signal dispositions). crane.Process calls it.
pub inline fn initializePlatform(options: *const PlatformOptions) Error!void {
    return impl.initializePlatform(options);
}

/// At process end.
pub inline fn deinitializePlatform() void {
    return impl.deinitializePlatform();
}

/// End the process at once with `code`, wherever its threads are and whatever stands in its memory: the system takes all of it back. No
/// destructor and no exit handler runs, and no buffer of the process's own is written: the caller wrote what it had to. A program's own
/// `main` ends so (tools/crane.zig, GitHub #1106); never a library, whose host's process it is. Any thread.
pub inline fn endProcess(code: u8) noreturn {
    impl.endProcess(code);
}

/// A host's names for its profile root (`defaultDataDirectory`): `display`,
/// the folder macOS's Application Support takes ("Crane", "Crane Nightly"),
/// and `id`, the XDG data directory's ("crane", "crane-nightly"). A
/// host's release channel picks it (tools/crane_channel.zig), so a nightly
/// never opens a release's profile - Chrome's "Google/Chrome" and
/// "Google/Chrome Canary" (chrome/common/chrome_paths_mac.mm
/// ProductDirName).
pub const DataDirectoryName = struct {
    display: []const u8,
    id: []const u8,
};

/// A host's default profile root, OWNED (macOS ~/Library/Application
/// Support/<directory.display>; elsewhere $XDG_DATA_HOME/<directory.id>, else
/// ~/.local/share/<directory.id>; null on iOS - the app passes its container -
/// or with no HOME). No host passes one by default yet: the CLI and the
/// console run in memory unless --user-data-dir names a profile. Any thread.
pub inline fn defaultDataDirectory(allocator: std.mem.Allocator, directory: DataDirectoryName) Error!?[]u8 {
    return impl.defaultDataDirectory(allocator, directory);
}

/// A host's default directory for its own logs, OWNED, named per release
/// channel as `defaultDataDirectory` is: macOS ~/Library/Logs/<directory.
/// display> (where Console.app lists an app's logs); elsewhere
/// $XDG_STATE_HOME/<directory.id>, else ~/.local/state/<directory.id> (the
/// XDG Base Directory Specification: "state data ... logs, history" goes in
/// $XDG_STATE_HOME; an empty value is unset); null on iOS or with no HOME.
/// The CLI keeps its crash log there (GitHub #113). Any thread.
pub inline fn defaultLogDirectory(allocator: std.mem.Allocator, directory: DataDirectoryName) Error!?[]u8 {
    return impl.defaultLogDirectory(allocator, directory);
}

/// A host's directory for its settings, OWNED: macOS ~/Library/Application
/// Support/<directory.display> (the Application Support folder macOS apps
/// keep their state in); elsewhere $XDG_CONFIG_HOME/<directory.id>, else
/// ~/.config/<directory.id> (the XDG Base Directory Specification:
/// "user-specific configuration files"; an empty or relative value is
/// unset); null on iOS or with no HOME. The CLI's one settings file for
/// every channel (opt-in crash reports, GitHub #129). Any thread.
pub inline fn defaultConfigDirectory(allocator: std.mem.Allocator, directory: DataDirectoryName) Error!?[]u8 {
    return impl.defaultConfigDirectory(allocator, directory);
}

/// The OS's preferred languages (HTML 8.10.1.2), most preferred first. The
/// slice and every string in it are OWNED, allocated with `allocator`. Any
/// thread.
pub inline fn preferredLanguages(allocator: std.mem.Allocator) Error![]Str {
    return impl.preferredLanguages(allocator);
}

/// The IANA time zone id for the engine adapter's Date and Intl, OWNED.
pub inline fn defaultTimeZone(allocator: std.mem.Allocator) Error![]u8 {
    return impl.defaultTimeZone(allocator);
}

/// Calendar fields for `time` in the OS's local zone. HTML document.lastModified.
/// Any thread. The queued PLATFORM defaultTimeZone fix must align Date on
/// hosts whose /etc/localtime is a regular file: that existing identifier
/// operation falls back to UTC there, while this operation uses the OS zone.
pub inline fn localDateTime(time: WallTime) LocalDateTime {
    return impl.localDateTime(time);
}

/// navigator.hardwareConcurrency's input. At least 1.
pub inline fn logicalProcessorCount() u32 {
    return impl.logicalProcessorCount();
}

/// navigator.deviceMemory before Device Memory's rounding.
pub inline fn deviceMemoryGiB() f64 {
    return impl.deviceMemoryGiB();
}

/// Resident memory now [resident_memory]; null if the OS will not say.
pub inline fn residentMemory() ?MemoryReading {
    comptime gate(.resident_memory, "residentMemory");
    return impl.residentMemory();
}

/// How hard the host wants the allocator's free memory back
/// (`releaseFreeMemory`): `idle` from an event loop with nothing to run -
/// bounded work, as Chrome's MemoryReclaimer::ReclaimFast and Firefox's idle
/// purge task; `pressure` when the OS is short of memory - everything,
/// whatever it costs, as ReclaimAll and jemalloc_free_dirty_pages.
pub const MemoryRelease = enum(u8) { idle, pressure };

/// Return the system allocator's free memory to the OS - what the process
/// freed and the allocator kept - on the calling thread. glibc:
/// malloc_trim(0), which also reaches the free blocks between live ones that
/// no malloc threshold returns. darwin: malloc_zone_pressure_relief(NULL, 0)
/// - without effect on macOS 26 and later, whose allocator ignores it (its
/// freed pages wait in a ring only the kernel drains). The calls WebKit
/// makes (WebProcess::releaseSystemMallocMemory; MemoryPressureHandler::
/// platformReleaseMemory). Both built-in implementations do the same at both
/// levels; the level is for a platform with an allocator of its own. The
/// bytes returned, as far as the platform can tell: 0 when nothing was, or
/// when it cannot tell.
///
/// It can be neither interrupted nor given a time limit, and its time grows
/// with what it returns (glibc 2.43: about 8 ms for 275 MB). So it is never
/// called on an event loop's thread - a task posted meanwhile would wait for
/// it - but on a thread of its own, started for it and detached
/// (`spawnThread`, `detachThread`: WebKit's shape on macOS, a block on a
/// background queue); browser/memory_release.zig holds the rule for when.
/// What it can still delay is an allocation: a thread that allocates from the
/// arena the allocator is trimming at that moment waits for that arena's
/// turn to end. Any thread.
pub inline fn releaseFreeMemory(level: MemoryRelease) usize {
    return impl.releaseFreeMemory(level);
}

/// Synthetic zone tag base for Darwin `malloc_logger` heap callouts (`[V2] D8`,
/// allocator-hardening Batch C item 5; no-op on non-Darwin platforms).
pub const heap_zone_tag_base: usize = @import("memory").heap_zone_tag_base;

/// Emit a Darwin `malloc_logger` allocation callout for a Browser heap block,
/// or no-op on non-Darwin platforms / when no logger is attached. Facade helper
/// (non-inline so adapters need not declare an operation for it).
pub fn logHeapAlloc(zone_id: usize, size: usize, address: usize) void {
    @import("memory").logHeapAlloc(zone_id, size, address);
}

/// Emit a Darwin `malloc_logger` deallocation callout for a Browser heap block,
/// or no-op on non-Darwin platforms / when no logger is attached.
pub fn logHeapFree(zone_id: usize, address: usize) void {
    @import("memory").logHeapFree(zone_id, address);
}

// ============================================================================
// 6.2 Clocks (HR-Time 2.1)
// ============================================================================

/// The monotonic clock's unsafe current time. Any thread; hot (performance.now
/// and every Event.timeStamp pay one call).
pub inline fn monotonicNow() Instant {
    return impl.monotonicNow();
}

/// The wall clock's unsafe current time. Any thread.
pub inline fn wallNow() WallTime {
    return impl.wallNow();
}

/// Block this thread for `nanoseconds`. TRANSITIONAL: deleted once the
/// network step replaces the remaining sleeps with port waits (recipes step 2).
pub inline fn sleepThread(nanoseconds: u64) void {
    return impl.sleepThread(nanoseconds);
}

/// The monotonic clock in whole milliseconds.
pub fn monotonicMillis() i64 {
    return @intCast(monotonicNow().ns / std.time.ns_per_ms);
}

/// The wall clock in whole milliseconds since the epoch.
pub fn wallMillis() i64 {
    return @divFloor(wallNow().ns_since_epoch, std.time.ns_per_ms);
}

/// The wall clock in whole seconds since the epoch.
pub fn wallSeconds() i64 {
    return @divFloor(wallNow().ns_since_epoch, std.time.ns_per_s);
}

/// Elapsed time on the monotonic clock.
pub const Stopwatch = struct {
    start_ns: u64,

    pub fn start() Stopwatch {
        return .{ .start_ns = monotonicNow().ns };
    }

    /// Nanoseconds since start (or the last lap or reset).
    pub fn read(self: *const Stopwatch) u64 {
        return monotonicNow().ns -| self.start_ns;
    }

    /// `read`, then restart from now.
    pub fn lap(self: *Stopwatch) u64 {
        const now = monotonicNow().ns;
        const elapsed = now -| self.start_ns;
        self.start_ns = now;
        return elapsed;
    }

    pub fn reset(self: *Stopwatch) void {
        self.start_ns = monotonicNow().ns;
    }
};

/// A Browser's clocks: what its event loop, its timers and the HR-Time and
/// Date reads of its window realms measure time with. The platform's own
/// clocks (`monotonicNow`, `wallNow`) - every function null, `real` - unless
/// the platform gives the Browser a clock of its own: the testing platform's
/// VIRTUAL clock (its PlatformBrowserOptions.virtual_clock), which moves only
/// when the Browser's event loop is idle and a timer is due, or when a test
/// advances it - Chromium's TaskEnvironment::TimeSource::MOCK_TIME ("a mock
/// clock which only advances when reaching 'idle' ... time advances to the
/// soonest delay", base/test/task_environment.h). Opt-in deterministic
/// execution (the approved test plan, tmp/plans/test-architecture-
/// recommendation.md section 5); WPT keeps real time, as all three browsers'
/// WPT runs do.
///
/// The three functions are all set or all null. C-shaped (contract 1.4) and
/// copied by value; `context` is BORROWED from the BrowserPlatform, which
/// its Browser ends after everything that holds the clock (Browser.deinit
/// ends the event loop and the agent first).
pub const BrowserClock = extern struct {
    context: ?*anyopaque = null,
    /// The Browser's monotonic clock, ns on an arbitrary origin. Null:
    /// `monotonicNow`.
    monotonic_now: ?*const fn (context: ?*anyopaque) callconv(.c) u64 = null,
    /// The Browser's wall clock, ns since the Unix epoch. Null: `wallNow`.
    wall_now: ?*const fn (context: ?*anyopaque) callconv(.c) i64 = null,
    /// Chromium's TimeDomain::MaybeFastForwardToWakeUp: the Browser's event
    /// loop is idle - no runnable task, no I/O in flight - and its next
    /// wake-up is `wake_up` (ns on the monotonic clock). A virtual clock moves
    /// to it (never back) and answers true: the loop runs what is due without
    /// waiting. Null - a real clock - means false: the loop waits.
    fast_forward_to: ?*const fn (context: ?*anyopaque, wake_up: u64) callconv(.c) bool = null,

    /// The platform's own clocks.
    pub const real: BrowserClock = .{};

    pub fn isReal(self: BrowserClock) bool {
        return self.monotonic_now == null;
    }

    pub fn monotonicNow(self: BrowserClock) Instant {
        const now = self.monotonic_now orelse return impl.monotonicNow();
        return .{ .ns = now(self.context) };
    }

    pub fn wallNow(self: BrowserClock) WallTime {
        const now = self.wall_now orelse return impl.wallNow();
        return .{ .ns_since_epoch = now(self.context) };
    }

    /// `fast_forward_to`: whether the loop may run what is due at
    /// `wake_up` now instead of waiting for it.
    pub fn maybeFastForwardToWakeUp(self: BrowserClock, wake_up: Instant) bool {
        const forward = self.fast_forward_to orelse return false;
        return forward(self.context, wake_up.ns);
    }
};

/// `browser`'s clocks (BrowserClock), fixed for the Browser's life. Any thread.
pub inline fn browserClock(browser: *BrowserPlatform) BrowserClock {
    return impl.browserClock(browser);
}

// ============================================================================
// 6.3 Randomness
// ============================================================================

/// Cryptographically strong bytes from the OS (WebCrypto 10.1.1
/// getRandomValues, 10.1.2 randomUUID, key generation, every PRNG seed).
/// Cannot fail: the platform aborts if the OS cannot supply entropy.
pub inline fn fillRandom(bytes: []u8) void {
    return impl.fillRandom(bytes);
}

/// The Browser's own random stream, for randomness a page can observe that
/// need not be secret - first of all its agent's Math.random seed
/// (engine.AgentOptions.random_seed). True, with `bytes` filled from the
/// stream, for a Browser that has one: the testing platform's seeded Browser
/// (its PlatformBrowserOptions.random_seed), which a run replays from its
/// seed - per Browser, never per process: V8's --random-seed gives every
/// context of every isolate the same Math.random sequence. False, `bytes`
/// untouched, for every other Browser: the consumer uses its own entropy
/// (the engine's, or `fillRandom`), as it would without this operation.
///
/// Never cryptographic randomness: crypto.getRandomValues, randomUUID and
/// key generation read `fillRandom` in every mode, as no browser seeds them
/// (Chromium's virtual time and V8's seeds leave base::RandBytes alone;
/// WebKit's forceWeakRandomSeed reaches only Math.random), and a seed that
/// reached them would be a predictable key the day it is set outside a test.
/// Any thread; a stream replays only if its consumers draw in the same order.
pub inline fn fillBrowserRandom(browser: *BrowserPlatform, bytes: []u8) bool {
    return impl.fillBrowserRandom(browser, bytes);
}

// ============================================================================
// 6.4 Threads
// ============================================================================

/// A thread's quality of service [thread_qos]; ignored where unsupported.
pub const ThreadQos = enum(u8) { default, user_interactive, user_initiated, utility, background };

pub const ThreadOptions = extern struct {
    /// Shown by debuggers; empty: none.
    name: Str = .{},
    /// 0: the platform's default.
    stack_size: usize = 0,
    qos: ThreadQos = .default,
};

/// Start a thread running `entry(context)`. OWNED until `joinThread`. Worker
/// agents, IndexedDB's workers, a C embedder's Browser thread.
pub inline fn spawnThread(options: ThreadOptions, entry: *const fn (?*anyopaque) callconv(.c) void, context: ?*anyopaque) Error!Thread {
    return impl.spawnThread(options, entry, context);
}

/// Wait for `thread` to end and release it.
pub inline fn joinThread(thread: Thread) void {
    return impl.joinThread(thread);
}

/// Let `thread` end by itself: it is released when its entry returns, and is
/// never joined - for a thread whose end nobody waits for by its handle (a
/// release of the allocator's free memory, `releaseFreeMemory`, which tells
/// its owner through what it writes). The handle is the platform's from
/// here on. Any thread.
pub inline fn detachThread(thread: Thread) void {
    return impl.detachThread(thread);
}

/// A cheap, non-zero token that uniquely identifies the calling thread among
/// all live threads in the process, stable for the thread's lifetime. Used on
/// hot allocator paths (`runtime.heap`) where `std.Thread.getCurrentId()` is
/// an external dylib call on macOS (`pthread_threadid_np`). Any thread.
pub inline fn currentThreadToken() usize {
    return impl.currentThreadToken();
}

/// The number that the system knows this process by, for whoever reads a trace beside
/// what the system says of its processes. 1 where there are none. Any thread.
pub inline fn currentProcessNumber() u64 {
    return impl.currentProcessNumber();
}

/// Give the calling thread an alternate signal stack: where the process's
/// fault handler runs when the thread's own stack is what ran out, so a
/// stack overflow is reported instead of ending the process silently (POSIX
/// sigaltstack, for a handler installed SA_ONSTACK - Zig std's, in a build
/// with runtime safety). OWNED until `detachSignalStack`. A thread that
/// already has one at least as large keeps it and the handle is 0; so is it
/// on a platform with no such thing. Any thread; synchronous; never fails
/// (a refused mapping is a handle of 0: the thread runs unattached).
///
/// Every thread `spawnThread` starts has one. This is for a thread the
/// platform did not start: the process's main thread (a root sets
/// `std_options.signal_stack_size = null` - std's own is a 256 KB
/// thread-local that every thread touching a thread-local pays for - and
/// calls this first in `main`), a host's own threads, and Crane's IndexedDB
/// threads until they move to `spawnThread`. A thread nobody
/// attached - the JavaScript engine's own worker threads - has none, as it
/// never had: a stack overflow there ends the process without a report.
pub inline fn attachSignalStack() SignalStack {
    return impl.attachSignalStack();
}

/// Release what `attachSignalStack` returned, on the thread that attached
/// it, before that thread ends. A handle of 0 is nothing to release.
pub inline fn detachSignalStack(stack: SignalStack) void {
    return impl.detachSignalStack(stack);
}

// ============================================================================
// 6.5 Files and storage locations
// ============================================================================

pub const FileKind = enum(u8) { file, directory, sym_link, other };

pub const FileInfo = extern struct {
    size: u64,
    modified: WallTime,
    kind: FileKind,
};

/// A directory entry. `name` is OWNED by the allocator `listDirectory` took.
pub const DirEntry = extern struct {
    name: Str,
    kind: FileKind,
};

/// Storage 6 "Usage and quota"'s input.
pub const VolumeSpace = extern struct {
    total: u64,
    available: u64,
};

/// Make `path` and any missing parents. Paths are absolute UTF-8.
pub inline fn makeDirectoryPath(path: Str) Error!void {
    return impl.makeDirectoryPath(path);
}

/// The file's bytes, OWNED; `error.Io` past `limit` bytes. The V8 snapshot,
/// CLDR data, file: URLs [file_urls] (Fetch 4.3 scheme fetch "file").
pub inline fn readFile(allocator: std.mem.Allocator, path: Str, limit: usize) Error![]u8 {
    return impl.readFile(allocator, path, limit);
}

/// Write `bytes` to a temporary beside `path`, then rename it over `path`.
pub inline fn writeFileAtomic(path: Str, bytes: Bytes) Error!void {
    return impl.writeFileAtomic(path, bytes);
}

/// Write `bytes` to `path` in place - created, or truncated when it exists -
/// readable and writable by its owner only (0600), and refused with
/// `error.AccessDenied` when `path` itself is a symbolic link (O_NOFOLLOW): a
/// link planted at the target must not redirect the write. The MCP server's
/// writes under its path policy (chrome-devtools-mcp McpContext #writeFile:
/// O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode 0o600).
pub inline fn writeFilePrivate(path: Str, bytes: Bytes) Error!void {
    return impl.writeFilePrivate(path, bytes);
}

/// What `readFilePrivate` found: the file's bytes (OWNED), or that it was
/// refused because other users may reach it.
pub const PrivateFileRead = union(enum) {
    bytes: []u8,
    refused: PrivateFileRefusal,
};

/// Why `readFilePrivate` refused a file: its permission bits (`mode &
/// 0o7777`) grant its group or other users access, or another user owns it.
pub const PrivateFileRefusal = struct {
    permissions: u32,
    other_owner: bool,
};

/// Read a secret from `path` (symbolic links followed): its bytes, OWNED,
/// only when the file it names is owned by this process's user and its
/// permission bits grant no one else anything (`mode & 0o077 == 0`: the
/// mode rule ssh applies to a private key, OpenSSH authfile.c
/// sshkey_perm_ok) - else `.refused`, nothing read. The owner and mode come
/// from the descriptor that is read (fstat), not from a second lookup of
/// the name. `error.Io` past `limit` bytes or for something not a regular
/// file. The MCP server's `--mcp-token-file` (GitHub #110).
pub inline fn readFilePrivate(allocator: std.mem.Allocator, path: Str, limit: usize) Error!PrivateFileRead {
    return impl.readFilePrivate(allocator, path, limit);
}

/// `path`'s canonical absolute form, every symbolic link and `.`/`..`
/// resolved (realpath(3)), OWNED. `error.NotFound` when it or one of its
/// components does not exist (ENOENT) - not when a component is a file
/// (ENOTDIR: `error.Io`), so a caller walking up to the nearest existing
/// ancestor stops there, as Node's ENOENT-only walk does. A relative path is
/// taken from the process's working directory.
pub inline fn realPath(allocator: std.mem.Allocator, path: Str) Error![]u8 {
    return impl.realPath(allocator, path);
}

/// The directory for temporary files, OWNED: Node's os.tmpdir() on POSIX -
/// TMPDIR, TMP or TEMP (the first set and not empty), else "/tmp", without a
/// trailing slash. On iOS the system sets TMPDIR to the app's tmp directory
/// (NSTemporaryDirectory's answer).
pub inline fn tempDirectory(allocator: std.mem.Allocator) Error![]u8 {
    return impl.tempDirectory(allocator);
}

/// A file that is open: for writing at its end, made by `createFile`, or for reading and writing
/// at any place, by `openFile`. The platform's own number for it. One thread at a time uses it.
pub const OpenFile = enum(i64) { _ };

/// Who may read a new file.
pub const FileReaders = enum(u8) {
    /// Its owner alone (0600).
    owner,
    /// Whoever may read what this user makes (0666 less the process's umask).
    others,
};

/// Make the file `path`, empty, for writing. `error.AlreadyExists` when anything has the
/// name, a symbolic link among it, wherever it leads (O_EXCL). A download, whose name a
/// page gives (HTML "handle as a download" step 5.1).
pub inline fn createFile(path: Str, readers: FileReaders) Error!OpenFile {
    return impl.createFile(path, readers);
}

/// A new file for writing and for `readFileAt`, for its owner alone, which has no name from the moment on that it is there: nobody else opens it, and it is gone when it is closed, or with the process,
/// however that ends. On the volume of `tempDirectory`. What a client reads piece by piece of a page's own (GitHub #2487).
pub inline fn createUnnamedFile() Error!OpenFile {
    return impl.createUnnamedFile();
}

/// Write all of `bytes` at the end of `file`. On an error some of them may be there.
pub inline fn appendToFile(file: OpenFile, bytes: Bytes) Error!void {
    return impl.appendToFile(file, bytes);
}

/// `file` is closed, whatever this answers: an error says that what was written may not
/// all be there.
pub inline fn closeFile(file: OpenFile) Error!void {
    return impl.closeFile(file);
}

/// Which file `openFile` opens: one that is there, or a new and empty one.
pub const FileOpening = enum(u8) { existing, new };

/// Open the file `path` for reading and writing at any place. A new one is its owner's alone (0600),
/// and `error.AlreadyExists` when anything has the name; an existing one is `error.NotFound` when
/// nothing has it, and `error.AccessDenied` when a symbolic link has it. A site's own files
/// (File System, "bucket file system"; GitHub #273).
pub inline fn openFile(path: Str, opening: FileOpening) Error!OpenFile {
    return impl.openFile(path, opening);
}

/// Fill `buffer` with the file's bytes from `offset` on. How many there were: fewer than the
/// buffer takes only at the file's end, none from there on. What was never written is zeros.
pub inline fn readFileAt(file: OpenFile, offset: u64, buffer: []u8) Error!usize {
    return impl.readFileAt(file, offset, buffer);
}

/// Write all of `bytes` at `offset`, and make the file as long as that takes. On an error some of
/// them may be there; `error.NoSpace` for a place that no file reaches, too.
pub inline fn writeFileAt(file: OpenFile, offset: u64, bytes: Bytes) Error!void {
    return impl.writeFileAt(file, offset, bytes);
}

/// The file has `size` bytes from now on: what was behind them is gone, and what is new is zeros.
pub inline fn resizeFile(file: OpenFile, size: u64) Error!void {
    return impl.resizeFile(file, size);
}

/// What was written to the file is on the disk when this answers, as a transaction of a store is.
pub inline fn syncFile(file: OpenFile) Error!void {
    return impl.syncFile(file);
}

/// What `renameFile` does with a file that has the new name.
pub const ExistingFile = enum(u8) { replace, keep };

/// The file `from` has the name `to` from now on, on the same volume. What had the name
/// is gone at that moment - the name, never what a symbolic link there leads to - or,
/// with `.keep`, stays, and this is `error.AlreadyExists`.
pub inline fn renameFile(from: Str, to: Str, existing: ExistingFile) Error!void {
    return impl.renameFile(from, to, existing);
}

/// Make the directory `path`, whose parent is there, for its owner alone (0700).
/// `error.AlreadyExists` when anything has the name: in a directory that others write in,
/// nobody has put one there before.
pub inline fn makePrivateDirectory(path: Str) Error!void {
    return impl.makePrivateDirectory(path);
}

pub inline fn deleteFile(path: Str) Error!void {
    return impl.deleteFile(path);
}

/// Delete `path` and everything under it; nothing to delete is success.
pub inline fn deleteTree(path: Str) Error!void {
    return impl.deleteTree(path);
}

pub inline fn fileInfo(path: Str) Error!FileInfo {
    return impl.fileInfo(path);
}

/// The entries of a directory, OWNED (the slice and each name).
pub inline fn listDirectory(allocator: std.mem.Allocator, path: Str) Error![]DirEntry {
    return impl.listDirectory(allocator, path);
}

pub inline fn volumeSpace(path: Str) Error!VolumeSpace {
    return impl.volumeSpace(path);
}

// ============================================================================
// 6.6 The storage engine (decision 10)
// ============================================================================
//
// A transactional, ordered key-value store. Keys are byte strings compared
// lexicographically as unsigned bytes - the one order every implementation
// must give. Web-visible behaviour (IndexedDB's key encoding, scheduling,
// quota) is Crane's, above this layer.

pub const StoreError = error{ OutOfMemory, NotFound, Conflict, Corrupt, QuotaExceeded, Io, Closed };

pub const StoreOptions = extern struct {
    /// Create the store if it does not exist.
    create: bool = true,
    /// In memory even when the Browser has a profile directory.
    in_memory: bool = false,
};

pub const TransactionMode = enum(u8) { read, write };
pub const CursorDirection = enum(u8) { forward, reverse };

/// A key range; a bound is used only when its `has_` flag is set.
pub const KeyRange = extern struct {
    lower: Bytes = .{},
    upper: Bytes = .{},
    has_lower: bool = false,
    has_upper: bool = false,
    lower_open: bool = false,
    upper_open: bool = false,

    pub const all: KeyRange = .{};
};

/// A key and its value, both OWNED by the allocator `cursorNext` took.
pub const KeyValue = extern struct {
    key: Bytes,
    value: Bytes,
};

/// Open (or create) the Browser's store `name`: under its profile, or in
/// memory. OWNED until `closeStore`. Any thread.
pub inline fn openStore(browser: *BrowserPlatform, store_name: Str, options: StoreOptions) StoreError!*Store {
    return impl.openStore(browser, store_name, options);
}

pub inline fn closeStore(store: *Store) void {
    return impl.closeStore(store);
}

/// Delete the Browser's store `name` (Clear-Site-Data, IDBFactory.deleteDatabase).
pub inline fn deleteStore(browser: *BrowserPlatform, store_name: Str) StoreError!void {
    return impl.deleteStore(browser, store_name);
}

/// Snapshot isolation for reads; one writer at a time. One thread per
/// transaction.
pub inline fn beginTransaction(store: *Store, mode: TransactionMode) StoreError!*StoreTransaction {
    return impl.beginTransaction(store, mode);
}

/// Durable on return when the store is persistent. Ends the transaction.
pub inline fn commitTransaction(transaction: *StoreTransaction) StoreError!void {
    return impl.commitTransaction(transaction);
}

/// Discard the transaction's writes. Ends the transaction.
pub inline fn abortTransaction(transaction: *StoreTransaction) void {
    return impl.abortTransaction(transaction);
}

/// The value under `key`, OWNED; null if none.
pub inline fn storeGet(transaction: *StoreTransaction, allocator: std.mem.Allocator, key: Bytes) StoreError!?[]u8 {
    return impl.storeGet(transaction, allocator, key);
}

pub inline fn storePut(transaction: *StoreTransaction, key: Bytes, value: Bytes) StoreError!void {
    return impl.storePut(transaction, key, value);
}

pub inline fn storeDelete(transaction: *StoreTransaction, key: Bytes) StoreError!void {
    return impl.storeDelete(transaction, key);
}

pub inline fn storeDeleteRange(transaction: *StoreTransaction, range: KeyRange) StoreError!void {
    return impl.storeDeleteRange(transaction, range);
}

/// A cursor over `range` in the transaction's view. OWNED until `closeCursor`,
/// which must come before the transaction ends.
pub inline fn openCursor(transaction: *StoreTransaction, range: KeyRange, direction: CursorDirection) StoreError!*StoreCursor {
    return impl.openCursor(transaction, range, direction);
}

/// The next pair, OWNED; null at the end.
pub inline fn cursorNext(cursor: *StoreCursor, allocator: std.mem.Allocator) StoreError!?KeyValue {
    return impl.cursorNext(cursor, allocator);
}

pub inline fn closeCursor(cursor: *StoreCursor) void {
    return impl.closeCursor(cursor);
}

/// Whether `compactStore` waits for the transactions that read: no, or for as long as a commit may take.
pub const StoreReaders = enum(u8) { now, wait };

/// Give back the room that a store has taken on the disk to write what it has, and needs no more. The commits do so by themselves; but none
/// can while a transaction reads that began before it, and what an earlier Browser left is there until somebody asks. True when `store`
/// takes no more than it should (any more), and for one in memory; false when a transaction that reads needs it still: then ask again when
/// it is over. Null: every store of the Browser's profile, those that it has not opened too, which may take as long as they are large.
/// Nothing that was committed is lost, whenever the process ends. Any thread that may write to the store.
pub inline fn compactStore(browser: *BrowserPlatform, store: ?*Store, readers: StoreReaders) bool {
    return impl.compactStore(browser, store, readers);
}

/// The bytes of the keys and the values in `range`, in the transaction's view: a site's usage, for Storage 6. No value is read for it.
pub inline fn storeSize(transaction: *StoreTransaction, range: KeyRange) StoreError!u64 {
    return impl.storeSize(transaction, range);
}

// ============================================================================
// Brotli (Compression §§2–5; RFC 7932)
// ============================================================================

/// One opaque compression context, OWNED until its matching destroy operation.
/// It may move between threads, but calls on it must not overlap.
pub const BrotliDecoder = opaque {};
pub const BrotliEncoder = opaque {};
pub const CodecError = error{ OutOfMemory, InvalidData, NotSupported };
pub const CodecStatus = enum(u8) { need_input, need_output, finished };
/// Input/output are BORROWED for the call. Unconsumed input remains the caller's;
/// a finished decoder may leave trailing input for the caller's format rules.
pub const CodecProgress = extern struct {
    consumed: usize,
    produced: usize,
    status: CodecStatus,
};

/// Create an RFC 7932 decoder, using allocator for ALL its native storage.
/// Synchronous, any thread. Unsupported: NotSupported (constructor TypeError).
pub inline fn createBrotliDecoder(allocator: std.mem.Allocator) CodecError!*BrotliDecoder {
    comptime gate(.brotli, "createBrotliDecoder");
    return impl.createBrotliDecoder(allocator);
}

/// Decode into caller storage without retaining input/output pointers. A need_input
/// result at end of input means truncation; final/trailing-data policy is Crane's.
pub inline fn decompressBrotli(decoder: *BrotliDecoder, input: Bytes, output: []u8) CodecError!CodecProgress {
    comptime gate(.brotli, "decompressBrotli");
    return impl.decompressBrotli(decoder, input, output);
}

/// Release the context and all native allocations, including after a failed call.
pub inline fn destroyBrotliDecoder(decoder: *BrotliDecoder) void {
    comptime gate(.brotli, "destroyBrotliDecoder");
    return impl.destroyBrotliDecoder(decoder);
}

/// Create an RFC 7932 encoder. Ownership/thread rules match createBrotliDecoder.
pub inline fn createBrotliEncoder(allocator: std.mem.Allocator) CodecError!*BrotliEncoder {
    comptime gate(.brotli, "createBrotliEncoder");
    return impl.createBrotliEncoder(allocator);
}

/// Compress available input. With finish, repeat with the unconsumed suffix until
/// finished; subsequent calls may not supply new input. Buffers are borrowed.
pub inline fn compressBrotli(encoder: *BrotliEncoder, input: Bytes, output: []u8, finish: bool) CodecError!CodecProgress {
    comptime gate(.brotli, "compressBrotli");
    return impl.compressBrotli(encoder, input, output, finish);
}

/// Release the encoder and every native allocation, including after a failed call.
pub inline fn destroyBrotliEncoder(encoder: *BrotliEncoder) void {
    comptime gate(.brotli, "destroyBrotliEncoder");
    return impl.destroyBrotliEncoder(encoder);
}

/// One raw DEFLATE decoding context, OWNED until destroyDeflateDecoder;
/// thread rules as BrotliDecoder's.
pub const DeflateDecoder = opaque {};

/// Create an RFC 1951 raw DEFLATE decoder (no zlib or gzip wrapper: the
/// caller parses containers; the built-ins run zlib's inflate), using
/// allocator for ALL its native storage. Synchronous, any thread.
pub inline fn createDeflateDecoder(allocator: std.mem.Allocator) CodecError!*DeflateDecoder {
    comptime gate(.deflate_decoding, "createDeflateDecoder");
    return impl.createDeflateDecoder(allocator);
}

/// Decode into caller storage without retaining input/output pointers. Input
/// after the final block is left unconsumed (finished); need_input at the end
/// of input means truncation; invalid DEFLATE is InvalidData.
pub inline fn decompressDeflate(decoder: *DeflateDecoder, input: Bytes, output: []u8) CodecError!CodecProgress {
    comptime gate(.deflate_decoding, "decompressDeflate");
    return impl.decompressDeflate(decoder, input, output);
}

/// Release the context and all native allocations, including after a failed call.
pub inline fn destroyDeflateDecoder(decoder: *DeflateDecoder) void {
    comptime gate(.deflate_decoding, "destroyDeflateDecoder");
    return impl.destroyDeflateDecoder(decoder);
}

// ============================================================================
// 6.7 Network (Fetch 4.7 HTTP-network fetch's transport; WebSockets)
// ============================================================================
//
// The platform moves bytes. Every Fetch algorithm (redirects - the transport
// never follows them -, cookies, CORS, caching) and the WebSocket protocol's
// state stay Crane's.

/// What starting a transfer or a socket fails with, synchronously. Failures
/// after the start arrive in the client's `end` / `closed`.
pub const HttpError = error{ OutOfMemory, InvalidRequest, Canceled, NetworkError };

pub const Header = extern struct {
    name: Str,
    value: Str,
};

pub const HeaderList = extern struct {
    ptr: [*]const Header = &[_]Header{},
    len: usize = 0,

    pub fn from(headers: []const Header) HeaderList {
        return .{ .ptr = headers.ptr, .len = headers.len };
    }

    pub fn slice(self: HeaderList) []const Header {
        return self.ptr[0..self.len];
    }
};

pub const HttpVersion = enum(u8) { any, http1_1, http2, http3 };

pub const RequestBodyKind = enum(u8) { none, bytes, pull };

/// A request body: none, bytes copied with the request, or a pull callback
/// the platform calls inside `pollEventLoopPort` (it returns bytes written
/// into `buffer`, 0 at the end, or a negative value to fail the transfer).
pub const RequestBody = extern struct {
    kind: RequestBodyKind = .none,
    bytes: Bytes = .{},
    pull: ?*const fn (context: ?*anyopaque, buffer: [*]u8, capacity: usize) callconv(.c) isize = null,
    pull_context: ?*anyopaque = null,
    /// The length when known; -1 when not (chunked).
    length: i64 = -1,
};

/// An HTTP request as Crane built it. BORROWED; copied before
/// `startTransfer` returns.
pub const HttpRequest = extern struct {
    url: Str,
    method: Str,
    /// In order, as sent.
    headers: HeaderList = .{},
    body: RequestBody = .{},
    version: HttpVersion = .any,
    /// 0: none.
    connect_timeout_ms: u32 = 0,
    total_timeout_ms: u32 = 0,
    /// HTTP-network fetch step 8.3: refuse anything but HTTP/2.
    require_http2: bool = false,
};

/// Resource Timing marks on the monotonic clock; 0 = did not happen.
pub const TransferTiming = extern struct {
    dns_start: u64 = 0,
    dns_end: u64 = 0,
    connect_start: u64 = 0,
    connect_end: u64 = 0,
    tls_start: u64 = 0,
    request_start: u64 = 0,
    first_byte: u64 = 0,
};

/// A response head. One per block: 1xx informational blocks arrive apart,
/// with `informational` set. BORROWED for the callback.
pub const HttpResponseHead = extern struct {
    status: u16,
    status_message: Str = .{},
    version: HttpVersion = .any,
    headers: HeaderList = .{},
    header_bytes: u64 = 0,
    remote_address: Str = .{},
    connection_reused: bool = false,
    informational: bool = false,
    timing: TransferTiming = .{},
};

/// How a transfer ended. `native_code` keeps the transport's own cause an
/// allowlisted retry needs (docs/lessons/spec-compliance-a-network-error-may-need-a-native-cause.md).
pub const TransferOutcome = enum(u8) { ok, canceled, dns_failed, connect_failed, tls_failed, timed_out, protocol_error, http2_required, too_large, other };

pub const TransferResult = extern struct {
    outcome: TransferOutcome,
    native_code: i32 = 0,
};

/// A transfer's receiver. Every callback runs inside `pollEventLoopPort`,
/// never inside a library call; `end` comes last, exactly once.
pub const TransferClient = extern struct {
    context: ?*anyopaque,
    head: *const fn (context: ?*anyopaque, head: *const HttpResponseHead) callconv(.c) void,
    /// The bytes are BORROWED for the call.
    data: *const fn (context: ?*anyopaque, bytes: Bytes) callconv(.c) void,
    end: *const fn (context: ?*anyopaque, result: *const TransferResult) callconv(.c) void,
};

/// Network options copied by openWebSocket; policy comes from the caller's Browser.
pub const WebSocketNetworkOptions = extern struct {
    user_agent: Str = .{},
    verify_peer: bool = true,
    verify_host: bool = true,
    ca_bundle_path: Str = .{},
    has_ca_bundle: bool = false,
    /// The Browser's TLS trust store (kit/curl trust.zig's Store, which its
    /// network context owns): the handshake verifies against its chain,
    /// parsed once for the Browser. BORROWED until releaseWebSocket. Null:
    /// the CA bundle above, or the system's, as curl's CA file.
    trust_store: ?*anyopaque = null,
    /// Where the connection goes in place of the URL's host (kit/curl
    /// options.zig's ConnectTo, the network context's). BORROWED until
    /// releaseWebSocket. Null: to the URL's own.
    connect_to: ?*const anyopaque = null,
    /// Whether the handshake may go to `address`, at `port` (Local Network
    /// Access 3.3): asked of each address of the server's before there is a
    /// connection to it, and of the one that there is before a byte goes out.
    /// Where it may not, the next address is tried. Not asked of a
    /// proxy's address, which is no server's. Null: every one may. The context is BORROWED until
    /// releaseWebSocket; the answer comes on the caller's thread.
    may_reach: ?*const fn (context: ?*anyopaque, address: Bytes, port: u16) callconv(.c) bool = null,
    may_reach_context: ?*anyopaque = null,
    proxy_has_credentials: bool = false,
    has_no_proxy: bool = false,
    has_proxy: bool = false,
    proxy_url: Str = .{},
    proxy_username: Str = .{},
    proxy_password: Str = .{},
    no_proxy: Str = .{},
};

/// The handshake request. All strings/headers are BORROWED for openWebSocket.
/// Cookies, Origin and offered protocols are constructed above the transport.
pub const WebSocketRequest = extern struct {
    url: Str,
    headers: HeaderList = .{},
    network: WebSocketNetworkOptions = .{},
    /// `webSocketHandshakeText` will be asked for.
    keeps_text: bool = false,
    /// How long it may take to be connected, all of the server's addresses together, and how long the TLS handshake may take after that. 0: as long as the
    /// platform lets it. What is connected waits for the server's answer without one.
    connect_timeout_ms: u32 = 0,
    tls_handshake_timeout_ms: u32 = 0,
};

pub const WebSocketFrameKind = enum(u8) { text, binary, close, ping, pong };
pub const WebSocketError = HttpError || error{ WouldBlock, ConnectionLost };

/// The real transport response, including a failed handshake's Set-Cookie.
/// Header strings remain BORROWED until releaseWebSocket.
pub const WebSocketHandshake = extern struct {
    head: HttpResponseHead,
    /// The transport verified its handshake (including h1's Accept key).
    verified: bool,
};

/// The opening handshake as it was on the wire, for whoever shows it to a
/// client (CDP's Network.webSocket* events). BORROWED until releaseWebSocket.
pub const WebSocketHandshakeText = extern struct {
    /// The request's head, from its request line to the empty line. Empty until
    /// it went out. Over HTTP/2, which has no such text: its fields alone.
    request: Str = .{},
    /// The answer's, in the same form.
    response: Str = .{},
    /// Why no request went out: no connection could be made.
    outcome: TransferOutcome = .ok,
};

/// One chunk of one RFC6455 frame. Bytes refer to the caller's receive buffer.
pub const WebSocketChunk = extern struct {
    bytes: Bytes,
    kind: WebSocketFrameKind,
    bytes_left: u64,
    more_fragments: bool,
};

/// A request the host makes for itself (hostRequestBlocking): never a web
/// fetch - no Browser, no cookies, no CORS, no cache; redirects are not
/// followed.
pub const HostRequest = struct {
    method: []const u8 = "GET",
    url: []const u8,
    /// In order, as sent. BORROWED.
    headers: []const Header = &.{},
    /// BORROWED; empty: none.
    body: []const u8 = "",
    connect_timeout_ms: u32 = 10_000,
    /// The whole exchange, the connection included.
    total_timeout_ms: u32 = 30_000,
};

pub const HostRequestError = error{ OutOfMemory, DnsFailed, ConnectFailed, TlsFailed, TimedOut, NetworkError };

/// Make `request` and wait for its answer, on the calling thread: the
/// response's status (its body is dropped). The host's own requests - the
/// CLI's opt-in crash reports (GitHub #129) - through the platform's
/// network and its system trust store, separate from a Browser's fetch
/// (`startTransfer`, which recipe step 2 brings and which may absorb it).
/// Any thread.
pub inline fn hostRequestBlocking(allocator: std.mem.Allocator, request: *const HostRequest) HostRequestError!u16 {
    return impl.hostRequestBlocking(allocator, request);
}

/// One per event loop (the Browser's, each worker's), OWNED by it, bound to
/// the Browser's network context. The agent's thread.
pub inline fn createEventLoopPort(allocator: std.mem.Allocator, browser: *BrowserPlatform) Error!*EventLoopPort {
    return impl.createEventLoopPort(allocator, browser);
}

/// Cancel what still runs, with no callbacks, and free the port.
pub inline fn destroyEventLoopPort(port: *EventLoopPort) void {
    return impl.destroyEventLoopPort(port);
}

/// One non-blocking step; every transfer and WebSocket callback runs inside
/// it. True if anything ran.
pub inline fn pollEventLoopPort(port: *EventLoopPort) bool {
    return impl.pollEventLoopPort(port);
}

/// Block until a socket is ready, `deadline` (the next timer) passes or
/// `wakeEventLoopPort` is called: the HTML 8.1.7.3 processing model's wait.
pub inline fn waitEventLoopPort(port: *EventLoopPort, deadline: ?Instant) void {
    return impl.waitEventLoopPort(port, deadline);
}

/// End a wait. ANY thread: runtime.TaskSink calls it on every post.
pub inline fn wakeEventLoopPort(port: *EventLoopPort) void {
    return impl.wakeEventLoopPort(port);
}

/// Start a transfer. The request is copied before return; the client hears
/// `head`, `data` and finally `end`, all inside `pollEventLoopPort`.
pub inline fn startTransfer(port: *EventLoopPort, allocator: std.mem.Allocator, request: *const HttpRequest, client: TransferClient) HttpError!*Transfer {
    return impl.startTransfer(port, allocator, request, client);
}

/// Nothing more is heard from the transfer.
pub inline fn cancelTransfer(port: *EventLoopPort, transfer: *Transfer) void {
    return impl.cancelTransfer(port, transfer);
}

/// Receive backpressure.
pub inline fn pauseTransfer(port: *EventLoopPort, transfer: *Transfer) void {
    return impl.pauseTransfer(port, transfer);
}

pub inline fn resumeTransfer(port: *EventLoopPort, transfer: *Transfer) void {
    return impl.resumeTransfer(port, transfer);
}

/// Begin a nonblocking handshake. OWNED until releaseWebSocket, on the
/// requesting agent's thread. The existing owned WebSocket timer drives polling;
/// no callback can outlive the owner. The Browser's CONNECTING gate is above us.
pub inline fn openWebSocket(allocator: std.mem.Allocator, request: *const WebSocketRequest) HttpError!*WebSocket {
    return impl.openWebSocket(allocator, request);
}

/// One nonblocking handshake step; null means pending. A completed response is
/// stable until release, including when verified is false. Cookies are policy
/// above the platform, and must also be processed on a failed handshake.
pub inline fn pollWebSocketHandshake(socket: *WebSocket) HttpError!?WebSocketHandshake {
    return impl.pollWebSocketHandshake(socket);
}

/// Of a socket whose request `keeps_text`: what there is of it so far.
pub inline fn webSocketHandshakeText(socket: *WebSocket) WebSocketHandshakeText {
    return impl.webSocketHandshakeText(socket);
}

/// Accept part of a frame without waiting. Retry the remainder with the same
/// kind; WouldBlock accepted nothing. This preserves bufferedAmount accounting.
pub inline fn sendWebSocketFrame(socket: *WebSocket, kind: WebSocketFrameKind, bytes: Bytes) WebSocketError!usize {
    return impl.sendWebSocketFrame(socket, kind, bytes);
}

/// Read one chunk without waiting. WouldBlock means no data; ConnectionLost
/// means the transport ended. Frame validation and ping replies are transport work.
pub inline fn receiveWebSocketFrame(socket: *WebSocket, buffer: []u8) WebSocketError!WebSocketChunk {
    return impl.receiveWebSocketFrame(socket, buffer);
}

/// What a WebSocket waits for, for whoever sleeps on several of them, and on more, at
/// once (GitHub #691).
pub const WebSocketWait = extern struct {
    /// The platform's own handle of a connection, as the platform's network waits on
    /// one.
    handle: i64,
    /// Until something has arrived there, and until something may be sent.
    reads: bool,
    writes: bool,
};

pub const WebSocketWaits = struct {
    /// How many of `into` were written.
    count: usize = 0,
    /// And no longer than this, if anything: a name's lookup, a time that is up.
    ms: ?u32 = null,
};

/// What `socket` waits for: nothing is to be done for it before one of those comes.
/// `reads`: whoever has it takes what arrives; else only what is still to be sent
/// counts. Asked after a step of it said that there was nothing more
/// (`pollWebSocketHandshake`'s null, WouldBlock). Null: the platform cannot say, or
/// `into` is too short; whoever waits looks again after a time.
pub inline fn webSocketWaits(socket: *WebSocket, reads: bool, into: []WebSocketWait) ?WebSocketWaits {
    return impl.webSocketWaits(socket, reads, into);
}

/// Best-effort closing handshake. Protocol state and close-code validation are
/// above this layer; releaseWebSocket cancels immediately without callbacks.
pub inline fn closeWebSocket(socket: *WebSocket, code: u16, reason: Str) void {
    return impl.closeWebSocket(socket, code, reason);
}

pub inline fn releaseWebSocket(socket: *WebSocket) void {
    return impl.releaseWebSocket(socket);
}

/// How the platform's TLS trust store holds a certificate (systemTrustAnchors).
pub const TrustAnchorKind = enum(u8) {
    /// A trust anchor for TLS server authentication: a root the platform
    /// trusts (macOS: a certificate whose trust settings make it one; Linux:
    /// the distribution's bundle; Windows: the ROOT store).
    trusted = 0,
    /// Never trusted, wherever it appears on a path and whatever else trusts
    /// it (macOS: trust settings that deny it - Keychain Access's "Never
    /// Trust"; Windows: the Disallowed store), as Chrome's trust stores
    /// report a distrusted certificate (net/cert/internal/trust_store_mac.cc
    /// TrustStatus::DISTRUSTED, bssl::CertificateTrust::ForDistrusted).
    denied = 1,
};

/// Where systemTrustAnchors hands each certificate.
pub const TrustAnchorSink = extern struct {
    context: ?*anyopaque,
    /// One certificate, DER. The bytes are BORROWED for the call.
    add: *const fn (context: ?*anyopaque, kind: TrustAnchorKind, der: Bytes) callconv(.c) void,
};

/// The platform's TLS server trust store [system_trust_store]: every
/// certificate it trusts as a root for TLS server authentication and every
/// certificate it denies, each handed to `sink` once, on the calling thread,
/// before this returns, in no particular order. `browser` is the Browser whose
/// connections will verify against them (a platform may keep per-Browser
/// trust, as the testing platform's fake store); null for the host's own
/// requests (hostRequestBlocking). kit/curl's trust store (trust.zig) reads
/// it through the Browser's network context (fetch.network
/// platformTrustSource) once per Browser, at the Browser's first TLS
/// handshake, and builds the Browser's chain from it: the trusted, then the
/// Browser's extra anchors, minus every denied certificate. Chrome's shape: a platform trust
/// store beside its root store, whose distrust wins
/// (net/cert/internal/system_trust_store.cc; bssl TrustStoreCollection).
/// Any thread; may block on the OS (macOS reads its trust settings domains
/// through Security.framework; Linux reads a bundle file): what of them takes
/// long, `readTrustAnchorsAhead` reads before. Where the capability is unsupported (iOS; -Dplatform-without=system_trust_store)
/// nothing is handed: a Browser's connections trust its extra anchors alone.
pub inline fn systemTrustAnchors(allocator: std.mem.Allocator, browser: ?*BrowserPlatform, sink: TrustAnchorSink) void {
    if (comptime capabilities.system_trust_store == .unsupported) return;
    return impl.systemTrustAnchors(allocator, browser, sink);
}

/// Read ahead what takes long to read of the trust store, on a thread of its
/// own: `systemTrustAnchors` then finds it, or waits for what is left of it.
/// For a program that knows it will speak TLS: it was started for an https
/// page, or a transfer to an https server begins (fetch/network/
/// trust_ahead.zig). The thread, OWNED until `joinThread`, for the one who
/// asks first;
/// null for every other, and on a platform whose store is read in no time.
/// Any thread.
pub inline fn readTrustAnchorsAhead() ?Thread {
    if (comptime capabilities.system_trust_store == .unsupported) return null;
    return impl.readTrustAnchorsAhead();
}

// ============================================================================
// 6.8 Crypto primitives (decision 11)
// ============================================================================
//
// WebCrypto's spec steps stay above the protocol; these are primitives over
// raw key material, synchronous, any thread. Crane maps CryptoError to the
// spec's OperationError / DataError at its edge, identically everywhere.

pub const CryptoError = error{ OutOfMemory, InvalidKey, OperationFailed, NotSupported };

pub const HashAlgorithm = enum(u8) { sha1, sha256, sha384, sha512 };
pub const EcCurve = enum(u8) { p256, p384, p521 };
pub const OkpCurve = enum(u8) { ed25519, x25519 };
pub const AesModeKind = enum(u8) { cbc, ctr, gcm, kw };

/// An AES mode and its parameters; fields a mode does not use are ignored.
pub const AesMode = extern struct {
    kind: AesModeKind,
    /// CBC and GCM.
    iv: Bytes = .{},
    /// CTR: the counter block and how many of its rightmost bits count.
    counter: Bytes = .{},
    counter_length: u32 = 0,
    /// GCM.
    additional_data: Bytes = .{},
    tag_bits: u32 = 128,
};

pub const RsaPaddingKind = enum(u8) { pkcs1v15, pss };

pub const RsaPadding = extern struct {
    kind: RsaPaddingKind,
    /// PSS only.
    salt_length: u32 = 0,
};

/// SHA-1, SHA-256/384/512 of `message`, OWNED.
pub inline fn digest(allocator: std.mem.Allocator, hash: HashAlgorithm, message: Bytes) CryptoError![]u8 {
    return impl.digest(allocator, hash, message);
}

pub inline fn hmacSign(allocator: std.mem.Allocator, hash: HashAlgorithm, key: Bytes, message: Bytes) CryptoError![]u8 {
    return impl.hmacSign(allocator, hash, key, message);
}

/// Constant-time comparison of the recomputed MAC.
pub inline fn hmacVerify(hash: HashAlgorithm, key: Bytes, signature: Bytes, message: Bytes) bool {
    return impl.hmacVerify(hash, key, signature, message);
}

/// HKDF-Extract-and-Expand to `bits` bits, OWNED.
pub inline fn hkdf(allocator: std.mem.Allocator, hash: HashAlgorithm, key: Bytes, salt: Bytes, info: Bytes, bits: u32) CryptoError![]u8 {
    return impl.hkdf(allocator, hash, key, salt, info, bits);
}

pub inline fn pbkdf2(allocator: std.mem.Allocator, hash: HashAlgorithm, password: Bytes, salt: Bytes, iterations: u32, bits: u32) CryptoError![]u8 {
    return impl.pbkdf2(allocator, hash, password, salt, iterations, bits);
}

pub inline fn aesEncrypt(allocator: std.mem.Allocator, mode: *const AesMode, key: Bytes, input: Bytes) CryptoError![]u8 {
    return impl.aesEncrypt(allocator, mode, key, input);
}

pub inline fn aesDecrypt(allocator: std.mem.Allocator, mode: *const AesMode, key: Bytes, input: Bytes) CryptoError![]u8 {
    return impl.aesDecrypt(allocator, mode, key, input);
}

/// A new private scalar, OWNED; entropy from `fillRandom`.
pub inline fn ecGenerate(allocator: std.mem.Allocator, curve: EcCurve) CryptoError![]u8 {
    return impl.ecGenerate(allocator, curve);
}

/// The uncompressed public point of a private scalar, OWNED.
pub inline fn ecPublicKey(allocator: std.mem.Allocator, curve: EcCurve, private: Bytes) CryptoError![]u8 {
    return impl.ecPublicKey(allocator, curve, private);
}

/// A point checked on the curve, returned uncompressed, OWNED.
pub inline fn ecValidatePublic(allocator: std.mem.Allocator, curve: EcCurve, point: Bytes) CryptoError![]u8 {
    return impl.ecValidatePublic(allocator, curve, point);
}

/// An IEEE P1363 signature, OWNED.
pub inline fn ecdsaSign(allocator: std.mem.Allocator, curve: EcCurve, hash: HashAlgorithm, private: Bytes, message: Bytes) CryptoError![]u8 {
    return impl.ecdsaSign(allocator, curve, hash, private, message);
}

pub inline fn ecdsaVerify(curve: EcCurve, hash: HashAlgorithm, public: Bytes, signature: Bytes, message: Bytes) CryptoError!bool {
    return impl.ecdsaVerify(curve, hash, public, signature, message);
}

/// The shared secret, truncated to `bits` when given, OWNED.
pub inline fn ecdhDerive(allocator: std.mem.Allocator, curve: EcCurve, private: Bytes, peer_public: Bytes, bits: ?u32) CryptoError![]u8 {
    return impl.ecdhDerive(allocator, curve, private, peer_public, bits);
}

/// The 32-byte public key of a 32-byte private key, OWNED.
pub inline fn okpPublicKey(allocator: std.mem.Allocator, curve: OkpCurve, private: Bytes) CryptoError![]u8 {
    return impl.okpPublicKey(allocator, curve, private);
}

pub inline fn ed25519Sign(allocator: std.mem.Allocator, private: Bytes, message: Bytes) CryptoError![]u8 {
    return impl.ed25519Sign(allocator, private, message);
}

pub inline fn ed25519Verify(public: Bytes, signature: Bytes, message: Bytes) CryptoError!bool {
    return impl.ed25519Verify(public, signature, message);
}

pub inline fn x25519Derive(allocator: std.mem.Allocator, private: Bytes, peer_public: Bytes) CryptoError![]u8 {
    return impl.x25519Derive(allocator, private, peer_public);
}

/// A PKCS#1 private key DER of `bits` bits, OWNED.
pub inline fn rsaGenerate(allocator: std.mem.Allocator, bits: u32, exponent: Bytes) CryptoError![]u8 {
    return impl.rsaGenerate(allocator, bits, exponent);
}

/// The PKCS#1 public key DER of a private key DER, OWNED.
pub inline fn rsaPublicKey(allocator: std.mem.Allocator, private_der: Bytes) CryptoError![]u8 {
    return impl.rsaPublicKey(allocator, private_der);
}

pub inline fn rsaSign(allocator: std.mem.Allocator, padding: RsaPadding, hash: HashAlgorithm, private_der: Bytes, message: Bytes) CryptoError![]u8 {
    return impl.rsaSign(allocator, padding, hash, private_der, message);
}

pub inline fn rsaVerify(padding: RsaPadding, hash: HashAlgorithm, public_der: Bytes, signature: Bytes, message: Bytes) CryptoError!bool {
    return impl.rsaVerify(padding, hash, public_der, signature, message);
}

/// RSA-OAEP.
pub inline fn rsaEncrypt(allocator: std.mem.Allocator, hash: HashAlgorithm, label: Bytes, key_der: Bytes, input: Bytes) CryptoError![]u8 {
    return impl.rsaEncrypt(allocator, hash, label, key_der, input);
}

pub inline fn rsaDecrypt(allocator: std.mem.Allocator, hash: HashAlgorithm, label: Bytes, key_der: Bytes, input: Bytes) CryptoError![]u8 {
    return impl.rsaDecrypt(allocator, hash, label, key_der, input);
}

// ============================================================================
// 6.9 Layout (decision 14) [layout]
// ============================================================================
//
// Crane does not lay out (D3): a rendering host plugs in here, and every box a
// geometry member reports is a READ on it. With no `layout` capability the
// answer is no layout box anywhere. A layout implementation reads Crane's tree
// and computed values through the `LayoutSource` Crane hands it once per
// Browser (`setLayoutSource`, below): a pull interface, read during the 6.9
// call that needs it, so a missed notification cannot leave a stale layout
// (tmp/plans/geo-design.md section 2.1; GitHub #511).

/// A per-Browser node id Crane assigns; no Instance pointer crosses. It names
/// one node for that node's life only: Crane packs the node's slot and its
/// slab generation, so an id kept past its node's end resolves to nothing,
/// never to a node a reissued slot holds (geo-design 2.2). 0 is none. A
/// pseudo-element's box (::before, ::after, ::marker) has an id of its own,
/// derived from its originating element's.
pub const LayoutNode = extern struct {
    id: u64,

    pub const none: LayoutNode = .{ .id = 0 };
};

pub const Point = extern struct {
    x: f64 = 0,
    y: f64 = 0,
};

pub const Rect = extern struct {
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
};

/// What a size read of a box answers (`boxSize`; GitHub #585): its border
/// box's size, which offsetWidth and offsetHeight read, and its client box
/// (`BoxMetrics.client`), which clientTop, clientLeft, clientWidth and
/// clientHeight read - no position, no offsetParent, no scroll extent.
pub const BoxSize = extern struct {
    offset: Size,
    client: Rect,
};

/// A box's content box beside its border box's size (`contentBox`; GitHub
/// #875): what an img's width and height and a ResizeObserver read.
pub const ContentBox = extern struct {
    /// `x` and `y` are its place in the padding box, the used left and top
    /// padding. The box's own for the root and the body too, whose client box
    /// (`BoxMetrics.client`) may be the viewport's; all zero for a non-replaced
    /// inline box.
    content: Rect,
    /// `BoxSize.offset`.
    offset: Size,
    /// A non-replaced inline box: it has an `offset` size, and no content box
    /// (`BoxFlags.inline_box`).
    inline_box: bool,
};

/// A box's used values (`usedBox`; GitHub #710), in px: what CSSOM 9 answers
/// for the width and height, the margins, the paddings and the insets, and
/// what the edges of the box are drawn from. Four sides each: top, right,
/// bottom, left.
pub const UsedBox = extern struct {
    /// The content box's size (`ContentBox.content`): what `box-sizing: border-
    /// box` adds is the reader's to add. Zero for an inline box.
    content: Size,
    /// A percentage and `auto` resolved. Of an over-constrained box (CSS 2
    /// 10.3.3) the margins that it asks for, not the end one that is left for
    /// it: Blink's LayoutBox::MarginOutsets and WebKit's marginRight().
    margin: [4]f64,
    border: [4]f64,
    padding: [4]f64,
    /// Of a positioned box: a percentage resolved, and `auto` what the box's
    /// place says - for a relatively positioned one the other side's,
    /// negative. Zero for one that is not positioned, and for `auto` of a
    /// sticky one, which has none.
    inset: [4]f64,
    /// `ContentBox.inline_box`, also of one that holds a block, and of a line
    /// break: `width` and `height` do not apply to it.
    inline_box: bool,
    /// `min-width`, `min-height`, `max-width` and `max-height` as they are for a box that has them by an anchor (CSS Anchor Positioning 1 5.1).
    limits: [4]LayoutLength = @splat(.{}),
};

/// The tracks of a grid container on one of its axes, as they are laid out (`gridTracks`;
/// CSS Grid 2 7.2.6).
pub const GridTracks = struct {
    /// How large each is, in px and in the order of the grid's lines: implicit ones too,
    /// and 0 for one that `auto-fit` collapsed. OWNED.
    sizes: []f64,
    /// How many of them are before the explicit grid.
    before: u32,
    /// How often that is there which `repeat(auto-fill, ...)` or `repeat(auto-fit, ...)`
    /// repeats; 1 where the template has neither.
    repeats: u32,
};

/// `GridTracks` of `grid-template-columns`, or of `grid-template-rows`.
pub const GridAxis = enum(u8) { columns, rows };

/// A box that sticks (CSS Position 3 3.4), as it is with nothing scrolled and nothing stuck (`stickyBoxes`): from the corner of what its
/// scroll container has within its borders, or of the viewport. The sides are those of the page: the top, the right, the bottom, the left.
pub const StickyBox = struct {
    box: Rect,
    /// What it stays in, and how many of the boxes before it in the list have that in them: it goes with these.
    holder: Rect,
    holder_in: u32,
    /// What the scroll container shows, which is shifted by how far it is scrolled.
    view: Rect,
    margin: [4]f64,
    /// Null for `auto`.
    inset: [4]?f64,
};

/// Which way a rectangle goes between a viewport and a box (`mapRect`).
pub const BoxWay = enum(u8) { into, out_of, laid_out };

/// What a box shows of the boxes that it is around (`clipAround`; GitHub #640),
/// in viewport coordinates: its padding box for a scroll container, and what is
/// within its overflow clip edge for one with `overflow: clip` or paint
/// containment. Without end (infinite) on an axis on which it clips nothing.
pub const Clip = extern struct {
    /// Whose box it is: the walk goes on from there.
    node: LayoutNode,
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
    /// `BoxFlags.scroll_container`: it scrolls to show the rest.
    scroll_container: bool,
};

/// Which place in a text is asked for (`textPlace`; GitHub #1067).
pub const TextAt = extern struct {
    kind: Kind,
    /// But for `.point`: in bytes of what `LayoutSource.text` answers for the node, at the
    /// edge of a character; past the end it is the end. Of a node that has no text, an
    /// image or a line break: 0 before it, 1 behind it.
    offset: usize = 0,
    /// `offset` is where a line ends that the text wraps, and not where the next one
    /// begins.
    upstream: bool = false,
    /// `.point`: in viewport coordinates. `.below` and `.above` ask for the place that is
    /// nearest to its `x`, and where the lines go down or up to its `y`.
    point: Point = .{},
    /// `.below`, `.above`, `.line_start`, `.line_end`: in what this node holds; `.none`: in
    /// the document.
    within: LayoutNode = .none,

    pub const Kind = enum(u8) {
        /// Where `offset` is.
        offset = 0,
        /// The edge of a character that is nearest to `point`, on the line that it is
        /// level with; the start of the text above its first line, the end below its last.
        /// Of an element: in whatever is in its box.
        point = 1,
        /// On the line that is under the one that `offset` is on (GitHub #1151): in the same
        /// block, in the next one, and in a table or beside other boxes in its own column.
        /// Null where there is none.
        below = 2,
        /// On the line that is over it.
        above = 3,
        /// Where the line begins that `offset` is on.
        line_start = 4,
        /// Where it ends: where it wraps, behind the space there.
        line_end = 5,
        _,
    };
};

/// A place between two characters of a text, where a caret stands (`textPlace`;
/// GitHub #1067), and the line that it is on.
pub const TextPlace = extern struct {
    /// Whose text it is in: of the control that was asked, of a Text node, or none, and then
    /// what it is beside: an image, a control, a line break.
    node: LayoutNode = .none,
    /// In bytes, as `TextAt.offset`. Beside `node`: 0 before it, 1 behind it.
    offset: usize,
    /// It is at the end of its line, and the next one starts at the same offset.
    upstream: bool = false,
    /// The line is one that the text wraps: the next one starts at `last`.
    wraps: bool = false,
    /// Where a caret stands, as high as the letters there and of no width; in viewport
    /// coordinates, as every rectangle here.
    caret: Rect,
    /// The line: as far across as its text goes, as high as the line.
    line: Rect,
    /// Which bytes are on it. A line break that ends it is none of them.
    first: usize = 0,
    last: usize,
};

/// What the lines of a node end with (`lineEnds`).
pub const LineEnds = packed struct(u8) {
    /// One is cut off where it has no more room (CSS Overflow 4 4.1), in a box that shows nothing beside itself.
    cut: bool = false,
    /// The last one that is shown has others behind it that are not (5.1, `max-lines`).
    last: bool = false,
    /// One ends within a word.
    hyphen: bool = false,
    _: u5 = 0,
};

/// A piece of a text on a line (`textBoxes`; GitHub #1191).
pub const TextBox = extern struct {
    /// Where its letters are, as high as they are, in viewport coordinates.
    rect: Rect,
    /// Which they are, in bytes, as `TextAt.offset`.
    first: usize,
    last: usize,
};

/// How high the letters of a style stand, and how far a text of them goes
/// (`measureText`; GitHub #1167), in CSS px.
pub const TextMeasure = extern struct {
    /// Of the style's font, over and under the alphabetic baseline, whatever letters
    /// there are.
    ascent: f64,
    descent: f64,
    /// How high its small letters are (CSS Values 4 6.1.1 `ex`).
    x_height: f64,
    /// The advances of all the letters.
    width: f64,
};

/// What a text on one line comes to (`textInk`; GitHub #1442), in CSS px.
pub const TextInk = extern struct {
    /// The advances of all the letters.
    width: f64,
    /// Of the style's font, over and under the alphabetic baseline, whatever letters there are: as high as a line of them.
    ascent: f64,
    descent: f64,
    /// How much of the font size is over the baseline, with the font's ascent and descent made to be the font size together (CSS Inline 3 A.1, "em-over").
    em_ascent: f64,
    /// How high over the baseline the hanging and the ideographic-under one are (CSS Inline 3 A.2).
    hanging: f64,
    ideographic: f64,
    /// The rectangle around the letters themselves, from where the text begins on the baseline to the right and down. Of no size where nobody sees any.
    ink: Rect = .{},
};

/// A box's CSSOM View metrics (offset*, client*, scroll*).
pub const BoxMetrics = extern struct {
    offset: Rect,
    /// 0: offsetParent is null.
    offset_parent: LayoutNode,
    client: Rect,
    scroll_width: f64,
    scroll_height: f64,
    /// What CSSOM View's scrolling-box and offsetParent steps ask of the box
    /// (geo-design 2.4).
    flags: BoxFlags = .{},
    /// The scroll range of a scroll container: scrollLeft and scrollTop are
    /// clamped to [0, max] (CSS Overflow 3 3.1); 0 for any other box.
    scroll_left_max: f64 = 0,
    scroll_top_max: f64 = 0,
};

pub const BoxFlags = packed struct(u32) {
    /// The box is a scroll container (CSS Overflow 3 3.1: overflow hidden,
    /// scroll or auto).
    scroll_container: bool = false,
    /// position: fixed (CSSOM View offsetParent step 1), its containing block
    /// the viewport's: not in a box that holds it (LayoutStyle.
    /// layout_containment).
    fixed_position: bool = false,
    /// A transform applies (CSS Transforms 1 section 3).
    transformed: bool = false,
    /// A non-replaced inline box (CSS 2 9.2.2: an inline box, not an atomic
    /// inline): CSSOM View's client* read zero for it, and Resize Observer
    /// gives it an empty content rect and no observations (Resize Observer
    /// 1 section 3.1).
    inline_box: bool = false,
    /// A fixed one that is placed by an anchor and goes with that when the viewport is scrolled, on the axis (CSS Anchor
    /// Positioning 1 3.3; GitHub #1749).
    goes_across: bool = false,
    goes_down: bool = false,
    /// Nobody sees it, for what its `position-visibility` says of its anchor or of its room, or that of a box that it is in (6.6; GitHub #2408).
    out_of_sight: bool = false,
    _: u25 = 0,
};

/// Which boxes a hit test finds (`hitTest`): those a pointer finds, or also
/// those with `pointer-events: none`, which it passes through (a debugger's
/// question; GitHub #719). `topmost`: of those a pointer finds no more than the
/// first is wanted, which spares a layout to judge the others at the point; it
/// may give them all the same (GitHub #2278).
pub const HitTargets = enum(u8) { pointer = 0, all = 1, topmost = 2 };

/// What a LayoutNode names (LayoutSource.kind): a node of the flat tree, or
/// a box generated from a pseudo-element of an element (CSS Pseudo 4).
/// `none`: a node that generates no box whatever its style (a comment, a
/// processing instruction, a doctype), or an id that names nothing now.
pub const LayoutNodeKind = enum(u8) {
    none = 0,
    document = 1,
    element = 2,
    text = 3,
    before = 4,
    after = 5,
    marker = 6,
    backdrop = 7,
    first_letter = 8,
    details_content = 9,
    picker = 10,
    /// An option's ::checkmark and a select's ::picker-icon (CSS Forms 1 4.1, 4.3).
    checkmark = 11,
    picker_icon = 12,
    /// The text that a select shows in its button where the page has none of its own there (HTML 15.5.16, "select fallback button text"): a text as any other, in the select's style.
    label = 13,
    /// The line that a details element without a summary shows in the place of one, a list item with a text and a marker of its own (HTML 4.11.1: "the user agent should provide its own legend").
    legend = 14,

    /// Whether what is in its box is written there by `content` (LayoutSource.text, LayoutStyle.pictures).
    pub fn isWritten(self: LayoutNodeKind) bool {
        return switch (self) {
            .before, .after, .marker, .checkmark, .picker_icon, .legend => true,
            .none, .document, .element, .text, .backdrop, .first_letter, .details_content, .picker, .label => false,
        };
    }
};

/// An element's namespace, for HTML's rendering section (LayoutSource.name).
pub const LayoutNamespace = enum(u8) { other = 0, html = 1, svg = 2, mathml = 3 };

/// The longest length of a layout, in px. CSS Values 4 10.9.2: infinities are
/// "clamped to the minimum or maximum value allowed in the context", and which one
/// that is, is the renderer's to say (5.1: "implementations have finite
/// capacity"). 2^25, as in Blink and WebKit, whose LayoutUnit ends there (Gecko's
/// nscoord does at 17,895,697); an f64 of that size is exact to a millionth of a
/// pixel, and so are the sums and differences of positions.
pub const max_layout_length: f64 = 1 << 25;

/// `px` and `percent` of `basis`, in whole 64ths of a px, and of what is left nothing: so six boxes of 16.667% are no wider than what they are in, where together they would reach out of it by a 40th of a px.
/// Blink and WebKit count every length in 64ths and cut it so; Gecko counts in 60ths and takes the nearest (asked: Chrome 160, Firefox 162, Safari 27.3, GitHub #2569). A length without a
/// percentage is not cut here: it is what the page says, and `1ch` is as wide as a letter. (A product that lacks a whole one by no more than a number of 32 bits can say is that.)
pub fn wholeLayoutSum(px: f64, percent: f64, basis: f64) f64 {
    const length = @trunc(percent * basis * (of_64ths / 100.0) + px * of_64ths) * (1.0 / 64.0);
    return @min(@max(length, -max_layout_length), max_layout_length);
}

const of_64ths = 64 * (1 + 0x1p-24);

/// A computed size, margin, padding or inset (CSS Values 4 <length-percentage>,
/// CSS Sizing 3's keywords): `.length` is `px + percent% of the basis` - a
/// length has no percentage, a percentage no px, a computed calc() both, and
/// `has_percent` says whether the value depends on its basis at all (a
/// calc(10px + 0%) does: CSS 2 10.5 treats it as a percentage). Both numbers are
/// finite and within `max_layout_length`, as every length of a LayoutStyle is.
///
/// A calculation that is no such sum, `min(100%, 300px)`, is steps: `step_count`
/// of its style's (`LayoutStyle.steps`), the first of them `first_step`. It has a
/// percentage always - without one its value would be known - and no px and no
/// percent: `calculation.evaluate` works it out against the basis, and what comes
/// of that is a used value once NaN is 0 and it is within `max_layout_length`
/// (CSS Values 4 10.12).
pub const LayoutLength = extern struct {
    kind: Kind = .auto,
    has_percent: bool = false,
    /// `fit-content(<length-percentage>)` (CSS Sizing 4 4.3), whose length is this one's, where `kind` is `fit_content`: that is what it has room for, and not what there is.
    says_room: bool = false,
    first_step: u16 = 0,
    step_count: u16 = 0,
    px: f64 = 0,
    percent: f64 = 0,

    /// (`content` is `flex-basis`'s alone.)
    pub const Kind = enum(u8) { auto = 0, none = 1, length = 2, min_content = 3, max_content = 4, fit_content = 5, stretch = 6, content = 7 };

    pub fn fixed(px: f64) LayoutLength {
        return .{ .kind = .length, .px = px };
    }

    pub fn percentage(percent: f64) LayoutLength {
        return .{ .kind = .length, .has_percent = true, .percent = percent };
    }
};

/// What an element of MathML says of its layout that no property of CSS has (LayoutSource.math; MathML Core 3).
///
/// Its lengths are px by now, as the element's own font has them, or a percentage. `auto`: it says none, or one that is not valid.
pub const LayoutMath = extern struct {
    kind: Kind = .row,
    /// Of an `mo` (3.2.4).
    form: Form = .unsaid,
    stretchy: Said = .unsaid,
    symmetric: Said = .unsaid,
    largeop: Said = .unsaid,
    movablelimits: Said = .unsaid,
    /// Of the scripts under a base and over it: they are accents (3.4.2).
    accent: bool = false,
    accent_under: bool = false,
    /// Of an `mo`, and `lspace` of an `mpadded`.
    lspace: LayoutLength = .{},
    rspace: LayoutLength = .{},
    min_size: LayoutLength = .{},
    max_size: LayoutLength = .{},
    /// `linethickness` of an `mfrac` (3.3.2).
    line_thickness: LayoutLength = .{},
    /// How far an `mspace` and an `mpadded` go above the baseline, an `mpadded` below it, and how much higher what is in that stands (3.2.5, 3.3.6).
    height: LayoutLength = .{},
    depth: LayoutLength = .{},
    voffset: LayoutLength = .{},

    pub const Said = enum(u8) { unsaid = 0, no = 1, yes = 2 };
    pub const Form = enum(u8) { unsaid = 0, infix = 1, prefix = 2, postfix = 3 };

    /// Which element it is, by how that is laid out. `row`: an `mrow`, and every other one that stands as it does: an `mstyle`, a `semantics`, one that nobody knows.
    pub const Kind = enum(u8) {
        row = 0,
        /// The `math` element itself.
        math = 1,
        padded = 2,
        space = 3,
        /// An `mtext`: a token that counts as space where an operator looks for its neighbours (3.2.5.1).
        text = 4,
        token = 5,
        operator = 6,
        fraction = 7,
        square_root = 8,
        root = 9,
        sub = 10,
        super = 11,
        sub_super = 12,
        under = 13,
        over = 14,
        under_over = 15,
        multiscripts = 16,
        prescripts = 17,
        cell = 18,
        /// An `mtable`, which is laid out as any other table, and stands by its middle (3.5.1).
        table = 19,

        pub fn isToken(self: Kind) bool {
            return switch (self) {
                .text, .token, .operator => true,
                else => false,
            };
        }
    };
};

/// A step of a calculation of a LayoutLength (src/base/calculation.zig).
pub const LayoutStep = calculation.Step;

/// The computed `display` (CSS Display 4 section 2): its box type, outer
/// and inner display types and list-item flag, and for a layout-internal box
/// which one.
pub const LayoutDisplay = extern struct {
    box: Box = .normal,
    outer: Outer = .inline_,
    inner: Inner = .flow,
    list_item: bool = false,
    internal: Internal = .table_row_group,
    /// Of an absolutely positioned box, whose `outer` is always `block`: it was
    /// inline before that (CSS 2 9.7), so that its static position is on the
    /// line where it is met, not under it (10.3.7).
    was_inline: bool = false,

    pub const Box = enum(u8) { normal = 0, none = 1, contents = 2, internal = 3 };
    pub const Outer = enum(u8) { block = 0, inline_ = 1, run_in = 2 };
    /// `math`: what is in the box are the parts of a formula, which stand by the rules of MathML (LayoutSource.math), a cell of an `mtable` too. `math_text`: it is a
    /// token of one, whose lines are as in a block, and which is as high as what is seen of its letters. (The first four that lay out what is in them each in a way of
    /// its own stand beside one another: one comparison says that it is one of them.)
    pub const Inner = enum(u8) {
        flow = 0,
        flow_root = 1,
        table = 2,
        flex = 3,
        grid = 4,
        /// An element of MathML that lays out its children as its name says (`LayoutSource.math`).
        math = 5,
        /// A token of MathML, whose contents are as those of `flow_root` and which is as high as its letters.
        math_text = 6,
        ruby = 7,

        /// Whether each child is a box with a place of its own, and no block or line of one flow.
        pub inline fn holdsItems(self: Inner) bool { // inline: one comparison
            return @backingInt(self) -% @backingInt(Inner.flex) <= @backingInt(Inner.math) - @backingInt(Inner.flex);
        }

        /// ... or a token.
        pub inline fn isNoFlow(self: Inner) bool { // inline: one comparison
            return @backingInt(self) -% @backingInt(Inner.flex) <= @backingInt(Inner.math_text) - @backingInt(Inner.flex);
        }

        /// Whether it is either of a formula's two.
        pub inline fn isInFormula(self: Inner) bool { // inline: one comparison
            return @backingInt(self) -% @backingInt(Inner.math) <= @backingInt(Inner.math_text) - @backingInt(Inner.math);
        }
    };
    pub const Internal = enum(u8) {
        table_row_group = 0,
        table_header_group = 1,
        table_footer_group = 2,
        table_row = 3,
        table_cell = 4,
        table_column_group = 5,
        table_column = 6,
        table_caption = 7,
        ruby_base = 8,
        ruby_text = 9,
        ruby_base_container = 10,
        ruby_text_container = 11,
    };
};

/// The first available font's generic family, or `none` when the first
/// family is a named one (LayoutStyle.font_family).
pub const LayoutGenericFamily = enum(u8) { none = 0, serif = 1, sans_serif = 2, monospace = 3, cursive = 4, fantasy = 5, system_ui = 6, math = 7, emoji = 8, ui_serif = 9, ui_sans_serif = 10, ui_monospace = 11, ui_rounded = 12, fangsong = 13 };

/// What `font-size-adjust` measures a font by: how high its small letters are, or its capitals; how wide its "0" is, or its U+6C34 (水), or how
/// high that is.
/// `text-spacing-trim` (CSS Text 4 8.5); `auto` is `trim_both` ("it should otherwise use trim-both").
pub const LayoutSpacingTrim = enum(u8) { space_all = 0, normal = 1, space_first = 2, trim_start = 3, trim_both = 4, trim_all = 5 };
/// The language of a text that has ideographs, as far as it says which of the machine's fonts has them (`FallbackRequest.language`): the fonts for Japanese and for Chinese do not say the same of a bracket's empty
/// half. `unsaid`: nobody says it, or it is none of these.
pub const LayoutHan = enum(u8) {
    unsaid = 0,
    japanese = 1,
    simplified = 2,
    traditional = 3,
    hong_kong = 4,
    korean = 5,

    /// That of `language` (BCP 47), as the font files are chosen by it (kit/font_files `Country.of`).
    pub fn of(language: []const u8) LayoutHan {
        var parts = std.mem.splitScalar(u8, language, '-');
        const first = parts.first();
        if (std.ascii.eqlIgnoreCase(first, "ja")) return .japanese;
        if (std.ascii.eqlIgnoreCase(first, "ko")) return .korean;
        // Those of China's languages that have a name of their own.
        const is_chinese = for ([_][]const u8{ "zh", "yue", "wuu", "cmn", "hak", "nan", "gan", "hsn", "lzh" }) |one| {
            if (std.ascii.eqlIgnoreCase(first, one)) break true;
        } else false;
        if (!is_chinese) return .unsaid;
        var out: LayoutHan = if (std.ascii.eqlIgnoreCase(first, "yue")) .hong_kong else if (std.ascii.eqlIgnoreCase(first, "lzh")) .traditional else .simplified;
        while (parts.next()) |part| {
            if (std.ascii.eqlIgnoreCase(part, "Hans")) return .simplified;
            if (std.ascii.eqlIgnoreCase(part, "Hant") and out == .simplified) out = .traditional;
            if (std.ascii.eqlIgnoreCase(part, "TW")) out = .traditional;
            if (std.ascii.eqlIgnoreCase(part, "HK") or std.ascii.eqlIgnoreCase(part, "MO")) out = .hong_kong;
        }
        return out;
    }

    /// A language that says so.
    pub fn tag(self: LayoutHan) []const u8 {
        return switch (self) {
            .unsaid => "",
            .japanese => "ja",
            .simplified => "zh-Hans",
            .traditional => "zh-Hant",
            .hong_kong => "zh-HK",
            .korean => "ko",
        };
    }
};

test "the language of ideographs by its tag" {
    for ([_]struct { []const u8, LayoutHan }{ .{ "ja", .japanese }, .{ "JA-jp", .japanese }, .{ "zh", .simplified }, .{ "zh-CN", .simplified }, .{ "zh-hans-HK", .simplified }, .{ "zh-Hant", .traditional }, .{ "zh-TW", .traditional }, .{ "zh-HK", .hong_kong }, .{ "zh-Hant-HK", .hong_kong }, .{ "yue", .hong_kong }, .{ "ko-KR", .korean }, .{ "en", .unsaid }, .{ "", .unsaid }, .{ "jav", .unsaid } }) |row| {
        try std.testing.expectEqual(row[1], LayoutHan.of(row[0]));
        try std.testing.expectEqual(row[1], LayoutHan.of(row[1].tag()));
    }
}

pub const LayoutAutospace = packed struct(u8) { alpha: bool = false, numeric: bool = false, _: u6 = 0 };
pub const LayoutFontMeasure = enum(u8) { ex_height = 0, cap_height = 1, ch_width = 2, ic_width = 3, ic_height = 4 };

/// `line-height` computed: normal, a number (times font-size), or a length.
pub const LayoutLineHeight = extern struct {
    kind: Kind = .normal,
    value: f64 = 0,

    pub const Kind = enum(u8) { normal = 0, number = 1, length = 2 };
};

/// What of a font a box of text ends at (CSS Inline 3 5.1, `<text-edge>`): its ascent and its
/// descent, how high its capitals or its low letters are, the baseline, or an ideograph's.
pub const TextEdge = enum(u8) { text = 0, cap = 1, ex = 2, alphabetic = 3, ideographic = 4, ideographic_ink = 5 };

/// `vertical-align` computed (CSS 2 10.8.1; CSS Inline 3 4).
pub const LayoutVerticalAlign = extern struct {
    kind: Kind = .baseline,
    /// `alignment-baseline`, of one that stands on the baseline or so far beside it (`length`): which of its own is on the same one of the box around it. `auto`: the one that this has as its
    /// `dominant-baseline`.
    baseline: LayoutBaseline = .auto,
    length: LayoutLength = .{},

    pub const Kind = enum(u8) { baseline = 0, sub = 1, super = 2, text_top = 3, text_bottom = 4, middle = 5, top = 6, bottom = 7, length = 8 };
};

/// CSS Inline 3 3.2. `auto`: the alphabetic one, and the central one on lines that go down with letters that stand (CSS Writing Modes 4 4.2). `middle`: half-way up the small letters.
/// `box_middle`: none of a font, but the middle of the box itself, which stands on the baseline around it (HTML 15.4.3, `<img align="middle">`).
pub const LayoutBaseline = enum(u8) { auto = 0, alphabetic = 1, ideographic = 2, middle = 3, central = 4, mathematical = 5, hanging = 6, text_top = 7, text_bottom = 8, box_middle = 9 };

/// An alignment, computed (CSS Box Alignment 3 4, 5, 6): where a box, or all that a
/// container has, stands in the room there is for it. `flex_start` and `flex_end`
/// are what `flow-start` and `flow-end` are called too.
pub const LayoutAlign = extern struct {
    position: Position = .normal,
    /// Where it does not fit, it stands at the start (4.4, `safe`).
    safe: bool = false,
    /// Where it does not fit, it stands there all the same (4.4, `unsafe`). One that
    /// says neither does so too, but for an absolutely positioned box, which is then
    /// kept in its containing block as far as that goes (4.4.1.2).
    unsafe: bool = false,
    /// `anchor-center` (CSS Anchor Positioning 1 4.2), where `position` is `center`: in the middle of the box's default anchor, if it has one.
    by_anchor: bool = false,

    pub const Position = enum(u8) {
        normal = 0,
        /// `align-self`: what the container's `align-items` says.
        auto = 1,
        stretch = 2,
        baseline = 3,
        last_baseline = 4,
        center = 5,
        start = 6,
        end = 7,
        self_start = 8,
        self_end = 9,
        flex_start = 10,
        flex_end = 11,
        left = 12,
        right = 13,
        space_between = 14,
        space_around = 15,
        space_evenly = 16,
    };
};

/// CSS's computed values of one box, typed, as a layout implementation reads
/// them (LayoutSource.style). Versioned and sized so it can grow without
/// breaking a C caller: Crane fills the fields up to `size`, and later
/// phases add fields at the end (flex and grid, transforms). Absolute
/// lengths are CSS px; percentages stay percentages.
pub const LayoutStyle = extern struct {
    version: u32 = current_version,
    size: u32 = @sizeOf(LayoutStyle),
    display: LayoutDisplay = .{},
    position: Position = .static,
    float: Float = .none,
    clear: Clear = .none,
    box_sizing: BoxSizing = .content_box,
    /// `overflow-clip-margin` (CSS Overflow 3 3.2): the overflow clip edge of
    /// a box that clips there is its edge `overflow_clip_box`, moved out by
    /// this many px. Its initial value on a box that does not. A scroll
    /// container clips at its padding box, whatever this says. (An f32, whose
    /// steps are finer than a browser's 1/64 px up to a margin of 131,072 px:
    /// it fits where the struct had padding.)
    overflow_clip_margin: f32 = 0,
    width: LayoutLength = .{},
    height: LayoutLength = .{},
    min_width: LayoutLength = .{},
    min_height: LayoutLength = .{},
    max_width: LayoutLength = .{ .kind = .none },
    max_height: LayoutLength = .{ .kind = .none },
    /// Physical sides: top, right, bottom, left.
    margin: [4]LayoutLength = @splat(LayoutLength.fixed(0)),
    padding: [4]LayoutLength = @splat(LayoutLength.fixed(0)),
    inset: [4]LayoutLength = @splat(LayoutLength{}),
    /// Used border widths: 0 where the side's style is none or hidden
    /// (Backgrounds 3 3.3).
    border: [4]f64 = @splat(0),
    overflow_x: Overflow = .visible,
    overflow_y: Overflow = .visible,
    /// Paint containment (CSS Contain 2 3.4: `contain: paint`, `content` or
    /// `strict`, or `content-visibility`), none on a box it has no effect on
    /// (an inline box, an internal table box that is no cell): what overflows
    /// the box is clipped at its overflow clip edge, as by `overflow: clip`.
    paint_containment: bool = false,
    /// Layout containment (3.3: `contain: layout`, `content` or `strict`, or
    /// `content-visibility`), on the boxes that paint containment has an
    /// effect on: what overflows the box is in no scrollable overflow, and it
    /// has no baseline. With either of the two the box holds its contents: it
    /// is an independent formatting context, a stacking context, and the
    /// containing block of the absolutely and the fixed positioned boxes in
    /// it. A box that skips its contents (`content_visibility_hidden`) has the
    /// two set.
    layout_containment: bool = false,
    visibility: BoxVisibility = .visible,
    pointer_events_none: bool = false,
    z_index_auto: bool = true,
    /// The edge of the box that `overflow_clip_margin` is measured from.
    overflow_clip_box: ClipBox = .padding_box,
    z_index: i32 = 0,
    font_size: f64 = 16,
    line_height: LayoutLineHeight = .{},
    /// The generic family that ends the `font-family` list: `serif`, `sans_serif`,
    /// `monospace` or `system_ui`, which there is a font for everywhere (`none`:
    /// the list has none of these - the user agent's default font then).
    font_generic: LayoutGenericFamily = .none,
    /// The list's families before that one, ASCII-lowercased and comma-separated
    /// (a name that has no room is left out: of the lists on 43 much visited sites
    /// a third is longer than 64 bytes, and those of one of them are longer than
    /// 128): which of them is available is the renderer's to decide. The other
    /// generic families are among them by their names (`ui-sans-serif`,
    /// `cursive`): one without a font "must be treated as not matching anything",
    /// and the next family counts (CSS Fonts 4 2.1.3).
    font_family: [128]u8 = @splat(0),
    font_family_len: u8 = 0,
    font_italic: bool = false,
    font_size_adjust_by: LayoutFontMeasure = .ex_height,
    font_weight: f32 = 400,
    /// `font-size-adjust` (CSS Fonts 5 3.4): what the measure `font_size_adjust_by` of a font is to be, as a part of `font_size`. Each font is set in the
    /// size in which it is, and a `line_height` that is a number is of `font_size` still. Negative: `none`.
    font_size_adjust: f64 = -1,
    /// Used: `normal` is 0.
    letter_spacing: f64 = 0,
    word_spacing: f64 = 0,
    /// How the letters stand on the lines: along them, or as `text-orientation` says where `writing_mode` is `vertical_rl` or `vertical_lr` and it is not
    /// `sideways` (CSS Writing Modes 4 5.1). What is on such a line is aligned by its middle, the central baseline (4.2).
    letters: Letters = .along_lines,
    /// `writing_mode` is one of the two `sideways` ones: `sideways-rl` has the lines of `vertical-rl`, and is another mode all the same (3.2).
    is_sideways: bool = false,
    /// `text-combine-upright: all` where `writing_mode` is `vertical_rl` or `vertical_lr`: each text of the element is one upright letter, a square of an em with all of the text in it,
    /// beside one another (9.1).
    combines: bool = false,
    /// A rule is for the ::first-letter of this block container (`LayoutSource.letterStyle`).
    first_letter: FirstLetter = .as_it_is,
    /// A rule is for its ::first-line (`LayoutSource.onFirstLine`).
    has_first_line: bool = false,
    text_indent: LayoutLength = LayoutLength.fixed(0),
    /// `hanging`: the lines have it that have none without the word, and the others none.
    indent_hangs: bool = false,
    /// `each-line`: a line behind a forced break has it as the first one.
    indents_each: bool = false,
    text_align: TextAlign = .start,
    /// Of the last line of a block, and of one that a line break ends.
    text_align_last: TextAlignLast = .auto,
    /// `text_align`, which is left, center or right then, is of the blocks in the box too (HTML 15.2 "align descendants": `<center>`, and `align` on
    /// a `<div>`, a row or a cell; the browsers' `-webkit-center` and its like): one in the flow with no automatic margin stands so in the room beside it.
    aligns_blocks: bool = false,
    text_transform: TextTransform = .none,
    /// `font-variant-caps`: which letters are shown as small capitals where a font has none of its own (`LayoutFace.has_small_capitals`), which are its capitals in a smaller size then (CSS Fonts 4
    /// 6.6). `font-synthesis-small-caps: none` says that they stay as they are.
    capitals: Capitals = .as_written,
    /// `font-variant-emoji`: whether a character that is an emoji and a letter of a text is shown as the one or the other, where the text says nothing of it (UTS #51's variation selectors).
    emojis: Emojis = .normal,
    /// `math-style: compact` and `math-shift: compact` (MathML Core 4.3, 4.4): a formula is to be no higher than it needs to, and its superscripts are raised less.
    math_compact: bool = false,
    math_cramped: bool = false,
    /// `font-kerning: none`: nothing stands between two letters of an installed font beside their advances. (Of a font of the page's own its `FontAdvances` say that already.)
    without_kerning: bool = false,
    white_space_collapse: WhiteSpaceCollapse = .collapse,
    text_wrap_mode: TextWrapMode = .wrap,
    text_wrap_style: TextWrapStyle = .auto,
    /// `text-emphasis`: there is a mark half as large as the letters over each of them, or under it, for which a line has room: "as if the emphasis marks were ruby annotations"
    /// (CSS Text Decoration 3 3.4). `emphasis_mark` is the character that they are, for it may be in another font than the letters.
    emphasis: Emphasis = .none,
    emphasis_mark: u32 = 0,
    /// `ruby-position: under` (CSS Ruby 1 4.1): what the box says of a base stands under it.
    ruby_under: bool = false,
    /// `ruby-align` (4.3): how the narrower of a base and what is said of it stands beside the other.
    ruby_align: RubyAlign = .space_around,
    /// `ruby-overhang` is `spaces`: a small text goes over the spaces beside its own alone, and not over letters (CSS Ruby 1 5.1). Inherited.
    ruby_over_spaces: bool = false,
    /// Between which letters a justified line has room (CSS Text 4 7.4).
    text_justify: TextJustify = .auto,
    /// For a layout alone, of the box around such a one: its letters stand apart, so that its line is full. A source leaves it.
    spreads: bool = false,
    /// `wrap-inside: avoid` of an inline box (CSS Text 4 5.4): a line ends in it where there is no other place for that.
    avoids_wrap: bool = false,
    /// `white-space-trim` of an inline box (4.2): the spaces that collapse before it, behind it, and at both of its ends in it are none.
    trims_before: bool = false,
    trims_behind: bool = false,
    trims_inside: bool = false,
    word_break: WordBreak = .normal,
    line_break: LineBreak = .auto,
    /// The text is in a language that is written in Chinese or Japanese (CSS
    /// Text 3 Appendix F), in which `line-break: normal` and `loose` allow more:
    /// said with these two, and with no other.
    line_break_ideographic: bool = false,
    /// `text-autospace` (CSS Text 4 8.4): between an ideograph and a letter of another script, or a digit, is an eighth of an em.
    autospace: LayoutAutospace = .{},
    /// `text-spacing-trim`: where a mark of Chinese or Japanese loses its empty half (html_layout/trims.zig).
    spacing_trim: LayoutSpacingTrim = .normal,
    /// The language of the text, where who measures one that has no box says it; of a box the layout asks when it needs it (`LayoutSource.hanOf`).
    han: LayoutHan = .unsaid,
    /// `tab-size` (CSS Text 4 4.4): how far one tab stop of the lines of a block container is behind the other, in advances of its space, or in px where `tab_in_px`.
    tab_size: f32 = 8,
    tab_in_px: bool = false,
    /// `hyphenate-character` (6.3.2): what a line shows behind a word that it breaks, in UTF-8; `auto_hyphen` for the font's hyphen. (One that is longer than this has room for is cut off
    /// behind a letter.)
    hyphen_text: [12]u8 = @splat(0),
    hyphen_len: u8 = auto_hyphen,
    /// `none`: no line ends at a soft hyphen, U+00AD. With the other two one may,
    /// and shows a hyphen there (CSS Text 3 5.3); a renderer that has rules for the
    /// words of a language ends lines by them under `auto`.
    hyphens: Hyphens = .manual,
    overflow_wrap: OverflowWrap = .normal,
    direction: Direction = .ltr,
    /// `unicode-bidi` (CSS Writing Modes 4 2.2): the controls that an inline box
    /// stands for in the text that the Unicode Bidirectional Algorithm has.
    unicode_bidi: UnicodeBidi = .normal,
    writing_mode: WritingMode = .horizontal_tb,
    /// For a layout alone, which may keep a style as it is seen from a box whose lines are not horizontal, and say here how it did. A source leaves it 0.
    space: u8 = 0,
    vertical_align: LayoutVerticalAlign = .{},
    list_style_position: ListStylePosition = .outside,
    /// `list-style-type` is `none`, and `list-style-image` is too or its picture is not
    /// there: a list item with them has no ::marker (CSS Lists 3 3.4), and with nothing
    /// on a line no height for one. (APPROXIMATION: one whose ::marker has a `content`
    /// has it still, GitHub #1712.)
    list_style_none: bool = false,
    /// `aspect-ratio`: `auto` (a replaced element's natural ratio) and/or a
    /// ratio; 0 is none.
    aspect_ratio_auto: bool = true,
    aspect_ratio: f64 = 0,
    /// `content-visibility: hidden` skips its contents (CSS Contain 2 4).
    content_visibility_hidden: bool = false,
    /// `margin-trim` (CSS Box 4 3.3): a block container truncates its first
    /// block-level child's block-start margin, its last one's block-end
    /// margin, and the margins collapsed with them.
    margin_trim_block_start: bool = false,
    margin_trim_block_end: bool = false,
    /// Size containment (CSS Contain 2 3.1, 3.2: `contain: size` or
    /// `strict`, `inline-size`, `content-visibility: hidden`, or a size query
    /// container's `container-type`), none on a box it has no effect on (a
    /// table, an internal table box, an inline box): the box is sized as if
    /// it had no contents, then by `contain-intrinsic-size`.
    size_containment: SizeContainment = .none,
    /// `contain-intrinsic-width` and `-height` (CSS Sizing 4 5.1) in px; a
    /// negative value is `none`. `auto <length>` gives its length, or, of a
    /// box that skips its contents, the size that the element remembers from
    /// before it did (5.2.1).
    contain_intrinsic_width: f64 = -1,
    contain_intrinsic_height: f64 = -1,
    /// The box keeps one line when it has no in-flow content: an editing
    /// host (HTML's contenteditable), so a caret has a line to sit on -
    /// Blink's LayoutBlock::HasLineIfEmpty, Gecko's and WebKit's editable
    /// blocks alike.
    line_if_empty: bool = false,
    /// Of a flex and a grid container: there are lines in its gaps (`GapLines`), which its layout keeps something for.
    has_rules: bool = false,
    /// A select with `appearance: base-select` (HTML's customizable select):
    /// not a replaced box but its own children's; `picker_open` while it
    /// matches :open (its picker shows its options), and until its picker has
    /// faded out.
    base_select: bool = false,
    picker_open: bool = false,
    /// `appearance: none` (CSS Basic UI 4 7.2), the initial value, which HTML's
    /// controls do not have: one with it looks as its other properties say, and
    /// stands on a line as any replaced box does.
    appearance_none: bool = true,
    /// `field-sizing: content` (CSS Forms 1 7.1): a control is as large as the text that it shows.
    fits_contents: bool = false,
    /// A box to tick with a ::before or an ::after, which the page draws itself then (`appearance: none`): it is no replaced box, and these are what is in it.
    holds_generated: bool = false,
    /// Which of an inline-level box's baselines it is aligned by (CSS Inline 3
    /// 4.2.1): `auto` is the last one's of an inline-block, and the first one's of
    /// a flex or grid container and of a table.
    baseline_source: BaselineSource = .auto,
    /// `dominant-baseline`: which baseline of its font what is in it stands on. Inherited.
    dominant_baseline: LayoutBaseline = .auto,
    /// `text-box-trim` (CSS Inline 3 6.2): the first line of a block container begins at
    /// the edge of its letters that `text_box_over` names, and its last one ends at that
    /// which `text_box_under` names; an inline box reaches from the one to the other.
    text_box_trim_start: bool = false,
    text_box_trim_end: bool = false,
    /// `text-box-edge` (6.3), of which `auto` is `text`.
    text_box_over: TextEdge = .text,
    text_box_under: TextEdge = .text,
    /// `initial-letter` (CSS Inline 3 7.3) of a ::first-letter: as high as so many lines, 0 where it is `normal`; and so many lines go down with it, 0 where that is the same number without its
    /// fraction (`drop`), 1 for `raise`.
    initial_size: f32 = 0,
    initial_sink: u32 = 0,
    /// `overflow-anchor: none` (CSS Scroll Anchoring 1 3): neither the box nor what is in it keeps the place that a scroll container around it is scrolled to, and as a
    /// scroll container it is not held.
    overflow_anchor_none: bool = false,
    /// `table-layout: fixed` (CSS Tables 3 3.5.1): a table with it and with a width
    /// is as wide as that says, however wide what is in it is.
    table_layout_fixed: bool = false,
    /// `border-collapse: collapse` of a table: two cells beside one another have one
    /// border between them (CSS Tables 3 3.6), and its cells no spacing. What a part of
    /// the table says itself counts for nothing.
    border_collapse: bool = false,
    /// `caption-side: bottom` of a caption: it is below its table.
    caption_bottom: bool = false,
    /// The sides whose `border-style` is `hidden`, the top one's bit the lowest, then the
    /// right, the bottom and the left one's: where borders collapse there is none on such
    /// a side, whatever the box beside it has. (Its width in `border` is 0 as that of a
    /// `none` one, which gives way to any other.)
    border_hidden: u8 = 0,
    /// A flex container's main axis, and whether its items go on on another line
    /// where one is full (CSS Flexbox 1 5.1, 5.2). The initial values for any other
    /// box.
    flex_direction: FlexDirection = .row,
    flex_wrap: FlexWrap = .nowrap,
    /// How many lines there are at the least where they are balanced, and how many share what there is across them where they wrap (CSS Flexbox 2 6.1).
    flex_line_count: u16 = 1,
    /// How a flex container places its items and its lines, and what is between
    /// them (CSS Box Alignment 3 5, 6 and 8; `normal` gaps are 0): the initial
    /// values for any other box.
    justify_content: LayoutAlign = .{},
    align_content: LayoutAlign = .{},
    align_items: LayoutAlign = .{},
    /// What `justify_self: auto` is of a block in it, and of a positioned child without insets.
    justify_items: LayoutAlign = .{},
    column_gap: LayoutLength = LayoutLength.fixed(0),
    row_gap: LayoutLength = LayoutLength.fixed(0),
    /// What an item says to its container (CSS Flexbox 1 7.2, 8.3; CSS Display 4
    /// 4.1), whatever the box is in: who lays it out as anything else reads none of
    /// it. `flex_basis` alone may be `.content`. The first two are an absolutely
    /// positioned box's too, in its containing block (CSS Position 3 4.3), and
    /// `justify_self` is a block's, in the room beside it (CSS Align 3 6.1.1).
    align_self: LayoutAlign = .{ .position = .auto },
    justify_self: LayoutAlign = .{ .position = .auto },
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,
    /// `-webkit-box-flex`: how much it grows and shrinks in a `-webkit-box`, where it does neither if nothing is said.
    box_flex: f32 = 0,
    order: i32 = 0,
    /// `-webkit-box-ordinal-group`: its `order` there.
    box_order: i32 = 1,
    flex_basis: LayoutLength = .{},
    /// A multi-column container (CSS Multi-column Layout 1 3): how many columns it has at the most, and how wide each is at the least, in px. 0 and not a
    /// number are `auto`, which both are in any other box. Its `column_gap` is 1em where that is `normal`.
    column_count: u32 = 0,
    column_width: f64 = std.math.nan(f64),
    /// How high each is (CSS Multi-column Layout 2 4.2), not a number where that is `auto`; and whether those that the container has no room for beside one
    /// another make a new line of columns below the first (`column-wrap`, 4.4), as far away as `row_gap`, which is 1em for `normal` too.
    column_height: f64 = std.math.nan(f64),
    columns_wrap: bool = false,
    /// `image-orientation: none`: its picture is as the file has it (`NaturalSize.is_sideways`).
    pictures_as_stored: bool = false,
    /// `display: -webkit-box`, whose items have no `align-self`: what they are aligned by is the container's alone.
    is_webkit_box: bool = false,
    /// `column-fill: auto`: one column is filled after the other. Else they are about as high as each other.
    column_fill_auto: bool = false,
    /// `column-span: all`: the box stands across the columns that it is in.
    column_span: bool = false,
    /// What the box says of a break between two columns before it, after it and in it (CSS Fragmentation 3 3.1, 3.2), and how many of a block's lines are to
    /// stand together before one and after it (3.3).
    break_before: ColumnBreak = .auto,
    break_after: ColumnBreak = .auto,
    avoids_break: bool = false,
    /// The same of a break between two sheets of paper.
    avoids_page_break: bool = false,
    /// `box-decoration-break: clone`: each piece of the box, on a line or in a column, has its margin, its border and its padding on all sides (CSS Fragmentation 3 5.4).
    frames_each_piece: bool = false,
    orphans: u16 = 2,
    widows: u16 = 2,
    /// `border-spacing` of a table, in px: between two columns, and between two rows.
    border_spacing: [2]f64 = @splat(0),
    /// An HTML details element: its first summary child is laid out first, and the rest in a block of their own (the two slots of
    /// its shadow tree, HTML 15.5.5). `details_open` while it has its `open` attribute: without it that block skips its contents,
    /// as `content-visibility: hidden` does.
    details: bool = false,
    details_open: bool = false,
    /// That block has a style of its own, of ::details-content (CSS Pseudo 4 4.4.1): `LayoutSource.children` has a node for it, behind ::before, which no other children are read of.
    details_own: bool = false,
    /// Any containment is active on the box (CSS Contain 2 2: layout, paint,
    /// style, size or inline-size - from `contain`, `content-visibility` or
    /// `container-type`). An `html` or `body` box with one keeps the body's
    /// overflow on the body: it does not propagate to the viewport.
    contained: bool = false,
    /// The box is rendered in the top layer (CSS Position 4 3.1): of an element
    /// there (a popover that shows, a modal dialog, a fullscreen element) or
    /// its ::backdrop. It is absolutely positioned: in the viewport when
    /// `position` is fixed, else in the initial containing block, whatever is
    /// around it in the tree, and its static position is their top left
    /// corner. Nothing around it clips it, moves it or is above it: it is
    /// painted after the page, as a stacking context, in the order of the top
    /// layer (LayoutSource.topLayer), a backdrop right below its element. An
    /// element there has a box of its own: `display: contents` computes to
    /// `block`, so that none of what is in it has this style.
    top_layer: bool = false,
    /// What is in the element may ask how large the content box of this box is
    /// (CSS Conditional 5 5.1: a size query container). A renderer reads nothing
    /// of that - no children, no style, no text - before it has told the source
    /// (LayoutSource.containerSized) the size that the box has in this layout,
    /// or, for one that keeps its boxes, had in the last one: it lays the box out
    /// as if it were empty, which is as large on the axes that are asked for
    /// (`size_containment`), and its contents after it was told. A `br` and a `wbr`
    /// are none, whatever their style says: they are a part of the text around them.
    size_container: bool = false,
    /// Which of the positioned boxes in it the box is the containing block of for
    /// a transform, a perspective or a filter that it has, or that `will-change`
    /// says it will have. (One that is positioned itself holds the absolute ones,
    /// and one with containment all of them.)
    holds: Holds = .nothing,
    /// The box makes a stacking context by an opacity, a filter, a blend mode, a
    /// clip path or a mask, or isolates what is in it: it is painted, and hit,
    /// above what is in the flow (CSS 2 Appendix E, step 8). An inline box too. One
    /// that holds what is positioned in it (`holds`, containment) is another.
    stacks: bool = false,
    /// It is mixed with what is under it in its stacking context, which is a picture of its own by that (Compositing 1 3.1).
    blends: bool = false,
    /// The box, or what is in it, is somewhere else than the layout has it:
    /// `LayoutSource.transform` says where. A layout does not read more of it: the
    /// matrix is asked for by who asks where the box is.
    transformed: bool = false,
    /// `transform-style: preserve-3d`: the boxes in it are in its space, not
    /// drawn flat on it (CSS Transforms 2 4).
    preserves_3d: bool = false,
    /// `backface-visibility: hidden`: a box that shows its back is not seen, nor
    /// hit.
    hides_back: bool = false,
    /// It has a clip path: what that leaves out of the box, and of all that is in it,
    /// is neither seen nor hit (LayoutSource.clipPathAt). No layout reads it.
    clip_path: bool = false,
    /// Of a float: another number for another shape that lines go around (LayoutSource.floatShape). 0: its margin box.
    float_shape: u32 = 0,
    /// Another number for another `object-view-box` (CSS Images 5 3.1), which LayoutSource.naturalSize goes by; 0 for none.
    object_view: u32 = 0,
    /// The button of a file's control.
    file_button: FileButton = .{},
    /// How many lines of its block formatting context a line-clamp container shows
    /// (CSS Overflow 4 5.2, 5.3.1): what comes after them is cut off. `maxInt` for
    /// one that names no number, 0 for a box that is none.
    line_clamp: u32 = 0,
    /// A grid container's tracks, their lines and its areas (CSS Grid 2 7): null for
    /// one that says nothing of them, and for any other box.
    grid: ?*const LayoutGrid = null,
    /// Where the box is to be in a grid (8.3), whatever it is in: null for one that says
    /// nothing. This and `grid` are the source's, as `steps` are.
    placement: ?*const LayoutPlacement = null,
    /// What it says of anchors (CSS Anchor Positioning 1): null for one that says nothing of them. The source's, as `steps` are.
    anchors: ?*const LayoutAnchors = null,
    /// The steps of its lengths that are calculations (`LayoutLength`), the
    /// source's, until it is asked for the next style: a layout that keeps the
    /// style copies them.
    step_count: u16 = 0,
    /// The pictures among what is written in a pseudo-element's box (LayoutSource.text), in their order: `content: url()` and a `list-style-image`
    /// (CSS Content 3 2, CSS Lists 3 3.3; GitHub #1708). Only those that have come: another one comes as another style. The source's, as `steps` are.
    picture_count: u16 = 0,
    /// The first of `pictures` is all that the element shows, in its own place: "replaces the element's contents" (CSS Content 3 2, `content: url()` on an element).
    is_picture: bool = false,
    steps: ?[*]const LayoutStep = null,
    pictures: ?[*]const LayoutPicture = null,
    /// The page's own fonts that the style's list of families names and that are
    /// there; null for none. An installed font of such a family's name is not meant:
    /// that name is not in `font_family` (`textMetrics` says which are). A layout that
    /// does not read this measures a text by the installed fonts of the list alone,
    /// as one that is still on its way is shown.
    ///
    /// The source's: a layout that keeps the style retains them, and releases them
    /// with it.
    fonts: ?*LayoutFonts = null,

    /// Whether the box holds its contents, the fixed positioned ones too: it
    /// has paint or layout containment. Asked of every box that is laid out.
    pub inline fn holdsContents(self: *const LayoutStyle) bool {
        return !self.allZero(&.{ "paint_containment", "layout_containment" });
    }

    /// Whether these fields, of a byte each, are all zero: they stand beside
    /// one another, and are read as one word.
    pub inline fn allZero(self: *const LayoutStyle, comptime fields: []const []const u8) bool {
        const at = @offsetOf(LayoutStyle, fields[0]);
        comptime for (fields, 0..) |field, i| {
            std.debug.assert(@offsetOf(LayoutStyle, field) == at + i and @sizeOf(@FieldType(LayoutStyle, field)) == 1);
        };
        const Word = @Int(.unsigned, 8 * fields.len);
        return std.mem.readInt(Word, std.mem.asBytes(self)[at..][0..fields.len], .native) == 0;
    }

    pub const current_version: u32 = 1;

    pub const SizeContainment = enum(u8) { none = 0, inline_size = 1, size = 2 };

    pub const BaselineSource = enum(u8) { auto = 0, first = 1, last = 2 };

    pub const UnicodeBidi = enum(u8) { normal = 0, embed = 1, isolate = 2, bidi_override = 3, isolate_override = 4, plaintext = 5 };

    pub const FlexDirection = enum(u8) { row = 0, row_reverse = 1, column = 2, column_reverse = 3 };
    pub const FlexWrap = enum(u8) {
        nowrap = 0,
        wrap = 1,
        wrap_reverse = 2,
        balance = 3,
        balance_reverse = 4,

        /// Whether its lines are as long as one another, as far as that goes (CSS Flexbox 2 9.7).
        pub fn balances(self: FlexWrap) bool {
            return self == .balance or self == .balance_reverse;
        }
    };
    /// `of_two`: it is in Dutch, whose "ij" is one letter.
    pub const FirstLetter = enum(u8) { as_it_is, of_one, of_two };

    pub const TextJustify = enum(u8) { auto, none, inter_word, inter_character };

    pub const RubyAlign = enum(u8) { space_around, start, center, space_between };

    pub const Emphasis = enum(u8) { none, over, under };

    /// `avoid` and `always` are of columns and of sheets of paper, `left` and `right` of the side that a sheet of a bound book is on.
    pub const ColumnBreak = enum(u8) { auto = 0, avoid = 1, always = 2, avoid_column = 3, column = 4, avoid_page = 5, page = 6, left = 7, right = 8 };

    pub const Position = enum(u8) { static = 0, relative = 1, absolute = 2, fixed = 3, sticky = 4 };
    pub const Holds = enum(u8) {
        nothing = 0,
        /// The absolutely positioned ones: `will-change: position` (CSS Will Change
        /// 1 3).
        absolute = 1,
        /// All, if it is the box of a "transformable element" (CSS Transforms 1 3),
        /// which an inline box is not: the renderer knows which box is one.
        transformable = 2,
        /// All, whichever box it is: a filter (Filter Effects 1 5).
        any = 3,
    };
    pub const Float = enum(u8) { none = 0, left = 1, right = 2 };
    pub const Clear = enum(u8) { none = 0, left = 1, right = 2, both = 3 };
    pub const BoxSizing = enum(u8) { content_box = 0, border_box = 1 };
    pub const ClipBox = enum(u8) { padding_box = 0, content_box = 1, border_box = 2 };
    pub const auto_hyphen = 0xff;

    pub const Overflow = enum(u8) { visible = 0, hidden = 1, clip = 2, scroll = 3, auto = 4 };
    pub const BoxVisibility = enum(u8) { visible = 0, hidden = 1, collapse = 2 };
    pub const Letters = enum(u8) { along_lines = 0, mixed = 1, upright = 2 };
    /// `normal`: as the font has them. `text`, `emoji`: as if each had U+FE0E behind it, or U+FE0F. `unicode`: the one or the other, whichever Unicode says is its own look (CSS Fonts 4 6.12).
    pub const Emojis = enum(u8) { normal = 0, text = 1, emoji = 2, unicode = 3 };
    /// `small` are the small letters (`small-caps`, `petite-caps`), `all` those and the capitals (`all-small-caps`, `all-petite-caps`), `large` the capitals alone (`unicase`).
    pub const Capitals = enum(u8) { as_written = 0, small = 1, all = 2, large = 3 };
    pub const TextAlign = enum(u8) { start = 0, end = 1, left = 2, right = 3, center = 4, justify = 5, match_parent = 6 };
    /// `auto`: as `text_align` has the others, and at the start where that is `justify`.
    pub const TextAlignLast = enum(u8) { auto = 0, start = 1, end = 2, left = 3, right = 4, center = 5, justify = 6, match_parent = 7 };
    /// Which of the places a line may end at (CSS Text 4 5.3): `auto` the last one that has room, `balance` so that the lines are as long as one another, `pretty` so that the last
    /// one is not a word alone.
    pub const TextWrapStyle = enum(u8) { auto = 0, balance = 1, pretty = 2 };
    /// `other`: letters that none of the three says, `full-width` or `full-size-kana` among them (`LayoutSource.shownText`).
    pub const TextTransform = enum(u8) { none = 0, uppercase = 1, lowercase = 2, capitalize = 3, other = 4 };
    pub const WhiteSpaceCollapse = enum(u8) { collapse = 0, preserve = 1, preserve_breaks = 2, preserve_spaces = 3, break_spaces = 4, discard = 5 };
    pub const TextWrapMode = enum(u8) { wrap = 0, nowrap = 1 };
    /// `manual`: `normal`, but where a language has no spaces between its words no line ends between two of them (CSS Text 4 6.1).
    pub const WordBreak = enum(u8) { normal = 0, break_all = 1, keep_all = 2, break_word = 3, manual = 4 };
    pub const LineBreak = enum(u8) { auto = 0, loose = 1, normal = 2, strict = 3, anywhere = 4 };
    pub const Hyphens = enum(u8) { none = 0, manual = 1, auto = 2 };
    pub const OverflowWrap = enum(u8) { normal = 0, break_word = 1, anywhere = 2 };
    pub const Direction = enum(u8) { ltr = 0, rtl = 1 };
    /// The last five are no value of the property: a source says none of them. They are what a layout may have a mode for that is seen from a box whose own
    /// lines are not horizontal, where a line may begin at the other end, and the first one be below the others.
    pub const WritingMode = enum(u8) { horizontal_tb = 0, vertical_rl = 1, vertical_lr = 2, sideways_rl = 3, sideways_lr = 4, horizontal_bt = 5, mirrored_tb = 6, mirrored_bt = 7, mirrored_vertical_rl = 8, other_tb = 9 };
    pub const ListStylePosition = enum(u8) { outside = 0, inside = 1 };

    /// The named families, comma-separated (empty when the list starts
    /// with a generic family).
    pub fn family(self: *const LayoutStyle) []const u8 {
        return self.font_family[0..self.font_family_len];
    }
};

/// What a style says of anchors (CSS Anchor Positioning 1): which names its box has for the boxes that are placed by it, and which anchors
/// its own insets, margins and sizes are by, where it is absolutely positioned.
///
/// A name is a number here, which two that are the same have: a hash of it. 0 is no name. It is one of the tree that says it, the document's (0) or a shadow tree.
pub const LayoutAnchors = extern struct {
    /// `anchor-name` (2.1).
    names: ?[*]const Name = null,
    /// `anchor-scope` (2.2): the names that nobody outside of the element finds in it, and that nothing in it finds outside. `all` is one without a number:
    /// every name of its tree.
    scopes: ?[*]const Name = null,
    /// For each shadow tree that a name is asked for in, `tree`, the one around it, `name`: that one's names are seen in it too ("loosely matched").
    around: ?[*]const Name = null,
    /// What its lengths ask of anchors: the steps of a calculation have the numbers of these (`LayoutStep.Kind.question`), and such a length has a percentage
    /// for whoever asks, so that nobody takes it for a known one.
    questions: ?[*]const Question = null,
    name_count: u32 = 0,
    scope_count: u32 = 0,
    question_count: u32 = 0,
    around_count: u32 = 0,
    /// `position-anchor` (2.4), `normal` being `none` or `auto` here.
    default: Default = .none,
    default_name: Name = .{},
    /// Its implicit anchor element (2.4.1), `.none` where it has none.
    implicit: LayoutNode = .none,
    /// `position-area` (3.1).
    area: Area = .{},
    /// `position-try-fallbacks` (6.1), but for those of an `@position-try` rule that there is not: "this value has no effect".
    options: ?[*]const Option = null,
    option_count: u32 = 0,
    /// `position-try-order` (6.2).
    order: Order = .normal,
    /// `position-visibility` (6.6); `always` is none of the three.
    sight: Sight = .{},

    /// When nobody sees the box, nor what is in it.
    pub const Sight = packed struct(u8) {
        /// Where it asks for its default anchor, and there is none.
        anchor_valid: bool = false,
        /// Where its default anchor is not seen itself, or is cut off as a whole by what is between it and the box's containing block.
        anchor_visible: bool = true,
        /// Where it has no room, its fallbacks neither.
        no_overflow: bool = false,
        _: u5 = 0,
    };

    pub const Name = extern struct { name: u64 = 0, tree: u64 = 0 };

    pub const Order = enum(u8) { normal, most_width, most_height, most_block_size, most_inline_size };

    /// Another way to place the box, for when it has no room: the same with another area, or turned over.
    pub const Option = extern struct {
        area: Area = .{},
        tactics: [5]Tactic = @splat(.flip_block),
        tactic_count: u8 = 0,
        /// The style of the box by an `@position-try` rule (6.4), which the tactics are of then: of its insets, its margins, its sizes, its self-alignment and its
        /// `anchors` alone, whose own options say nothing. Null for the box's own style.
        style: ?*const LayoutStyle = null,
        /// There is no rule of that name: "the option is skipped", and takes its place in the list alone.
        is_none: bool = false,
    };
    pub const Tactic = enum(u8) { flip_block, flip_inline, flip_start, flip_x, flip_y };

    pub fn optionsOf(self: *const LayoutAnchors) []const Option {
        return if (self.options) |options| options[0..self.option_count] else &.{};
    }

    /// Which of the three rows and which of the three columns that the default anchor makes of the containing block are the box's own one.
    pub const Area = extern struct {
        first: Part = .{},
        second: Part = .{},
        is_said: bool = false,

        pub const Part = extern struct {
            axis: Axis = .block,
            /// The first one and the last one, the one at the start being 0: on the left, or at the top, of `x` and `y`.
            low: u8 = 0,
            high: u8 = 2,
            /// Which way `x` and `y` begin.
            from: From = .page,
        };
        pub const Axis = enum(u8) { block, @"inline", self_block, self_inline, x, y };
        pub const From = enum(u8) { page, container, itself };

        /// Of two keywords as CSS has them, both always said, the one of the block axis or of the horizontal one first (3.1.2).
        pub fn of(first: []const u8, second: []const u8) Area {
            var out: Area = .{ .first = partOf(first) orelse .{}, .second = partOf(second) orelse .{}, .is_said = true };
            // "If the other keyword is unambiguous about its axis, then the ambiguous keyword is referring to the opposite axis"; else the first is the block axis.
            const one = axisOf(first);
            const other = axisOf(second);
            out.first.axis = one orelse if (other) |its| opposite(its) else if (std.mem.indexOf(u8, first, "self") != null) .self_block else .block;
            out.second.axis = other orelse if (one) |its| opposite(its) else if (std.mem.indexOf(u8, second, "self") != null) .self_inline else .@"inline";
            return out;
        }

        fn opposite(axis: Axis) Axis {
            return switch (axis) {
                .block => .@"inline",
                .@"inline" => .block,
                .self_block => .self_inline,
                .self_inline => .self_block,
                .x => .y,
                .y => .x,
            };
        }

        fn axisOf(keyword: []const u8) ?Axis {
            const is_self = std.mem.indexOf(u8, keyword, "self-") != null;
            for ([_][]const u8{ "left", "right", "x-" }) |own| if (std.mem.indexOf(u8, keyword, own) != null) return .x;
            for ([_][]const u8{ "top", "bottom", "y-" }) |own| if (std.mem.indexOf(u8, keyword, own) != null) return .y;
            if (std.mem.indexOf(u8, keyword, "block-") != null) return if (is_self) .self_block else .block;
            if (std.mem.indexOf(u8, keyword, "inline-") != null) return if (is_self) .self_inline else .@"inline";
            return null;
        }

        fn partOf(keyword: []const u8) ?Part {
            const ends = struct {
                fn with(word: []const u8, end: []const u8) bool {
                    return std.mem.endsWith(u8, word, end);
                }
            }.with;
            if (ends(keyword, "all")) return .{};
            if (ends(keyword, "center")) return .{ .low = 1, .high = 1 };
            const spans = std.mem.startsWith(u8, keyword, "span-");
            const is_first = ends(keyword, "start") or ends(keyword, "left") or ends(keyword, "top");
            const is_page = !ends(keyword, "start") and !ends(keyword, "end");
            return .{
                .low = if (is_first) 0 else if (spans) 1 else 2,
                .high = if (!is_first) 2 else if (spans) 1 else 0,
                .from = if (is_page) .page else if (std.mem.indexOf(u8, keyword, "self-") != null) .itself else .container,
            };
        }
    };

    pub const Default = enum(u8) { none = 0, auto = 1, named = 2, match_parent = 3 };

    /// An `anchor()` (3.2) or an `anchor-size()` (5.1).
    pub const Question = extern struct {
        /// The anchor's name; without a number for the box's default anchor.
        name: Name = .{},
        what: What = .part,
        /// Of `part`: how far from its start to its end, 1 being all of the way.
        part: f64 = 0,

        pub const What = enum(u8) {
            // A place: an edge of the anchor, or between two of them.
            part = 0,
            self_start,
            self_end,
            inside,
            outside,
            top,
            right,
            bottom,
            left,
            // A size: of the axis of the property that asks, or another one's.
            size,
            width,
            height,
            block,
            @"inline",
            self_block,
            self_inline,

            pub fn isSize(self: What) bool {
                return @backingInt(self) >= @backingInt(What.size);
            }
        };
    };

    /// Whether a name that is asked for as `wanted` is `own`: that of the same tree, or of one around it.
    pub fn finds(self: *const LayoutAnchors, wanted: Name, own: Name) bool {
        if (wanted.name != own.name) return false;
        var tree = wanted.tree;
        while (tree != own.tree) tree = for (self.aroundOf()) |step| {
            if (step.tree == tree) break step.name;
        } else return false;
        return true;
    }

    pub fn aroundOf(self: *const LayoutAnchors) []const Name {
        return if (self.around) |around| around[0..self.around_count] else &.{};
    }

    pub fn namesOf(self: *const LayoutAnchors) []const Name {
        return if (self.names) |names| names[0..self.name_count] else &.{};
    }

    pub fn scopesOf(self: *const LayoutAnchors) []const Name {
        return if (self.scopes) |scopes| scopes[0..self.scope_count] else &.{};
    }

    pub fn questionsOf(self: *const LayoutAnchors) []const Question {
        return if (self.questions) |questions| questions[0..self.question_count] else &.{};
    }
};

/// What a grid container says of its tracks (CSS Grid 2 7).
///
/// A name of a line, or of an area, is a number here, which two that are the same have:
/// a hash of it. 0 is no name.
pub const LayoutGrid = extern struct {
    columns: LayoutTracks = .{},
    rows: LayoutTracks = .{},
    /// `grid-template-areas`: how many columns and rows it has, and the named areas in
    /// it.
    area_columns: u32 = 0,
    area_rows: u32 = 0,
    area_count: u32 = 0,
    /// `grid-auto-flow`: `column`, and `dense`.
    by_columns: bool = false,
    dense: bool = false,
    /// `display: grid-lanes` (CSS Grid 3): on which axis it has tracks. On the other the items are one behind the other, each behind what its tracks have already.
    lanes: Lanes = .none,
    /// `grid-lanes-direction`: `fill-reverse`, the items begin at the far end of the tracks; `track-reverse`, the first track is the last one.
    fill_reverse: bool = false,
    track_reverse: bool = false,
    /// `grid-lanes-pack: dense`.
    packs: bool = false,
    /// `fit-tolerance`, a part of how large the grid is on the axis that has the tracks; `.none`: infinite.
    tolerance: LayoutLength = .{},
    areas: ?[*]const Area = null,

    pub const Lanes = enum(u8) { none, columns, rows };

    pub const Area = extern struct {
        /// The names that its edges have (7.3.2): `<name>-start` and `<name>-end`.
        start_name: u64,
        end_name: u64,
        /// The lines that it goes from and to, the first one 0.
        first_column: u32,
        last_column: u32,
        first_row: u32,
        last_row: u32,
    };

    pub fn areasOf(self: *const LayoutGrid) []const Area {
        return if (self.areas) |areas| areas[0..self.area_count] else &.{};
    }
};

/// `grid-template-columns` and `grid-auto-columns`, or the same of the rows.
pub const LayoutTracks = extern struct {
    /// The tracks of the explicit grid, in order: a `repeat()` with a number is written
    /// out, and one that fills is in it once.
    tracks: ?[*]const LayoutTrack = null,
    names: ?[*]const LayoutLineName = null,
    /// The implicit ones after them, the last one first before them; none is one that is
    /// `auto`.
    automatic: ?[*]const LayoutTrack = null,
    track_count: u32 = 0,
    name_count: u32 = 0,
    automatic_count: u32 = 0,
    /// Those of `tracks` that `repeat(auto-fill)` or `repeat(auto-fit)` has: none where
    /// there is no such thing.
    repeat_first: u32 = 0,
    repeat_count: u32 = 0,
    /// `auto-fit`: a repeated track with nothing in it collapses.
    fits: bool = false,
    /// `subgrid`: the tracks are those of the grid around (9). It has names, and no
    /// tracks: `line` of a name is which of its lists it is in, `repeat_count` how many of these `repeat(auto-fill)` has, and `subgrid_lines` how many the others are.
    subgrid: bool = false,
    subgrid_lines: u32 = 0,

    pub fn explicit(self: *const LayoutTracks) []const LayoutTrack {
        return if (self.tracks) |tracks| tracks[0..self.track_count] else &.{};
    }

    pub fn implicit(self: *const LayoutTracks) []const LayoutTrack {
        return if (self.automatic) |tracks| tracks[0..self.automatic_count] else &.{};
    }

    pub fn lineNames(self: *const LayoutTracks) []const LayoutLineName {
        return if (self.names) |names| names[0..self.name_count] else &.{};
    }
};

/// The two sizing functions of a track (CSS Grid 2 7.2.1, 12.2).
pub const LayoutTrack = extern struct {
    /// `.auto`, `.min_content`, `.max_content` or a length.
    min: LayoutLength = .{},
    /// The same; the argument of `fit-content()`, which is one of those with a limit; or
    /// `.none` for a flexible one.
    max: LayoutLength = .{},
    /// How many `fr` a flexible one has.
    flex: f64 = 0,
    kind: Kind = .plain,

    pub const Kind = enum(u8) { plain = 0, fit_content = 1, flexible = 2 };
};

/// A name of a line of a grid.
pub const LayoutLineName = extern struct {
    name: u64,
    /// The line before the track of `LayoutTracks.tracks` that has this index, or after
    /// the last.
    line: u32,
    /// It is in the `repeat()` that fills, and every repetition has it there. (The line
    /// before that has the names that are before it, and the one after it those after
    /// it.)
    repeated: bool = false,
};

/// `grid-row-start` and the other three (CSS Grid 2 8.3).
pub const LayoutPlacement = extern struct {
    row_start: Line = .{},
    row_end: Line = .{},
    column_start: Line = .{},
    column_end: Line = .{},

    pub const Line = extern struct {
        kind: Kind = .automatic,
        /// Which line, counted from the last one where it is negative, or how many of them
        /// a span goes over; 0 where no number is said.
        count: i32 = 0,
        /// The name that it is to have; 0 for none.
        name: u64 = 0,
        /// `<name>-start` for the first two lines of a box, `<name>-end` for the others.
        edge: u64 = 0,
    };

    pub const Kind = enum(u8) { automatic = 0, line = 1, span = 2 };
};

/// A replaced element's natural dimensions (CSS Images 3 5.1): a decoded
/// image's, a video's; each may be missing. `ratio` 0: none. A drawing with a
/// `viewBox` has a ratio and may have no size: it is as wide as its place, and
/// takes no room of one that is as wide as what is in it (GitHub #1277).
pub const NaturalSize = extern struct {
    has_width: bool = false,
    has_height: bool = false,
    /// Of a picture that has no width of its own, the one that it has where nothing says any (CSS Images 3 5.1, the "default object size"); and so its height.
    /// 0: 300 by 150 px, or for an element that shows nothing yet none.
    width: f64 = 0,
    height: f64 = 0,
    ratio: f64 = 0,
    /// An object element that represents its nested content (its fallback):
    /// an ordinary element whose children are laid out, not a replaced box
    /// (HTML 15.4.1). Or an img or an image button that shows its alternative
    /// text in the place of a picture that is not there (15.4.2): that is what
    /// `LayoutSource.text` answers for it, and its `style` is that of an
    /// ordinary element too (GitHub #1505).
    nested_content: bool = false,
    /// Its width is the file's height, and the other way round, by the file's own word (`ImageMetadata.is_sideways`): not in a box that shows it as it is in the file.
    is_sideways: bool = false,
    /// The size is that of a sign where a picture did not come (HTML 15.4.2):
    /// its ratio counts only where the style gives none. So the box is as high
    /// for its width as the picture's would have been (GitHub #1505).
    stands_in: bool = false,
};

/// A picture that a style sheet puts into a pseudo-element's box (LayoutStyle.pictures): "an inline anonymous replaced element" (CSS Content 3 1.1), whose
/// style is that of an anonymous box in it, so it is as large as it is itself. In a flex container or a grid it is an item, as each child is that is no text (CSS
/// Flexbox 1 4). The pictures of a ::marker beside its list item (`list_style_position`) stand outside of that, and are on its first line only as far as they make
/// it higher.
pub const LayoutPicture = extern struct {
    /// How many bytes of the text of the box are before it.
    at: u32 = 0,
    size: NaturalSize = .{},
};

pub const QuirksMode = enum(u8) { no_quirks = 0, quirks = 1, limited_quirks = 2 };

pub const Size = extern struct {
    width: f64 = 0,
    height: f64 = 0,
};

/// How a layout implementation reads Crane's tree and computed values
/// (geo-design 2.1, the platform-protocol section 13 item 5 question): a
/// pull interface Crane gives the platform once per Browser
/// (`setLayoutSource`), valid on the Browser's agent thread during any 6.9
/// call. A read runs no script, mutates nothing and fires no event, so a 6.9
/// call is re-entrancy-free. Every `Str` a read answers is BORROWED until the
/// next read: a reader copies what it keeps. Crane answers what CSS computed,
/// never what a renderer decides.
/// The fonts of a page's own for a style (@font-face, CSS Font Loading's FontFace):
/// its faces in the order in which a character looks for one that has it (CSS Fonts
/// 4 5.3). It is the same one, by its address, for every style with the same fonts,
/// until one of them comes or goes; the elements that have other fonts for it are told as
/// changed styles (`layoutChanged`, `.style`), and no other.
///
/// The faces, their advances and their ranges stand as long as somebody holds the
/// fonts. A renderer that shapes a text itself needs the font's file, which this
/// does not give: a function for that, `fontData`, comes with Crane 0.4, and is
/// asked with `LayoutFace.font`.
pub const LayoutFonts = struct {
    faces: []const LayoutFace,
    functions: *const Functions,
    /// The layout's own: what it has made of the faces for the style, with
    /// `allocator`, and what frees that when the last holder lets go.
    allocator: std.mem.Allocator,
    made: ?*anyopaque = null,
    free_made: ?*const fn (made: *anyopaque) void = null,
    /// Where the style has a text combined (`LayoutStyle.combines`), the same faces with the narrow letters that each font has for two of them, for three and
    /// for four in the room of one (`hwid`, `twid`, `qwid`). A font without them has the letters that it has. Held by these.
    narrow: [3]?*LayoutFonts = @splat(null),

    pub const Functions = struct {
        retain: *const fn (fonts: *LayoutFonts) void,
        release: *const fn (fonts: *LayoutFonts) void,
    };

    pub fn retain(self: *LayoutFonts) void {
        self.functions.retain(self);
    }

    pub fn release(self: *LayoutFonts) void {
        self.functions.release(self);
    }
};

/// One face of them. A character is set in it if one of `ranges` has it and
/// `advances` do; the lengths are of a font size of 1 px.
pub const LayoutFace = struct {
    advances: *const FontAdvances,
    /// How large its letters are drawn beside the font size (size-adjust): their
    /// advances and what is between them are as many times as wide. It is in the lengths
    /// below already.
    scale: f32 = 1,
    /// Of its lines, with what its rule says in the font's place
    /// (ascent-override, descent-override, line-gap-override). Below the baseline is
    /// positive.
    ascent: f64,
    descent: f64,
    line_gap: f64,
    x_height: f32,
    cap_height: f32,
    /// How high over the baseline the two are where the font says it (`FontMetrics`); null
    /// where it does not.
    hanging: ?f32 = null,
    ideographic: ?f32 = null,
    ideographic_over: ?f32 = null,
    ideographic_ink_over: ?f32 = null,
    ideographic_ink_under: ?f32 = null,
    mathematical: ?f32 = null,
    alphabetic: f32 = 0,
    /// unicode-range.
    ranges: []const Range,
    /// How many names of `LayoutStyle.font_family` come before it.
    behind: u8,
    /// The font, which other faces and other styles may have too.
    font: *const anyopaque,
    /// The style takes the ligatures of the font: letter-spacing, font-variant-ligatures
    /// and font-feature-settings say no (but to those that are required).
    ligatures: bool = true,
    /// Where the style puts the axes of a variable font, which `advances` are of, and what
    /// the style asks for that the font has not got: letters that are bolder, and that
    /// lean to the right by so many degrees. For who draws them (`displayList`): as wide as
    /// the font's own they are both.
    axes: FontAxes = .{},
    /// The features that the style asks for, which `advances` are of too.
    features: []const FontFeature = &.{},
    wants_bold: bool = false,
    wants_lean: f32 = 0,
    /// The font has the small capitals that the style asks for, and `advances` are of those.
    has_small_capitals: bool = false,
    /// As the style names it.
    family: []const u8 = "",
    /// Of a font of the platform's own (`localFontFile`) the name that a rule's `local()` has for it, for what the layout knows of it and its file does not say: its kerning.
    local_name: []const u8 = "",
    /// `FontMetrics.has_colours`.
    has_colours: bool = false,

    pub const Range = struct {
        first: u21,
        last: u21,

        pub fn has(self: Range, character: u21) bool {
            return self.first <= character and character <= self.last;
        }
    };

    pub fn isFor(self: *const LayoutFace, character: u21) bool {
        for (self.ranges) |range| if (range.has(character)) return true;
        return false;
    }

    /// Whether a text is as wide in the two, and its lines as high.
    pub fn eql(a: *const LayoutFace, b: *const LayoutFace) bool {
        if (a.advances != b.advances or a.behind != b.behind or a.ligatures != b.ligatures or a.wants_bold != b.wants_bold or a.wants_lean != b.wants_lean or a.has_small_capitals != b.has_small_capitals or a.ranges.len != b.ranges.len) return false;
        inline for (.{ "scale", "ascent", "descent", "line_gap", "x_height", "cap_height", "hanging", "ideographic", "ideographic_over", "ideographic_ink_over", "ideographic_ink_under", "mathematical", "alphabetic" }) |length| if (@field(a, length) != @field(b, length)) return false;
        for (a.ranges, b.ranges) |range, other| if (range.first != other.first or range.last != other.last) return false;
        return true;
    }
};

/// What `LayoutSource.anchorHints` says.
pub const AnchorHints = extern struct {
    /// The used `scroll-padding`, in px: top, right, bottom, left. What is under it is not looked at.
    padding: [4]f64 = @splat(0),
    /// "The DOM anchor of the focused area of the document, if such an anchor is text editable": it is the anchor, if it is in view. None: 0.
    preferred: LayoutNode = .none,
};

pub const LayoutSource = extern struct {
    /// `wordsIn`: none is known.
    pub const no_words = std.math.maxInt(u32);

    context: ?*anyopaque = null,
    /// The FLAT tree's children of `node` (DOM 4.2.2.3, CSS Scoping 3:
    /// slots assigned, a host's shadow root in) in order, with the boxes an
    /// element's pseudo-elements generate (::backdrop, ::marker, ::before
    /// first, ::after last): the count, of which the first `capacity` are written to `out`.
    /// A caller whose buffer was short asks again with a larger one. The
    /// document's children: its root element (and the nodes beside it).
    children: *const fn (context: ?*anyopaque, node: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32,
    kind: *const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutNodeKind,
    /// A Text node's data; a ::before or ::after box's generated text (the
    /// strings of its `content`, the values of its counters and its quotation
    /// marks), whose pictures its style has (`LayoutStyle.pictures`); a ::marker's
    /// string or number, and nothing for one that is a picture, or a
    /// symbol, whose box has the symbol's room as its margins and padding; the
    /// texts of counters may change with anything that comes or goes before them,
    /// and are reported then (`invalidateLayout`, .style, of their element, by
    /// `beginPass` or `passEnds`: GitHub #1187); the label of an HTML <input>
    /// that is a button (HTML 15.5.12), whose `value` or `type` attribute is
    /// what changes it; the text that a text area or a field of one line shows -
    /// its value, a password's as dots, or a text area's placeholder while it is
    /// empty (no report says that it is another: `textPlace`); the labels of an
    /// HTML <select>'s options and groups (HTML 15.5.16), in the order of its
    /// list, each after a byte that says what it is (`LayoutLabel`) and with a
    /// line feed after it, for a drop-down box - what is in the select changes them,
    /// which is reported of the node it happens to; the label of an option or of a
    /// group that is in a list box, where each has a row of its own.
    /// Empty otherwise. BORROWED until the next read; but a Text node's data are the
    /// document's own: a read of them leaves what the others answered as it is.
    text: *const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) Str,
    /// An element's local name, and its namespace in `namespace`.
    name: *const fn (context: ?*anyopaque, node: LayoutNode, namespace: *LayoutNamespace) callconv(.c) Str,
    /// An element's attribute `name` (no namespace): its value, `present`
    /// false when it has none.
    attribute: *const fn (context: ?*anyopaque, node: LayoutNode, name: Str, present: *bool) callconv(.c) Str,
    /// The computed style of an element or a pseudo-element's box into
    /// `out` (whose `version` and `size` the caller set): false when it has
    /// none (not connected, not in the flat tree, inside display: none).
    style: *const fn (context: ?*anyopaque, node: LayoutNode, out: *LayoutStyle) callconv(.c) bool,
    /// A replaced element's natural size: an image's decoded dimensions; a canvas's
    /// where its attributes do not say it (an OffscreenCanvas draws for it).
    naturalSize: *const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) NaturalSize,
    /// The document's viewport in CSS px - innerWidth and innerHeight as
    /// Crane holds them (a host's emulation override included): the initial
    /// containing block's size (CSS 2 10.1).
    viewportSize: *const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) Size,
    /// The document's mode (DOM: no-quirks, quirks, limited-quirks), which
    /// HTML's rendering section and CSSOM View's viewport steps read.
    quirksMode: *const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) QuirksMode,
    /// The document's layout input revision (geo-design 3), into `out`:
    /// what moved since a layout read it. A renderer that lays out the whole
    /// document reads any move as "lay out again"; one that lays out
    /// incrementally reads `document`'s move so and lays out only what the
    /// reports since name (`invalidateLayout`) when `tree` alone moved.
    revision: *const fn (context: ?*anyopaque, document: LayoutNode, out: *LayoutRevision) callconv(.c) void,
    /// The flat-tree parent of `node` (DOM 4.2.2.3, CSS Scoping 3): a slotted
    /// node's slot, a shadow root's top elements' host, a pseudo-element
    /// box's element, the root element's document; `.none` for a node in no
    /// flat tree (a light child of a shadow host that no slot takes, a node
    /// of a detached tree's root) and for the document.
    parent: *const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutNode,
    /// A layout pass of `document` begins (GitHub #586): every read until
    /// the matching `endPass` is one extent in which nothing runs script or
    /// changes the tree, so the source may serve them from inputs it
    /// prepares once - Crane reads the pass's computed styles through one
    /// style reader (dom.layout_source), as a browser lays out from the
    /// styles its last style recalc left. A renderer calls it only when it
    /// lays out - never for a read its kept layout answers - before the
    /// pass's first read, and `endPass` after its last, once per beginPass,
    /// nested only by a pass of another document. Optional: a source sets
    /// both or neither; a renderer calls neither when null.
    beginPass: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) void = null,
    /// The pass `beginPass` began ends: the source drops what it prepared.
    endPass: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) void = null,
    /// Whether a read of the innermost open pass - the one `beginPass`
    /// began for `document` - ran out of memory, and so answered as if the
    /// node had nothing: no style (no box), no generated text, no
    /// pseudo-element boxes (GitHub #635, [ruling lazy635-20]). A renderer
    /// asks before the pass's `endPass` and keeps none of a pass that ran
    /// out: the document reads as having no boxes, and the next read lays
    /// it out again whole. Kept, such a pass answered every later read with
    /// boxes missing until the input moved, since nothing it read changed.
    /// Optional: a source that sets it sets beginPass and endPass too; a
    /// renderer reads null as "never".
    passRanOutOfMemory: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) bool = null,
    /// A layout ended the scrolling area of `node`'s scrolling box - the
    /// viewport's when it is `document` - before where it was scrolled to, or
    /// moved what the box is held by (CSS Scroll Anchoring 1; GitHub #2249), and
    /// so scrolled it, which was at `from`: Crane queues the scroll events
    /// (CSSOM View 13.2 "whenever an element gets scrolled"; GitHub #640), and
    /// forgets them if it is back there by then. Told within the read that found
    /// out; it runs no script and changes nothing the layout reads. Optional: a
    /// renderer reads null as nobody to tell.
    scrolled: ?*const fn (context: ?*anyopaque, document: LayoutNode, node: LayoutNode, from: Point) callconv(.c) void = null,
    /// What the renderer needs that chooses what the scroll container of `node` - a document's viewport - is held by when its contents change (CSS Scroll
    /// Anchoring 1 2.1): asked before a layout, of one that is scrolled away from its beginning. `port` is the size of its scrollport. Optional: a renderer
    /// that finds none has no padding and prefers nothing.
    anchorHints: ?*const fn (context: ?*anyopaque, node: LayoutNode, port: Size, out: *AnchorHints) callconv(.c) void = null,
    /// What a pass takes away of what the scroll container `container` is held by, `anchor`: the outermost node that has no box any more, or is in the tree no more,
    /// of `anchor` and what is around it in the container, and `.none` where all have theirs. Asked in a pass, before it reads anything else, of what is held then: what is
    /// held by next is chosen without it. A style that is read for it is not one that was answered (`styleChanged`). Optional: a renderer that finds none lets such a
    /// container stay where it is.
    anchorGone: ?*const fn (context: ?*anyopaque, container: LayoutNode, anchor: LayoutNode) callconv(.c) LayoutNode = null,
    /// The renderer has made the boxes of the open pass and goes on to place
    /// them: it reads no more computed styles, but a generated text's. Crane
    /// counts what a pass did before it as the style recalculation of the
    /// script that waits for the pass, and what it does from here to `endPass`
    /// as its layout (Long Animation Frames 3.2.3), as Blink counts its layout
    /// tree's update (Document::UpdateStyleAndLayoutTree) and its layout
    /// (LocalFrameView::PerformLayout). Optional: a renderer that does not say
    /// so has its whole pass counted as style.
    boxesMade: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) void = null,
    /// Whether any value a layout reads of `node` - what `style` answers
    /// for it, which pseudo-element boxes `children` lists for it, what
    /// `style` and `text` answer for those - may differ from what this
    /// source last answered for it (GitHub #637). False only when none can:
    /// a change resolved to values no box reads, such as a colour. The source
    /// resolves the node's style first when it is stale, and those of its
    /// pseudo-elements it answered before; anything it cannot tell answers
    /// true. A renderer that keeps boxes asks it before reading a reported
    /// node again in full. Optional: a renderer reads in full when null.
    styleChanged: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) bool = null,
    /// A number for what `style` would answer for `node`, in the pass that
    /// is open: two nodes with the same number have the same values, so a
    /// renderer that keeps the first one's needs neither to read nor to
    /// compare the second's (GitHub #847). Two nodes with the same values
    /// may still have two numbers. The first in a pass is 1, and each new
    /// one is one more than the last; 0 when the source has none to give
    /// (no pass, no style, a pseudo-element's box, no memory): read `style`.
    /// A renderer that takes a style by its number has been answered it:
    /// `styleChanged` compares with it from then on. Optional.
    styleNumber: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) u32 = null,
    /// The inputs of the document's revision that no report names - the
    /// style engine's generation, its style sheets' and slots' versions, whether
    /// a change made every style of the document stale (GitHub #1125), the
    /// viewport's size, the host's emulated media and screen - as one
    /// number, cheaper to read than the revision (GitHub #585). A renderer
    /// that keeps a document's layout current between reads (no report
    /// since its last layout or revision compare) answers a read from it
    /// while this number is unmoved, with no revision read: every other
    /// input reaches it as a report (`invalidateLayout`), or, the CSS
    /// environment, from its own platform. Its move also moves the
    /// revision's `document` part, or says that a call of `revision` has
    /// changes to report first (`invalidateLayout`): what an animation moved
    /// since. Optional: a renderer compares the revision at every read when
    /// null.
    pulledInputs: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) u64 = null,
    /// Whether the source would tell nobody of the next change of the child
    /// list that `children` reads for `node`, or of a Text's data, because
    /// the renderer said that it reads it again anyway (`invalidateLayout`;
    /// GitHub #1125): false from the read on. For a renderer's own checks:
    /// after a layout no node may say so whose children, or whose text, have
    /// a box. `all`: of the lists and texts of everything in it, which a select's
    /// `text` is made of. Optional.
    heldBack: ?*const fn (context: ?*anyopaque, node: LayoutNode, all: bool) callconv(.c) bool = null,
    /// The elements in `document`'s top layer (CSS Position 4 3), the lowest
    /// first: the count, of which the first `capacity` are written to `out`. A
    /// renderer asks for their order alone, once it has the boxes of more than
    /// one (`LayoutStyle.top_layer`), and asks again at each read of it: a
    /// change of the order moves no box, and nothing reports it. An element
    /// that is no box's, or whose box is in the page, may be among them.
    /// Optional: a renderer has them in the tree's order when null.
    topLayer: ?*const fn (context: ?*anyopaque, document: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 = null,
    /// The elements and pseudo-elements in `document` that are stacking contexts for
    /// what is animated on them, whatever its value is now ("the user agent must act as
    /// if the will-change property ... includes all the properties animated", CSS
    /// Animations 1 3): the count, of which the first `capacity` are written to `out`,
    /// one of them more than once if several animations say so. A renderer asks at each
    /// read of what is above what: no box moves by it, and nothing reports it. One whose
    /// style makes a stacking context may be among them (`LayoutStyle.stacks`). Optional.
    animatedLayers: ?*const fn (context: ?*anyopaque, document: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 = null,
    /// The elements of `document` that are shown somewhere else than where they stand, in a picture of each ("captured in a view transition", CSS View Transitions 1 4): nothing of one is hit, nor of
    /// what is in it, and it is a stacking context. The first is no such element but the one whose box, with all in it, shows those pictures (`::view-transition`), and is hit, whatever it is in; `none`
    /// where there is no such box. The count, of which the first `capacity` are written to `out`; 0 for a document that shows all where it stands. Asked as `animatedLayers` is, and no box moves by it.
    /// Optional.
    captured: ?*const fn (context: ?*anyopaque, document: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 = null,
    /// The content box of `node`'s box, one with `LayoutStyle.size_container`, is
    /// `width` by `height` px now, which it was not when this was told last - 0 on
    /// an axis that `size_containment` does not hold -, or `node` has no such box
    /// any more (`has_box` false). Told in the open pass, once everything that was
    /// read is laid out. A node whose style the source cannot answer without it has
    /// none until then (`style` false). What the source answers about
    /// the nodes in it may be different from here on: it reports them
    /// (`invalidateLayout`) before it returns, and the same pass goes on with
    /// them, until nothing is reported and nothing waits to be read. So what is
    /// in one container is read when the size of it is known, and what is in one
    /// in that after it (GitHub #1046). Optional: a source that never sets
    /// `size_container` leaves it null.
    containerSized: ?*const fn (context: ?*anyopaque, document: LayoutNode, node: LayoutNode, has_box: bool, width: f64, height: f64) callconv(.c) void = null,
    /// What the open pass has left to read, asked when nothing was reported and
    /// nothing waits: what the source reported (`invalidateLayout`) before it
    /// returned, styles that it left out for the size of a container that has no
    /// box after all; or the whole document again, where what it answered before is
    /// not what it would answer now. Crane says that once in a document, when a
    /// style asks for the size of a container for the first time: no box was told
    /// to be one until then. Optional.
    passEnds: ?*const fn (context: ?*anyopaque, document: LayoutNode) callconv(.c) LayoutRest = null,
    /// The text of `node`, as `text` answers it, with the letters that are shown for it where
    /// its style has a `text_transform` (CSS Text 4 2.1): by Unicode's full mappings, in which
    /// one letter may become three, by the rules of the text's own language, and for
    /// `capitalize` by the words that the texts around it make with it. A select's labels
    /// keep the bytes that say what each one is (`LayoutLabel`). A renderer lays out what is
    /// shown, and names a place in a text by its offset in the text itself (`textPlace`),
    /// which `starts` leads back to. All of it is the source's, and stands until the next read
    /// of the source, as what `text` answers does. Optional: a renderer that finds null, or
    /// asks for no more than `text`, has the text as it stands in the document, and may map its
    /// letters by itself (GitHub #1512).
    /// `by`: the node whose style says it, where that is another than the text's own: a ::first-letter's (`letterStyle`).
    shownText: ?*const fn (context: ?*anyopaque, node: LayoutNode, by: LayoutNode) callconv(.c) LayoutShownText = null,
    /// The style of the ::first-letter of `block`, an element with `LayoutStyle.first_letter`, where the letter is in `around`, whose style it inherits from: the element that the letter's text is in, or a
    /// pseudo-element of it (CSS Pseudo 4 2.2). The node of the letter's box: `style`, `paint` and all that is asked of a node answer for that from here on. None: it looks as what is around it.
    /// Whether the text of `node`, a Text or a pseudo-element's box, is in a language that is written in Chinese or Japanese (CSS Text 3 Appendix F). Asked where the end of a source line
    /// stands beside a wide mark (4.1.3), and nowhere else: `LayoutStyle.line_break_ideographic` says it of two values of `line-break` alone. A language that moves is reported from then on
    /// (`invalidateLayout`, .style). Optional: no.
    isIdeographic: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) bool = null,
    /// Which language with ideographs that is: asked where a text in an installed font has a mark of them with an empty half (CSS Text 4 8.5), and reported from then on as the one above. Optional: nobody says it.
    hanOf: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutHan = null,
    letterStyle: ?*const fn (context: ?*anyopaque, block: LayoutNode, around: LayoutNode, out: *LayoutStyle) callconv(.c) LayoutNode = null,
    /// What is asked from here on is asked of what stands on the first line in element `holder`, which is the first formatted one of `blocks` too, elements with `LayoutStyle.has_first_line`, the outermost
    /// first (CSS Pseudo 4 2.1). The style of `holder` is that of the line then: its own with what each of their ::first-line says, the backgrounds of the innermost one's among that, and nothing of its box.
    /// That of a node in it inherits from this. With no blocks everything is asked as before.
    onFirstLine: ?*const fn (context: ?*anyopaque, holder: LayoutNode, blocks: ?[*]const LayoutNode, count: u32) callconv(.c) void = null,
    /// Where the box of `node`, one with `LayoutStyle.transformed`, and what is in
    /// it are seen (CSS Transforms 1 and 2; GitHub #513): two matrices about the
    /// corner of its border box, which `box` says how large it is. False: neither
    /// is there, and `out` stays as it is.
    ///
    /// Asked at a read of a rectangle or a hit, never for a layout, as often as the
    /// renderer likes: the answer stands until the box has another size or a
    /// report names the node (`InvalidationReason.transform`). Optional: a source
    /// that never sets `transformed` leaves it null.
    ///
    /// (A renderer that draws frames by itself while a page animates may want the
    /// list of functions rather, to go from one to the next: a question for the
    /// first one that does.)
    transform: ?*const fn (context: ?*anyopaque, node: LayoutNode, box: *const TransformBox, out: *BoxTransforms) callconv(.c) bool = null,
    /// The round corners of `node`'s box, whose border box is `width` by `height` px
    /// (CSS Borders 4 3; GitHub #1199): made smaller already where two have no room
    /// beside one another. False: it has none, and `out` stays as it is.
    ///
    /// Asked at a hit, of the boxes that are at the point and of those that clip them,
    /// never for a layout: no layout reads a corner, and no report says that one is
    /// another. Optional: every corner is a right angle.
    corners: ?*const fn (context: ?*anyopaque, node: LayoutNode, width: f64, height: f64, out: *BoxCorners) callconv(.c) bool = null,
    /// What the clip path of `node`'s box, one with `LayoutStyle.clip_path`, has at the
    /// point `x` and `y` from the corner of its border box (CSS Masking 1 5; GitHub
    /// #1339). `boxes` are the ones that the path may be about; those of an inline box
    /// are of its first piece (Chrome, Firefox).
    ///
    /// Asked at a hit, of the boxes at the point and of those that they are in, never
    /// for a layout, and no report says that a path is another. Optional: nothing is
    /// clipped so.
    clipPathAt: ?*const fn (context: ?*anyopaque, node: LayoutNode, boxes: *const ClipBoxes, x: f64, y: f64) callconv(.c) ClipPathAt = null,
    /// What the lines beside the float `node`, one with a `LayoutStyle.float_shape`, go around (CSS Shapes 1 2): how far the shape reaches in each row of a
    /// pixel, from the top of the margin box down, in pixels from that box's left edge, its `shape-margin` included and nothing outside of that box. The count of the
    /// rows, as `children` has it. `width` is that of the containing block. Beside lines that go down or up, `lines` says so, a row is a column of the page: from the side where the first line is,
    /// and counted from the end where a line begins.
    ///
    /// Asked for a layout, once the float has its size. That it is another one says the style. Optional: every line goes around the margin box.
    floatShape: ?*const fn (context: ?*anyopaque, node: LayoutNode, boxes: *const ClipBoxes, width: f64, lines: ShapeLines, out: [*]ShapeRow, capacity: u32) callconv(.c) u32 = null,
    /// What the letters of `text`, as they are shown, cover on a line in `style`: the rectangle around their outlines, from where the text begins on the baseline to the right and down, in `out`; of no size
    /// where nobody sees any. Asked for an initial letter in a font of the page's own, or of the machine's, whose outlines the layout has not read: it is as large as what is seen of it (CSS Inline 3
    /// 7.5.5). False, or null: nobody knows it.
    lettersInk: ?*const fn (context: ?*anyopaque, style: *const LayoutStyle, text: Str, out: *Rect) callconv(.c) bool = null,
    /// The foreignObject elements that the drawing of `svg`, an svg element with a box,
    /// shows, in the order that it paints them in (SVG 2 12.1; GitHub #1117): the count,
    /// as `children` has it. Each is a block container in the box of `svg`, with the
    /// style that `style` says and what `children` lists in it: as large as its
    /// `ForeignBox` says and no other, whatever that is, and seen where its matrix has
    /// it. `size` is the content box of `svg`, 0 by 0 for who has none yet and asks which
    /// there are. Of a document: whether there may be any in it, 1 or 0.
    ///
    /// Asked for a layout, and again in every pass after it, as no report says that one
    /// is another: a change of anything that they are read from is reported of its
    /// element, which has no box. Optional: what is in one has no box.
    foreignObjects: ?*const fn (context: ?*anyopaque, svg: LayoutNode, size: Size, out: [*]ForeignBox, capacity: u32) callconv(.c) u32 = null,
    /// What is seen of the box of `node`, or of a piece of it, written into `to` where `what` has it (`displayList`; GitHub #717): its shadows, backgrounds and borders,
    /// the picture that stands in it, its outline, or what all that is in it is seen through (an opacity, a filter, a clip path). What CSS says of those is the source's to know, as an SVG
    /// drawing is: so a renderer that draws by itself, and one that writes a list, ask here where a box is, and neither learns what a gradient is.
    ///
    /// Asked when a picture is made, of each box that is in it, and never for a layout; nothing of the answer is kept. How many commands of `to` it left open, which the renderer closes
    /// with as many `pop`: of `.group` alone. Less than 0: there was no memory for it. Optional: no box is seen.
    paint: ?*const fn (context: ?*anyopaque, node: LayoutNode, what: *const BoxToPaint, to: *display_list.Builder) callconv(.c) i32 = null,
    /// Where words begin in `text` that another is right before, as `children` has it: letters of one script whose languages have no spaces between their words - Thai, Lao, Khmer, Burmese (UAX #14, LB1,
    /// class SA) -, UTF-8, and nothing else. The places go up, in bytes, and none is 0. A line may end there (CSS Text 4 6.1.1.1, "Lexical Word Breaking"). `no_words`: nobody here knows them, and a line
    /// ends between any two letters then (6.1.1.3).
    ///
    /// Asked for a layout, and answered by the text alone: what `text` and `shownText` answered last stands. Optional: as one that always answers `no_words`.
    wordsIn: ?*const fn (context: ?*anyopaque, text: Str, out: [*]u32, capacity: u32) callconv(.c) u32 = null,
    /// How the letters look that `node` shows, a Text or a box with generated text; false where nobody sees them (`visibility`). Asked as `paint` is. Optional: black.
    textLook: ?*const fn (context: ?*anyopaque, node: LayoutNode, out: *TextLook) callconv(.c) bool = null,
    /// The caret of the page; false where it shows none. Asked once for a picture. Optional: there is none.
    caret: ?*const fn (context: ?*anyopaque, document: LayoutNode, out: *TextCaret) callconv(.c) bool = null,
    /// The ::marker of list item `node`, `none` for one without: `children` leaves out one that stands outside of the item and moves nothing in it. Its style, its text and
    /// what `paint` has for it are asked as those of any node. Asked as `paint` is; and of a ::before or an ::after that is a list item when its box is made, for which `children`
    /// has nothing. Optional.
    markerOf: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutNode = null,
    /// What a control says that `text` does not have: the hint in an empty field, the option that a drop-down box shows, the date in a field for one. False: nothing. It stands
    /// in the control's line (`textPlace`), in its own letters. Asked as `paint` is. Optional.
    controlLabel: ?*const fn (context: ?*anyopaque, node: LayoutNode, out: *ControlLabel) callconv(.c) bool = null,
    /// The hint that a field or a text area without a text shows (`::placeholder`), as it is shown, and in `out` its style, which stands until the source is asked again: `empty` for none. Asked while such a
    /// control is laid out that is as large as what it shows (`LayoutStyle.fits_contents`). Optional: no hint.
    fieldHint: ?*const fn (context: ?*anyopaque, node: LayoutNode, out: *LayoutStyle) callconv(.c) Str = null,
    /// The file of a page's font (`LayoutFace.font`), as an OpenType one. It stands as long as the font does. Optional, and null for one that has not been kept: its letters are not drawn.
    fontFile: ?*const fn (context: ?*anyopaque, font: *const anyopaque, out: *FontFile) callconv(.c) bool = null,
    /// What element `node`, one of MathML's whose `display` has `math` or `math_text` in it, says of its layout. Asked when its box is made, and again when its style or one of its attributes
    /// is reported as another one. False: nothing, and it is an `mrow`. Optional: no element says anything.
    math: ?*const fn (context: ?*anyopaque, node: LayoutNode, out: *LayoutMath) callconv(.c) bool = null,
    /// What `node`, an element, says of the pages that it is on (CSS Paged Media 3 8.1, `page`): a number for each name, 0 for `auto`. Asked for a layout on paper alone (`printList`). Optional: 0.
    pageName: ?*const fn (context: ?*anyopaque, node: LayoutNode) callconv(.c) u32 = null,
};

/// What is printed on of the sheets of paper, in px, one behind the other in a list (`printList`), as the lines of the page run: "across" is along them and "down" where the next line is, which in a page
/// with vertical lines is the height of the paper and its width. All of them have lines as long in one list: pages of several widths are several lists.
pub const PrintSheet = extern struct {
    width: f64,
    height: f64,
    /// The window, by which viewport lengths and fixed boxes go: as large as what is printed on of the first sheet, also where this list is of others. As the paper lies.
    window: Size,
    /// From one to the next: more than the highest of them has.
    step: f64,
    /// How much larger the sheets may be than they are for a page that is wider: all of it is printed so much smaller then.
    most: f64 = 1,
    context: ?*anyopaque = null,
    /// How sheet `n` is, from 0, that `sheet` says so much of. Null: all are as high as `height`.
    look: ?*const fn (context: ?*anyopaque, n: u32, sheet: *const PrintedSheet, out: *PrintPage) callconv(.c) void = null,
    /// What sheet `n` has come to, each once, before anything of them is written.
    tell: ?*const fn (context: ?*anyopaque, n: u32, sheet: *const PrintedSheet) callconv(.c) void = null,
    /// How many of them are written into the list before `written` is asked. 0: all.
    at_once: u32 = 0,
    /// All of them are told (`tell`) and nothing is written: whether they are to be. Null: they are.
    told: ?*const fn (context: ?*anyopaque, all: *const PrintedSheets) callconv(.c) bool = null,
    /// `count` of them from `first` on are in the list, and nothing of any other: who asked takes them, and lets the list begin anew. Null: nobody is asked.
    written: ?*const fn (context: ?*anyopaque, first: u32, count: u32) callconv(.c) Next = null,
    /// Whether sheet `n` is to be written, for who asked `written`. Null: all are.
    wanted: ?*const fn (context: ?*anyopaque, n: u32) callconv(.c) bool = null,

    /// `again`: the same ones once more. `ends`: no more of them.
    pub const Next = enum(u8) { goes_on, again, ends };
};

/// One of them: how high, as `PrintSheet.height` is; how much further the page's own background goes than what is printed on, as the paper lies, from the top one round; and which side of a bound book it is.
pub const PrintPage = extern struct { height: f64, around: [4]f64 = @splat(0), is_right: bool = true };

/// `name`: of the page that it begins with (`LayoutSource.pageName`), 0 for one without. `begins`: what the first thing on it is, the same number for the same thing in each list of the document as it is; 0 where that began before. `is_blank`: it is
/// there so that the next one is a left one, or a right one (CSS Paged Media 3 4.2.3). `area`: where what is printed on of it is in the list, known when it is told.
pub const PrintedSheet = extern struct { name: u32 = 0, begins: u32 = 0, is_blank: bool = false, area: Rect = .{} };

/// How many sheets there are, 0 where nothing is written, how much larger they are than was asked (`PrintSheet.most`), and whether the lines of the page are vertical.
pub const PrintedSheets = extern struct { count: u32 = 0, times: f64 = 1, is_vertical: bool = false };

/// A box, or one piece of it, that is to be seen (LayoutSource.paint). Everything in it is where the display list has it: in the viewport's coordinates, without what a transform does.
pub const BoxToPaint = extern struct {
    part: Part,
    /// Whether this piece has the box's left and its right side, where the box is on several lines, and its top and its bottom, in several columns.
    begins: bool = true,
    ends: bool = true,
    /// Whether the pieces are beside one another, as on lines, or one below the other.
    on_lines: bool = false,
    /// The border box of the piece.
    box: Rect,
    /// How thick are its borders and its paddings, from the top one round: of all four sides, whichever this piece has.
    border: [4]f64 = @splat(0),
    padding: [4]f64 = @splat(0),
    /// And its margins, as they were used.
    margin: [4]f64 = @splat(0),
    /// All pieces in one row, or in one column: what a background is placed in, and corners are of (`box-decoration-break: slice`). `box` where there is one alone.
    whole: Rect,
    /// The window, which a fixed background stays with.
    viewport: Rect,
    /// Of a `box` that is a scroll container: all that it scrolls, where that is now (`background-attachment: local`). Of no width for any other.
    scrolled: Rect = .{},
    /// Where nothing of the borders is seen: behind the legend of a fieldset (HTML 15.3.12). Of no width: nowhere.
    gap: Rect = .{},
    /// Of a row, a column or a group of them with a cell that goes on beyond it: all that its cells are in, which its background is behind; its images are placed in `whole`. Of no width: `box`.
    cells: Rect = .{},
    /// Of a picture in what is generated, `contents` of a pseudo-element: which of its pictures (LayoutStyle.pictures).
    picture: u32 = 0,
    /// Of `rules`: the gaps between its items.
    gaps: ?*const GapLines = null,
    /// Who writes the letters of a drawing, for the source has no fonts. Null: nobody sees them.
    letters: ?*const LetterWriter = null,
    /// Of an `edge`: 0 the upper one, and on with the clock. Of a `marker`: 1 for one that stands at the right side of its item, and 0 at the left one.
    side: u8 = 0,
    /// The borders of the box are drawn apart, as its `edge`s and those of its neighbours.
    has_edges: bool = false,
    /// Of a `box`: its outer shadows are there already (`shadow`).
    shadow_apart: bool = false,
    /// Of a `group_end`: the box is in several pieces, on lines or in columns, and each of them has a mask of its own (`mask`).
    in_pieces: bool = false,

    pub const Part = enum(u8) {
        /// The background of the whole page (CSS Backgrounds 3 2.11.1), of the root's box: `box` is all of the canvas, `whole` the root's own box.
        canvas = 0,
        /// Outer shadows, backgrounds, inner shadows, borders.
        box = 1,
        /// What stands in the content box of a replaced element.
        contents = 2,
        outline = 3,
        /// What is in the box's stacking context is seen through: opened here.
        group = 4,
        /// The same, before it is closed: a mask. Of a box in pieces the answer is how many sheets are open for theirs.
        group_end = 5,
        /// What stands beside a list item, asked of its ::marker, which has no box there: a symbol or a picture. `box` is 0 wide, stands where the item's lines begin and is
        /// as high as the letters on its first one. What is written there is the renderer's (LayoutSource.text).
        marker = 6,
        /// One border of the box's, side `side`, where it is between two cells of a table whose borders collapse: `box` is the strip that it fills.
        edge = 7,
        /// Whether it has an outline, which is seen when all else of its stacking context is: nothing is written, and the answer is 1 for yes.
        has_outline = 8,
        /// The lines in the gaps of a grid, a flex or a multi-column container (`column-rule` and `row-rule`, CSS Gap Decorations 1). `box` is its content box, where that is scrolled to now.
        rules = 9,
        /// What of a part of a table is to be seen: nothing is written, and the answer is `background` for one that has a background, `shadows` for one with outer shadows, and `hides` for a cell that
        /// shows nothing where nothing is in it (`empty-cells`). From bit `ranks` on four bits for each side: how strong the style of its border is where two that are as wide meet, 0 for none, 1 for `inset` and 8 for `double` (CSS Tables 3
        /// 3.7.1.2).
        look = 10,
        /// The mask of one piece of a box that is in several, on the sheet that its `group_end` has left open (CSS Masking 1 7.7: a mask is placed as a background is, `box-decoration-break` and all).
        mask = 11,
        /// Of an element's box on paper (`printList`), with that of each block and picture on the lines of an inline box: where it leads to, and what its place is called. Nothing is seen of that.
        /// Where it `begins`, `whole` is around what is seen of the box on the sheets: who follows a link finds it there, wherever a transform has it.
        link = 12,
        /// The outer shadows of a part of a table, which are around all of it, where the rest of it is seen behind its cells alone (`shadow_apart`).
        shadow = 13,
        /// The button of a file's control (`ControlLabel.button`): all of its box but the letters.
        file_button = 14,
        /// How far from its box something is seen that the element throws, or that one of its texts does, or anything in it by a filter of its: shadows, an outline. Nothing is written, and the answer is in
        /// px of the page, `anywhere` where that cannot be said. The renderer leaves out what is farther than that from all that is seen (`displayList`).
        reach = 15,

        pub const anywhere: i32 = std.math.maxInt(i32);

        pub const background: i32 = 1;
        pub const hides: i32 = 2;
        pub const shadows: i32 = 4;
        pub const ranks = 8;
    };
};

/// The gaps between the items of a grid or a flex container, or between columns (`BoxToPaint.gaps`), on the page.
pub const GapLines = extern struct {
    kind: Kind,
    lines: [*]const Line,
    count: u32,
    parts: [*]const Part,

    pub const Kind = enum(u8) { grid, flex, lanes, columns };

    pub const Line = extern struct {
        /// It is a gap between columns, `column-rule` says what is in it; else between rows.
        is_column: bool,
        /// It goes down the page.
        is_upright: bool,
        /// Of lanes (CSS Grid 3): it is between two tracks, and not one before an item.
        is_grid_axis: bool = false,
        /// Which one of so many it is, from where the items are placed first.
        index: u32,
        count: u32,
        /// Where it begins and ends on the other axis.
        across: [2]f64,
        /// What meets it before its first part and behind its last one; twice the same: nothing.
        before: [2]f64 = .{ 0, 0 },
        behind: [2]f64 = .{ 0, 0 },
        first_part: u32,
        part_count: u32,
    };

    /// A gap from its start to its end is as many parts as other gaps meet it between them.
    pub const Part = extern struct {
        /// (The end is before the start where the page goes that way.)
        from: f64,
        to: f64,
        /// An item lies over it.
        is_covered: bool = false,
        /// Something is on its near side, and on its far one.
        has_near: bool = true,
        has_far: bool = true,
        /// On both of its sides is an item that goes on beside the next part.
        is_flanked: bool = false,
    };
};

/// Writes letters that stand where somebody else says, into the list that is being made: the text of an SVG drawing (`BoxToPaint.letters`).
pub const LetterWriter = extern struct {
    context: *anyopaque,
    /// `count` letters in the fonts of `style`. False: there was no memory for them.
    write: *const fn (context: *anyopaque, style: *const LayoutStyle, letters: [*]const PlacedLetter, count: u32, ink: *const Ink) callconv(.c) bool,

    pub const PlacedLetter = extern struct {
        /// The letter with the marks that stand on it.
        text: Str,
        /// Where it begins on its baseline, and what it is turned by around that, in degrees.
        x: f64,
        y: f64,
        turn: f64 = 0,
        /// By how much it is wider than its font has it, and higher, from there.
        wider: f64 = 1,
        taller: f64 = 1,
        /// It runs from right to left: it begins at its right end, which is where it is said to be then.
        goes_left: bool = false,
        /// The letters before it and behind it in its text, which it may be joined to; 0 for none.
        before: u32 = 0,
        behind: u32 = 0,
    };

    pub const Ink = extern struct {
        /// A colour of no alpha: nothing is within the letters.
        fill: display_list.Paint = .{},
        /// A line around them, 0 wide for none.
        stroke_width: f64 = 0,
        stroke: display_list.Paint = .{},
        /// `paint-order`: the line is under the letters.
        stroke_first: bool = false,
    };
};

/// Which colours a text has of a font with palettes (`CPAL`; CSS Fonts 4 9).
pub const LayoutPalette = extern struct {
    /// The fonts of this family of the page's (`LayoutFace.family`); empty: every font.
    family: Str = .empty,
    base: Base = .number,
    /// Which palette of the font it is; the first one where that has none of the number.
    number: u16 = 0,
    colour_count: u32 = 0,
    /// Those that are others than the font's.
    colours: ?[*]const Colour = null,
    /// It is made of several (`palette-mix()`), and the rest says nothing.
    mix: ?*const Mix = null,

    /// `light` and `dark`: the first one that the font says is for such a ground.
    pub const Base = enum(u8) { number, light, dark, _ };
    pub const Colour = extern struct { number: u16, color: display_list.Color };
    pub const Mix = extern struct {
        parts: [*]const Part,
        part_count: u32,
        /// How much is seen of what they make.
        alpha: f32 = 1,
        context: *const anyopaque,
        /// `one` with `share` of `other` in it, from 0 to 1.
        blend: *const fn (context: *const anyopaque, one: display_list.Color, other: display_list.Color, share: f64) callconv(.c) display_list.Color,

        /// Of `palettes` the font has the one that it would have of a text's (`TextLook.palettes`); `weight` is beside the others'.
        pub const Part = extern struct { palettes: [*]const LayoutPalette, palette_count: u32, weight: f64 };
    };
};

/// Characters whose letters nobody sees yet: a face of the page's own that has them is waited for (CSS Fonts 4 3.2, "render with an invisible fallback font face"). Those are seen
/// that one of the first `before` faces of the style (`LayoutFonts.faces`) has.
pub const TextWait = extern struct { first: u32, last: u32, before: u32 = 0 };

/// How letters look (LayoutSource.textLook). What it points to stands until the next read.
pub const TextLook = extern struct {
    color: display_list.Color = .black,
    /// `-webkit-text-stroke`: how wide, 0 for none.
    stroke: f64 = 0,
    stroke_color: display_list.Color = .black,
    /// The lines under, over and through it, of all elements that say so (CSS Text Decoration 3 2.1): the outermost first.
    lines: ?[*]const TextLine = null,
    line_count: u32 = 0,
    shadow_count: u32 = 0,
    /// The first is on top.
    shadows: ?[*]const TextShadow = null,
    /// `text-decoration-skip-ink`: the lines under and over it have gaps where a letter goes through them.
    gaps: Gaps = .letters,
    /// `font-synthesis-weight` and `-style`: letters are made bolder, or lean, where no font has them so.
    may_embolden: bool = true,
    may_lean: bool = true,
    /// `text-emphasis`: a character that stands over each letter, half as large as they are, 0 for none; and whether it stands under them.
    emphasis: u32 = 0,
    emphasis_color: display_list.Color = .black,
    emphasis_under: bool = false,
    /// Of a block: what a line of it ends with that is longer than the block, which cuts it off (`text-overflow`), and the last line of those that it shows (`block-ellipsis`, `-webkit-line-clamp`):
    /// "…", or words of the page's. Nothing: they end where they are cut. (A block that nobody sees says it as well.)
    cut_end: Str = .empty,
    clamp_end: Str = .empty,
    /// That last line is cut off behind any letter, and not between two words (`-webkit-line-clamp`).
    clamps_by_letter: bool = false,
    part_count: u32 = 0,
    /// The language of the text (BCP 47), empty where nothing says it: which of the machine's fonts has its ideographs (`FallbackRequest.language`).
    language: Str = .empty,
    /// The letters that are not drawn yet. The lines at them, their shadows and what is behind them are, and all has its room.
    waits: ?[*]const TextWait = null,
    wait_count: u32 = 0,
    palette_count: u32 = 0,
    /// `font-palette`.
    palettes: ?[*]const LayoutPalette = null,
    /// Its parts that are seen in another look, each somewhere else (CSS Pseudo 4 3, "highlight pseudo-elements"): what is selected, and what a script highlights.
    parts: ?[*]const TextPart = null,

    pub const Gaps = enum(u8) {
        none,
        /// But at ideographs and kana, most of which go through (`auto`).
        letters,
        all,
        _,
    };
};

/// The caret of a page (LayoutSource.caret), which stands at a letter, at the edge of a picture or in a block that is empty.
pub const TextCaret = extern struct {
    /// The Text or the field that it is in, or the element that it is beside or in.
    node: LayoutNode = .none,
    where: Where = .in_text,
    /// At the end of its line, which wraps there, and not at the start of the next one.
    upstream: bool = false,
    shape: Shape = .bar,
    /// In bytes of the text, and where the letter ends that is behind it: the same for none.
    offset: u32 = 0,
    until: u32 = 0,
    color: display_list.Color = .black,

    pub const Where = enum(u8) { in_text, before, behind, inside, _ };
    pub const Shape = enum(u8) { bar, block, underscore, _ };
};

/// A part of a text, from one of its bytes to another one, on a background of its own.
pub const TextPart = extern struct { from: u32, to: u32, background: display_list.Color = display_list.Color.black.withAlpha(0), look: TextLook = .{} };

pub const TextLine = extern struct {
    where: Where,
    style: Style = .solid,
    color: display_list.Color = .black,
    /// In px; NaN: the font's own.
    thickness: f64 = std.math.nan(f64),
    /// How far below the baseline (`text-underline-offset`), and NaN where that is the font's to say.
    offset: f64 = std.math.nan(f64),
    /// Of the element that has the line: it is as thick as that one's letters say, whatever is in it.
    font_size: f64,
    /// Below all of the letters, and not at the font's place (`text-underline-position: under`).
    is_below: bool = false,
    /// Where the font has its own line (`text-underline-position: from-font`), and as thick as that (`text-decoration-thickness: from-font`), where it says so.
    place_by_font: bool = false,
    thickness_by_font: bool = false,
    /// A line under the text is on the other side of its letters, and one over it where that would be: beside a line that goes down, `text-underline-position` says which side is which.
    is_across: bool = false,
    /// `text-decoration-inset`: how much shorter it is where the element begins, and where that ends.
    inset: [2]f64 = @splat(0),
    /// ... and so many percent of how long that is, on all of its lines; `clones`: each of them is as one of its own (`box-decoration-break: clone`).
    inset_percent: [2]f64 = @splat(0),
    clones: bool = false,
    /// The element that says so, "the decorating box". (A pseudo-element's own lines have none.)
    owner: LayoutNode = .none,
    /// The renderer's: how far the baseline of the element is below that of the text, whose letters may be raised in it, and how far its font goes above and below that; NaN: as the text's own.
    /// "The UA must use a single thickness and position on each line for the decorations deriving from a single decorating box" (CSS Text Decoration 4 2.9).
    below: f64 = 0,
    ascent: f64 = std.math.nan(f64),
    descent: f64 = std.math.nan(f64),

    pub const Where = enum(u8) { under, over, through, _ };
    pub const Style = enum(u8) { solid, double, dotted, dashed, wavy, _ };
};

/// How large the button of a file's control is (`::file-selector-button`), which is on the control's line beside its label. What is above it is so by the sides of its lines.
pub const FileButton = extern struct {
    /// Its margin, its border and its padding, above its content and below it, and both beside that.
    above: f32 = 3,
    below: f32 = 3,
    beside: f32 = 14,
    /// How large its letters are; 0: as large as those of the control.
    letters: f32 = 0,
    /// Its content box, where its style says how high it is, or how wide: `as_letters` where these do.
    height: f32 = as_letters,
    width: f32 = as_letters,
    /// It is no less high than this.
    least_height: f32 = 0,

    pub const as_letters: f32 = -1;
    /// What it says, and what is beside it while there is no file.
    pub const text = "Choose File";
    pub const no_file = "No file chosen";
    /// Between the two.
    pub const gap = 4;
    pub const none: FileButton = .{ .above = 0, .below = 0, .beside = 0, .height = 0, .width = 0 };

    /// How high its content is, in which a line of its letters is `line` high.
    pub fn contentHeight(self: *const FileButton, line: f64) f64 {
        return @max(if (self.height == as_letters) line else self.height, self.least_height);
    }

    /// How wide, where its text is `letters_` wide.
    pub fn contentWidth(self: *const FileButton, letters_: f64) f64 {
        return if (self.width == as_letters) letters_ else self.width;
    }
};

/// What a control says (LayoutSource.controlLabel). Its letters look as `look` has it.
pub const ControlLabel = struct {
    text: Str = .empty,
    look: TextLook = .{},
    /// It is the hint of an empty field (`::placeholder`), laid out as the field's text would be, in this style of its own, which stands until the source is asked again.
    hint: ?LayoutStyle = null,
    /// The button that is before it, of a file's control (`::file-selector-button`): what is on it, in letters of its own, and how thick its margins, its borders and its paddings are, by the page's sides. The box
    /// is painted as `file_button` of the control.
    button: ?Button = null,

    pub const Button = struct { text: Str = .empty, look: TextLook = .{}, style: LayoutStyle = .{}, margin: [4]f64 = @splat(0), border: [4]f64 = @splat(0), padding: [4]f64 = @splat(0) };
};

pub const TextShadow = extern struct { x: f64, y: f64, blur: f64, color: display_list.Color };

/// A font's file (LayoutSource.fontFile).
pub const FontFile = struct { data: []const u8, face: u32 = 0, key: u64 = 0 };

/// A text and what is shown for it (LayoutSource.shownText).
pub const LayoutShownText = extern struct {
    text: Str = .empty,
    shown: Str = .empty,
    /// For each byte of `text` the offset in `shown` at which begins what is shown for the
    /// letter it is in, and behind the last one the length of `shown`: one more than `text`
    /// has bytes. They never go down, and a letter that shows nothing has the offset of the
    /// next one. Null: each letter is at the same offset in both.
    starts: ?[*]const u32 = null,
};

/// A foreignObject in a drawing (LayoutSource.foreignObjects): how wide and how high its
/// border box is, in the units of the drawing, and what takes a point from its corner to
/// one from the corner of the svg element's content box: x to `a` x + `c` y + `e`, y to
/// `b` x + `d` y + `f`.
pub const ForeignBox = extern struct {
    node: LayoutNode,
    width: f64,
    height: f64,
    matrix: extern struct { a: f64, b: f64, c: f64, d: f64, e: f64, f: f64 },
};

/// The boxes of an element from the corner of its border box, which is as large as
/// `width` and `height` say (LayoutSource.clipPathAt).
pub const ClipBoxes = extern struct { width: f64, height: f64, margin: Rect, padding: Rect, content: Rect };

/// A row of a float's shape (LayoutSource.floatShape): from where to where it is. Nothing of it is in one whose `right` is not after its `left`.
pub const ShapeRow = extern struct { left: f32, right: f32 };

/// How the lines beside a float lie on the page (LayoutSource.floatShape).
pub const ShapeLines = packed struct(u8) {
    /// They go down the page, or up.
    crosses: bool = false,
    /// What they count from is at the right of the float, and not at its left; and at its bottom, not at its top.
    from_right: bool = false,
    from_below: bool = false,
    rest: u5 = 0,
};

/// What a clip path has at a point (LayoutSource.clipPathAt). The last four: it is that
/// edge of the box "including any corner shaping" (CSS Masking 1 5.1), which the
/// renderer has (`corners`).
pub const ClipPathAt = enum(u8) { shown = 0, cut_off = 1, border_box = 2, padding_box = 3, content_box = 4, margin_box = 5 };

/// The corners of a box as they are used (LayoutSource.corners): from the top left
/// round.
pub const BoxCorners = extern struct {
    /// How far a corner's curve goes along the top or the bottom of the box, and
    /// along its side; 0 twice for a right angle.
    radii: [4][2]f64 = @splat(.{ 0, 0 }),
    /// How it is curved, the superellipse parameter of `corner-shape` (CSS Borders 4
    /// 3.7): 1 is a quarter of an ellipse, 0 a straight line, infinity a right angle;
    /// below zero it is cut into the box, -1 as the quarter of an ellipse around the
    /// corner and -infinity as a rectangle.
    shapes: [4]f64 = @splat(1),
};

/// The box that a transform is about and has its percentages of
/// (LayoutSource.transform): its border box, and its content box from the corner of
/// that.
///
/// `holder` is what it is in, its containing block, whose boxes are from the corner of this one's border box: of one that the viewport holds the viewport, and no node.
pub const TransformBox = extern struct {
    width: f64,
    height: f64,
    content: Rect,
    holder: LayoutNode = .none,
    holder_border: Rect = .{},
    holder_padding: Rect = .{},
    holder_content: Rect = .{},
};

/// What moves a box and what is in it (LayoutSource.transform). Column by column:
/// the number of column c and row r is at c * 4 + r.
pub const BoxTransforms = extern struct {
    /// Its own: `translate`, `rotate`, `scale` and `transform` about
    /// `transform-origin`.
    own: [16]f64 = in_place,
    /// What the boxes in it are seen through: `perspective` about
    /// `perspective-origin`.
    contents: [16]f64 = in_place,
    /// It is made of where the box stands in `TransformBox.holder` too, or of how large that is (Motion Path 1). Such a one is asked for again whenever either may be another, with nothing said of the
    /// box; any other is of the box's own size and its style alone, as `translate` in percent is.
    of_holder: bool = false,

    pub const in_place: [16]f64 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
};

/// What a layout pass has left to read (LayoutSource.passEnds).
pub const LayoutRest = enum(u8) { nothing = 0, reported = 1, whole = 2 };

/// The byte that stands before a label of a select (LayoutSource.text).
pub const LayoutLabel = struct {
    pub const option: u8 = 'o';
    /// One in a group, which is shown to the right of the group's label.
    pub const option_in_group: u8 = 'i';
    /// An optgroup's.
    pub const group: u8 = 'g';
    /// What the button of a popup of many choices says of how many are taken ("2 selected"; HTML 15.5.16, GitHub #2446): it is shown without an option too.
    pub const count: u8 = 'n';
};

/// A document's layout input revision, in two parts (LayoutSource.revision;
/// geo-design 3 and 6 item 5, GitHub #547).
pub const LayoutRevision = extern struct {
    /// The DOM tree version: every mutation of what is in the document moves it,
    /// and while the document is laid out Crane reports each one as it happens
    /// (`invalidateLayout`: the node whose children, data or attributes
    /// changed). A move with no report since means a change went unreported:
    /// lay out the whole document.
    tree: u64 = 0,
    /// Every other input that may change any box, as one number: the
    /// document's style sheets and media, the style changes the style engine
    /// could not narrow to elements, the slots it could not, its environment
    /// and its viewport. A move of it lays out the whole document; nothing
    /// reports it per node. A style change narrowed to elements moves
    /// neither part: each element is reported (`.style`, `.inherited`).
    document: u64 = 0,
};

pub const ScrollBehavior = enum(u8) { auto, instant, smooth };

/// The viewport: CSSOM View and media queries.
pub const Viewport = extern struct {
    width: f64,
    height: f64,
    device_pixel_ratio: f64,
    visual: Rect,
};

/// CSS Env 1 section 2, VirtualKeyboard's keyboard inset variables and
/// Window Controls Overlay's title bar variables. CSS pixels except
/// preferred_text_scale, a unitless multiplier. No DOM or CSS module
/// crosses this seam.
pub const CssEnvironmentVariable = enum(u8) {
    safe_area_inset_top,
    safe_area_inset_right,
    safe_area_inset_bottom,
    safe_area_inset_left,
    safe_area_max_inset_top,
    safe_area_max_inset_right,
    safe_area_max_inset_bottom,
    safe_area_max_inset_left,
    keyboard_inset_top,
    keyboard_inset_right,
    keyboard_inset_bottom,
    keyboard_inset_left,
    keyboard_inset_width,
    keyboard_inset_height,
    titlebar_area_x,
    titlebar_area_y,
    titlebar_area_width,
    titlebar_area_height,
    viewport_segment_width,
    viewport_segment_height,
    viewport_segment_top,
    viewport_segment_right,
    viewport_segment_bottom,
    viewport_segment_left,
    preferred_text_scale,
};

/// Allocation-free host value; null means undefined and selects env()'s
/// fallback. x/y index viewport segments horizontally/vertically; ignored
/// for scalars. Hosts supply finite values and bump cssEnvironmentRevision
/// whenever a value changes. Available without the layout capability.
/// DOM callers pass the document's tab - its realm's (runtime.TabScope:
/// recipes step 7's document -> TabId mapping), 0 for a realm of no tab;
/// built-in platforms answer per Browser, ignoring tab.
pub inline fn cssEnvironmentVariable(browser: *BrowserPlatform, tab: TabId, variable: CssEnvironmentVariable, x: u32, y: u32) ?f64 {
    return impl.cssEnvironmentVariable(browser, tab, variable, x, y);
}

/// Changes to any CSS environment value advance this revision. The style
/// engine compares it on reads and invalidates its cached computed styles.
/// Immutable headless defaults have revision 0. Allocation-free; no layout
/// capability required. TabId has the same scope as cssEnvironmentVariable.
/// A platform whose revision moves must also tell its own layout: a
/// renderer that keeps a document's layout current compares no revision
/// while nothing reported a change and `LayoutSource.pulledInputs` is
/// unmoved (GitHub #585), and the environment is the platform's input,
/// which neither names.
pub inline fn cssEnvironmentRevision(browser: *BrowserPlatform, tab: TabId) u64 {
    return impl.cssEnvironmentRevision(browser, tab);
}

/// What Crane reports changed of a node while its document is laid out
/// (`invalidateLayout`; GitHub #547). A renderer that keeps a box tree marks
/// what the report reaches; one that does not lays out again.
pub const InvalidationReason = enum(u8) {
    /// The node's flat-tree children changed: one moved, a slot's
    /// assignment, a shadow root attached.
    tree,
    /// The element's computed style, or its pseudo-elements', may have
    /// changed (a style invalidation reached it, or a dynamic state of its
    /// own): read it again.
    style,
    /// One of the element's attributes changed, or something read of it
    /// that is not its style: an image's natural size, what an object
    /// represents. An attribute's change is told where the renderer has read
    /// what an attribute decides (`LayoutSource.attribute`, `naturalSize`,
    /// the label that `text` answers) of an element of the same name in the
    /// document: a box of any other is made from none (GitHub #1125).
    attribute,
    /// The Text node's data changed.
    text,
    /// The element's style changed in a value its children inherit or
    /// read: read each child's style again (a child whose own style did not
    /// change keeps it).
    inherited,
    /// `child` was inserted into the node (DOM insert; GitHub #584). A
    /// renderer may read it as `.tree` on the node.
    inserted,
    /// `child` was removed from the node (DOM remove). A renderer may read
    /// it as `.tree` on the node. Reports are read lazily: by the read,
    /// `child` may be freed and its id name nothing (LayoutNode's
    /// generation), so a renderer that keeps boxes finds the removed node's
    /// by the id it kept, never through the source.
    removed,
    /// The element went to another document. What changes in it there is not
    /// told here, so what a renderer keeps of it is of no use wherever it is by the
    /// time that this is read - it may be back where it was. Told of each element
    /// of what was taken out of the document, from the top, before any of them is
    /// changed there: so what stood in the box of one that was told of is known.
    adopted,
    /// The element is transformed otherwise than it was (`LayoutSource.
    /// transform`), and nothing else of its style that a layout reads is another
    /// (GitHub #513): no box is laid out again for it, but the element, and what
    /// is in it, is somewhere else, and may reach out of what holds it as it did not. An
    /// animation's every frame is one.
    transform,
};

/// The node's box metrics; null: no layout box (offsetWidth 0, offsetParent
/// null, ...).
pub inline fn layoutBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?BoxMetrics {
    comptime gate(.layout, "layoutBox");
    return impl.layoutBox(browser, document, node);
}

/// The node's box's sizes (GitHub #585): `layoutBox`'s offset width and
/// height and its client rect, the same answer, without what a size read
/// needs no part of - the box's position, its offsetParent, its scrollable
/// overflow. Blink's HTMLElement::offsetWidthForBinding reads only
/// LayoutBoxModelObject::OffsetWidth, WebKit's Element::offsetWidth only
/// its renderer's offsetWidth(). Null: no layout box.
pub inline fn boxSize(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?BoxSize {
    comptime gate(.layout, "boxSize");
    return impl.boxSize(browser, document, node);
}

/// Which layout of the document a geometry read made now (`layoutBox`,
/// `boxSize`, `clientRects`) would answer from: a number that no earlier one
/// of its layouts had (a count, which skips 0 where it wraps), but that one
/// with the same boxes in the same places may keep, as when the layout was
/// told of a colour alone; or 0 when the read would lay the document out first
/// (GitHub #59). Lays nothing out itself and reads no style. Crane keeps the
/// number of the layout that its observers of boxes were asked by, and asks
/// again at the end of a task that changed the document: another number, or
/// 0, is a reason for an update of the rendering - the layout may be current
/// and new, where script changed a box and read it in one task. 0 for a
/// document that was never laid out, and from a renderer that cannot tell: an
/// update more, and never one missed. (Whether a layout is due is Blink's
/// LocalFrameView::NeedsLayout, WebKit's LocalFrameViewLayoutContext::
/// needsLayout and Gecko's PresShell::NeedFlush; those three ask for the frame
/// where the change is made, whatever is read afterwards.)
pub inline fn currentLayout(browser: *BrowserPlatform, document: LayoutNode) u32 {
    comptime gate(.layout, "currentLayout");
    return impl.currentLayout(browser, document);
}

/// A frame of `document` is at the point where its ResizeObservers are told: each box that has fallbacks (`LayoutAnchors.options`) keeps the one that it is placed
/// by now for its last successful one (CSS Anchor Positioning 1 6.5.1.1; GitHub #2410), which its next layouts try first. What a script reads between two frames
/// leaves nothing. Lays nothing out.
pub inline fn noteFallbacks(browser: *BrowserPlatform, document: LayoutNode) void {
    comptime gate(.layout, "noteFallbacks");
    return impl.noteFallbacks(browser, document);
}

/// Whether `document` has the layout `number` still (`currentLayout`), where the caller knows that what nobody reports stands as it did then (LayoutSource.pulledInputs):
/// what asks once more in a frame for each read of a style there. False where that takes more than a look; `currentLayout` says then.
pub inline fn layoutStands(browser: *BrowserPlatform, document: LayoutNode, number: u32) bool {
    comptime gate(.layout, "layoutStands");
    return impl.layoutStands(browser, document, number);
}

/// The node's box's content box (GitHub #875), where a percentage of its
/// padding is resolved against what only the renderer knows. An operation of
/// its own: a loop of offsetWidth reads pays nothing for it. Blink's
/// LayoutReplaced and ResizeObserver read PhysicalContentBoxRect and
/// ContentSize, WebKit's contentBoxRect, Gecko's nsIFrame::GetContentRect.
/// Null: no layout box.
pub inline fn contentBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?ContentBox {
    comptime gate(.layout, "contentBox");
    return impl.contentBox(browser, document, node);
}

/// The node's box's used values (GitHub #710): what getComputedStyle()
/// answers for a size, a margin, a padding or an inset. Null: no layout box,
/// and the computed value stands. Blink's CSSValueFromComputedStyleInternal of
/// each such property reads its LayoutBox, Gecko's nsComputedDOMStyle the
/// frame, WebKit's Style::Extractor the renderer.
pub inline fn usedBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?UsedBox {
    comptime gate(.layout, "usedBox");
    return impl.usedBox(browser, document, node);
}

/// The tracks of the grid container that the node's box is (CSS Grid 2 7.2.6; GitHub
/// #512), whose sizes are the caller's: getComputedStyle() answers for the two templates
/// with them, and a page counts the columns that `repeat(auto-fill, ...)` made so. Null: no
/// layout box, or none of a grid container, and the computed value stands. (Blink's
/// ComputedStyleUtils::ValueForGridTrackList asks LayoutGrid::TrackSizesForComputedStyle,
/// Gecko's nsComputedDOMStyle::GetGridTemplateColumnsRows the frame's ComputedGridTrackInfo,
/// WebKit's Style::Extractor RenderGrid::trackSizesForComputedStyle.)
pub inline fn gridTracks(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, axis: GridAxis, allocator: std.mem.Allocator) Error!?GridTracks {
    comptime gate(.layout, "gridTracks");
    return impl.gridTracks(browser, document, node, axis, allocator);
}

/// getClientRects (CSSOM View 6): the border box of each of the node's box
/// fragments, in content order, in viewport coordinates (CSS px), OWNED;
/// empty with no box.
pub inline fn clientRects(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: std.mem.Allocator) Error![]Rect {
    comptime gate(.layout, "clientRects");
    return impl.clientRects(browser, document, node, allocator);
}

/// `rect` of the document's viewport from the corner of the node's border box, where the layout has it (`.into`), or a part of that box in the
/// viewport (`.out_of`): with the transforms of the box and of those around it undone, or done (GitHub #513) - the smallest rectangle around the
/// corners, then. Or a part of the box in the viewport as if nothing were transformed (`.laid_out`), which is what an image's `x` and `y` are of
/// (CSSOM View 8). One of no size is a point. What a frame is in, and what a pointer is over, is asked so: MouseEvent's offsetX is "relative to the
/// origin of the padding edge of the target node" however that is turned, and what is at a point in a scaled frame is at another one of the page
/// in it. An inline box's corner is that of its first line (`clientRects`). Blink's LayoutObject::AbsoluteToLocalPoint and LocalToAbsoluteQuad,
/// Gecko's nsLayoutUtils::TransformRect, WebKit's RenderObject::absoluteToLocal. Null: no layout box, or none that a point is on (one that is
/// scaled to nothing, or behind the eye).
pub inline fn mapRect(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, rect: Rect, way: BoxWay) ?Rect {
    comptime gate(.layout, "mapRect");
    return impl.mapRect(browser, document, node, rect, way);
}

/// The boxes with `position: sticky` that the node's box is, or is in, and that stick in the box of `scroller` - the document's node: in the
/// viewport - the outermost first, OWNED: so that who asks knows where they are at any scroll position, and not at the one of now alone. A view
/// progress timeline goes by it (Scroll-driven Animations 1 3.1: "the latest position at which ...").
pub inline fn stickyBoxes(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, scroller: LayoutNode, allocator: std.mem.Allocator) Error![]StickyBox {
    comptime gate(.layout, "stickyBoxes");
    return impl.stickyBoxes(browser, document, node, scroller, allocator);
}

/// Where the letters from `first` to `last` of a Text node are (GitHub #1145): a
/// rectangle for each line that some of them are on, as high as the letters there,
/// in viewport coordinates (CSS px), OWNED; one of no width where the two are one
/// place. In bytes, as `TextAt.offset`. Empty with no box. A Range's rectangles
/// (CSSOM View 9): "the part that is selected, not the whole line box". Blink's
/// LayoutText::AbsoluteQuadsForRange, Gecko's nsRange::CollectClientRectsAndText,
/// WebKit's RenderText::absoluteQuadsForRange.
pub inline fn textRects(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, first: usize, last: usize, allocator: std.mem.Allocator) Error![]Rect {
    comptime gate(.layout, "textRects");
    return impl.textRects(browser, document, node, first, last, allocator);
}

/// The pieces on the lines of a Text node, or of the text that a pseudo-element
/// generates, in the text's order, OWNED (GitHub #1191). A line's end ends one, and
/// so do spaces that collapse: the letters of each stand beside one another both
/// there and in the text. A line break that is kept is one of its own, of no width,
/// and a hyphen that a line ends with is in none. Empty for a text that is on no
/// line, and with no box. The text boxes of a DevTools client's snapshot; Blink's
/// LayoutText::GetTextBoxInfo.
pub inline fn textBoxes(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: std.mem.Allocator) Error![]TextBox {
    comptime gate(.layout, "textBoxes");
    return impl.textBoxes(browser, document, node, allocator);
}

/// What the lines of `node` end with that is in no text of the page (GitHub #2370): of an element, whether one of its own lines
/// is longer than its room, and whether the last one that it shows has more behind it; of a Text node, whether a line ends
/// within one of its words. So the fonts of what stands there then - the strings of `text-overflow`, `block-ellipsis` and
/// `hyphenate-character` - are asked for where it is shown and nowhere else. None with no box.
pub inline fn lineEnds(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) LineEnds {
    comptime gate(.layout, "lineEnds");
    return impl.lineEnds(browser, document, node);
}

/// What there is to be seen of `document` as it is now, laid out where that is to do, written into `to` (GitHub #717): in the viewport's coordinates, so that what is scrolled away is above and to the
/// left of 0. The page's canvas is `canvas`, which is the viewport for the window alone and all of the page for a picture of that, and nothing beyond it is seen: what reaches nowhere into it need not be written. True from a renderer that wrote it; false: it has no layout to say
/// anything of, or nothing is written. The caller says how large the list is, and what is under it.
pub inline fn displayList(browser: *BrowserPlatform, document: LayoutNode, canvas: Rect, to: *display_list.Builder) Error!bool {
    comptime gate(.layout, "displayList");
    return impl.displayList(browser, document, canvas, to);
}

/// The picture of an element of `document` that is captured (LayoutSource.captured), as `displayList` writes one: all that is in it but for what is captured itself, with what the element says of its own
/// look - its opacity, its filter - and nothing that is around it, nor its own transform. Its border box begins at 0, 0; the document element's is the whole window, with the canvas of the page.
/// Where `element` is the document itself it is the page with all that is in it, in the viewport's coordinates, for who keeps that while the page goes on. False where the element has no box.
pub inline fn elementList(browser: *BrowserPlatform, document: LayoutNode, element: LayoutNode, to: *display_list.Builder) Error!bool {
    comptime gate(.layout, "elementList");
    return impl.elementList(browser, document, element, to);
}

/// Whether the box of `node` is in one piece, or in several, in more than one column (CSS Fragmentation 4 2.1, "box fragment"; an inline box on several lines is in one).
pub const BoxPieces = enum(u8) { no_box, one, several };

pub inline fn boxPieces(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) BoxPieces {
    comptime gate(.layout, "boxPieces");
    return impl.boxPieces(browser, document, node);
}

/// Where each of `nodes` stands in the order in which `document` is painted, the lowest first: into `places`, as many. One without a box is before all others. False where nobody paints it.
pub inline fn paintPlaces(browser: *BrowserPlatform, document: LayoutNode, nodes: []const LayoutNode, places: []u32) bool {
    comptime gate(.layout, "paintPlaces");
    return impl.paintPlaces(browser, document, nodes, places);
}

/// What there is to be seen of `document` on sheets of paper, written into `to` (`displayList`): how many of them. Where each is `sheet.tell` hears; a box that sticks out of one is between that and
/// the next, and what is seen on every sheet is in the list as often. The document is laid out for that alone, with the styles and the pictures that its source has now: who asks says before that its
/// media are those of paper.
pub inline fn printList(browser: *BrowserPlatform, document: LayoutNode, sheet: PrintSheet, to: *display_list.Builder) Error!PrintedSheets {
    comptime gate(.layout, "printList");
    return impl.printList(browser, document, sheet, to);
}

/// The metrics of the font that the renderer measures the text of a family
/// with: of `family`, a name in any case of its letters, or, where that is
/// empty, of `generic` (`none`: what it takes where a list has no family that it
/// knows). Null for a family that it has no font of, and from a renderer that
/// measures no text. CSS's font-relative units are made of it (CSS Values 4
/// 6.1.1: ex, cap and ch; GitHub #1207) where a page has not loaded the font
/// itself: the text and a box as wide as so many of its letters come from one
/// source, on every system. Asked for a length in one of those units and for
/// nothing else; it lays nothing out.
pub inline fn textMetrics(browser: *BrowserPlatform, family: Str, generic: LayoutGenericFamily, request: FontRequest) ?FontMetrics {
    comptime gate(.layout, "textMetrics");
    return impl.textMetrics(browser, family, generic, request);
}

/// The nearest box around `node`'s, in its containing block chain, that does
/// not show all of what is in it (GitHub #640): what an IntersectionObserver
/// clips a target to (Intersection Observer 3.2.7 step 3), and the scrolling
/// boxes that scrollIntoView() and a turn of the wheel go through (CSSOM View 1
/// "scroll a target into view"). `within` ends the walk, exclusive: `.none` for
/// the viewport. Null: no such box, or no layout box. Blink's
/// LayoutObject::MapToVisualRectInAncestorSpace and Gecko's
/// DOMIntersectionObserver::EdgeInclusiveIntersection walk the same chain.
pub inline fn clipAround(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, within: LayoutNode) ?Clip {
    comptime gate(.layout, "clipAround");
    return impl.clipAround(browser, document, node, within);
}

/// Where in the text that `node` shows the place `at` is, and which line it is on
/// (GitHub #1067): the caret of a text area and of a field, a press in one, a key that
/// goes a line on. Of a Text node the same, for the rectangles of a Range. Of an element
/// with a `.point`: in the text that is nearest to it of all that is in the element's box,
/// for a press on the page and caretPositionFromPoint() (GitHub #1143, #514). And from any
/// place on to the next line of the page, or to the ends of its own, for the arrows and for
/// Selection.modify() (GitHub #1151). Null: no layout box, or nothing in it that a caret
/// could be in or beside.
pub inline fn textPlace(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, at: TextAt) ?TextPlace {
    comptime gate(.layout, "textPlace");
    return impl.textPlace(browser, document, node, at);
}

/// How far each letter of `text` (UTF-8) goes in `style`, on one line with nothing
/// beside it (GitHub #1167): what SVG's own layout of a text begins with (SVG 2 11.5: "the
/// position of the corresponding typographic character as determined by the CSS
/// renderer"), which no box of a document answers. `advances` is as long as `text` and is
/// written: at the first byte of a letter - a character with the marks that stand on it -
/// how far the next one is, `letter-spacing` and `word-spacing` with it, and NaN at every
/// other byte. Of `style` the font and the two spacings count: the letters of `text` and its
/// white space are as they are to be shown. Null: the renderer measures no text. Blink's
/// and Gecko's SVG text has a line of the page's own layout to ask, WebKit's a TextRun of
/// each letter (SVGTextMetrics).
pub inline fn measureText(browser: *BrowserPlatform, style: *const LayoutStyle, text: []const u8, advances: []f64) ?TextMeasure {
    comptime gate(.layout, "measureText");
    return impl.measureText(browser, style, text, advances);
}

/// How far `text` (UTF-8) goes in `style`, on one line with nothing beside it, how high the font of it is, and what its letters cover: what a canvas's
/// measureText() answers (HTML 4.12.5.1.12; GitHub #1442). Of `style` the font and the two spacings count, and the text is as it is to be shown, its white
/// space too: it is as wide as in a box of that style. Of no document, and from the thread of any agent, a worker's as well. Null: the renderer measures no
/// text. Blink's and WebKit's TextMetrics and Gecko's CanvasRenderingContext2D ask their font code for the same (Font::Width and the glyphs' bounds,
/// gfxTextRun::MeasureText).
pub inline fn textInk(browser: *BrowserPlatform, style: *const LayoutStyle, text: []const u8) ?TextInk {
    comptime gate(.layout, "textInk");
    return impl.textInk(browser, style, text);
}

/// Calls `draw` with a writer of letters for `to`, for as long as that takes: who writes a drawing into a list outside of any page's (`LayoutSource.paint` has its writer of the layout) needs one
/// for the texts in it (GitHub #1798). `font_file` is as `textGlyphs` has it. False: `draw` said so, or the renderer draws no letters, and then `draw` was not called.
pub inline fn withLetterWriter(browser: *BrowserPlatform, font_file: @FieldType(LayoutSource, "fontFile"), to: *display_list.Builder, context: *anyopaque, draw: *const fn (context: *anyopaque, writer: *const LetterWriter) callconv(.c) bool) bool {
    comptime gate(.layout, "withLetterWriter");
    return impl.withLetterWriter(browser, font_file, to, context, draw);
}

/// The letters of `text` (UTF-8) in `style`, written into `to` as `GlyphRun`s (GitHub #717): what a canvas's fillText() and strokeText() draw (HTML 4.12.5.1.12). They stand on one line that begins at 0, 0
/// on the alphabetic baseline, not rounded, each where `textInk` counts it, so that the last one ends at that `width`. `outline` is `GlyphRun.outline`: how wide the line around them is, 0 for the
/// letters filled. Of `style` the font and the two spacings count. `font_file` has the files of the fonts that a page loaded (LayoutSource.fontFile). Of no document, and from the thread of any agent.
/// False: the renderer draws no letters, and nothing is written.
pub inline fn textGlyphs(browser: *BrowserPlatform, font_file: @FieldType(LayoutSource, "fontFile"), style: *const LayoutStyle, text: []const u8, paint: display_list.Paint, outline: f32, to: *display_list.Builder) Error!bool {
    comptime gate(.layout, "textGlyphs");
    return impl.textGlyphs(browser, font_file, style, text, paint, outline, to);
}

/// scrollTop/Left; the viewport's when `node` is the document.
pub inline fn scrollPosition(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) Point {
    comptime gate(.layout, "scrollPosition");
    return impl.scrollPosition(browser, document, node);
}

/// Where the viewport was scrolled to as `document` was laid out last, or somebody scrolled it since. Lays nothing out: for who writes the place down, to scroll there again (GitHub #2260).
pub inline fn lastScrollPosition(browser: *BrowserPlatform, document: LayoutNode) Point {
    comptime gate(.layout, "lastScrollPosition");
    return impl.lastScrollPosition(browser, document);
}

pub inline fn setScrollPosition(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, point: Point, behavior: ScrollBehavior) void {
    comptime gate(.layout, "setScrollPosition");
    return impl.setScrollPosition(browser, document, node, point, behavior);
}

/// From where to where `setScrollPosition` can have the scrolling box of `node`, or the viewport when `node` is `document`. Nothing moves for the question (GitHub #2736).
pub inline fn scrollRange(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ScrollRange {
    comptime gate(.layout, "scrollRange");
    return impl.scrollRange(browser, document, node);
}

/// The least scroll position of a box on each axis, and the largest: below 0 where a box begins at its right side or at its bottom.
pub const ScrollRange = struct { least: Point = .{}, most: Point = .{} };

/// elementsFromPoint (CSSOM View 5): the elements whose boxes are at `point`
/// (viewport coordinates, CSS px), topmost first in painting order, OWNED; a
/// hit on a text run or a pseudo-element's box answers its element, which is
/// there again where the box of another is between two of its own. Empty
/// with no layout, and for a point outside the viewport.
///
/// The id of a Text node may be among them, before that of the element whose box
/// the text is in: it may be the child of one that has none (`display: contents`),
/// which the renderer need not know. Crane finds it from the text.
///
/// An svg element whose box is there is among them whatever its
/// `pointer-events` and its `visibility` are: what is drawn in it may be seen
/// and take a pointer where the element does not, and Crane knows what is
/// (dom.svg_geometry; GitHub #1096). It asks the svg element itself.
pub inline fn hitTest(browser: *BrowserPlatform, document: LayoutNode, point: Point, targets: HitTargets, allocator: std.mem.Allocator) Error![]LayoutNode {
    comptime gate(.layout, "hitTest");
    return impl.hitTest(browser, document, point, targets, allocator);
}

/// HTML's "being rendered"; false with no layout.
pub inline fn isRendered(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) bool {
    comptime gate(.layout, "isRendered");
    return impl.isRendered(browser, document, node);
}

/// innerText's rendered text, OWNED; null: Crane uses the not-rendered steps.
pub inline fn renderedText(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: std.mem.Allocator) Error!?[]u8 {
    comptime gate(.layout, "renderedText");
    return impl.renderedText(browser, document, node, allocator);
}

pub inline fn viewport(browser: *BrowserPlatform, tab: TabId) Viewport {
    comptime gate(.layout, "viewport");
    return impl.viewport(browser, tab);
}

/// Crane reports a change; the implementation lays out lazily. `child`:
/// for `.inserted` and `.removed`, the node inserted into or removed from
/// `node`, `.none` when it makes no box (neither an element nor a Text
/// node); `.none` for every other reason.
///
/// The answer, of a change of a child list (`.tree`, `.inserted`, `.removed`)
/// and of a Text's data (`.text`): true when the implementation reads that
/// list, or that text, from the source again before it answers anything from
/// it, whatever else changes there until then. Crane then tells it of no other
/// change of the same list or text until it has read it (GitHub #1125): a page
/// that puts a thousand rows into one list has the list reported, not each
/// row. Another change of the same node is still told (its style, an
/// attribute), and so is one of a node in it, and the removal of a subtree
/// that holds an element with a scroll position (`setScrollPosition`), which
/// ends with it. False is always right, and an implementation that has
/// something else to do for each change answers it. For any other reason the
/// answer says nothing.
pub inline fn invalidateLayout(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, reason: InvalidationReason, child: LayoutNode) bool {
    comptime gate(.layout, "invalidateLayout");
    return impl.invalidateLayout(browser, document, node, reason, child);
}

/// Before a layout-dependent query that must be current.
pub inline fn forceLayout(browser: *BrowserPlatform, document: LayoutNode) void {
    comptime gate(.layout, "forceLayout");
    return impl.forceLayout(browser, document);
}

/// How the platform's layout reads Crane's tree and computed values, for
/// every document of `browser`: once, as the Browser starts, before any
/// other 6.9 call. The source's context outlives every 6.9 call of the
/// Browser.
pub inline fn setLayoutSource(browser: *BrowserPlatform, source: LayoutSource) void {
    comptime gate(.layout, "setLayoutSource");
    return impl.setLayoutSource(browser, source);
}

/// `document` is gone (its end, the point that ends its style engine): the
/// implementation frees what it keeps for it. Its node ids name nothing
/// after this; a later read about it answers as for a document never laid
/// out.
pub inline fn discardLayout(browser: *BrowserPlatform, document: LayoutNode) void {
    comptime gate(.layout, "discardLayout");
    return impl.discardLayout(browser, document);
}

/// Gives back what the implementation keeps of `browser`'s documents and can make
/// again, their boxes and lines: of each that nobody has asked about for `rest_ns`,
/// and of all for a rest of 0, when memory is short. It keeps what it cannot make
/// again, how far each of them is scrolled. The next read about such a document
/// lays it out again and answers as the kept layout would have.
///
/// `now` is the event loop's time, for the implementation reads no clock: the rest
/// of a document begins at the first call behind the last question about it. The
/// answer is how long it is until the next one's is over, and null where no layout
/// is kept, so that the loop wakes for nothing. From the event loop, between two
/// tasks: never while a layout reads the source.
pub inline fn releaseLayouts(browser: *BrowserPlatform, now: Instant, rest_ns: u64) ?u64 {
    comptime gate(.layout, "releaseLayouts");
    return impl.releaseLayouts(browser, now, rest_ns);
}

// ============================================================================
// 6.10 Capabilities offered to pages
// ============================================================================
//
// Every operation below is per Browser, called on the requesting agent's
// thread (section 4), and gated on its capability. Crane draws no prompt,
// dialog or picker: a platform uses the OS's own permission requests and
// native system UI; with no window it drops the Reply and Crane takes the
// spec's unsupported path.

// ---- 6.10.1 Permissions [os_permissions] (section 8) ----

/// A powerful feature's name (Permissions, the registry).
pub const PermissionName = enum(u16) {
    accelerometer,
    ambient_light_sensor,
    background_fetch,
    background_sync,
    bluetooth,
    camera,
    clipboard_read,
    clipboard_write,
    compute_pressure,
    display_capture,
    geolocation,
    gyroscope,
    idle_detection,
    keyboard_lock,
    local_fonts,
    magnetometer,
    microphone,
    midi,
    nfc,
    notifications,
    persistent_storage,
    pointer_lock,
    push,
    screen_wake_lock,
    speaker_selection,
    storage_access,
    top_level_storage_access,
    window_management,
    other,
};

/// A permission descriptor; fields a name does not use are ignored.
pub const PermissionDescriptor = extern struct {
    name: PermissionName,
    /// `other`: the descriptor's name as given.
    other_name: Str = .{},
    /// push: userVisibleOnly.
    user_visible_only: bool = false,
    /// midi: sysex.
    sysex: bool = false,
    /// camera: panTiltZoom.
    pan_tilt_zoom: bool = false,
    /// clipboard-read/-write: allowWithoutSanitization.
    allow_without_sanitization: bool = false,
};

pub const PermissionState = enum(u8) { granted, denied, prompt };

/// Whether the OS governs a descriptor and, if so, its state.
pub const PlatformPermission = extern struct {
    governed: bool,
    state: PermissionState,
};

/// One decision per descriptor asked, in order. BORROWED for `deliver`.
pub const PermissionDecisions = extern struct {
    ptr: [*]const PermissionState,
    len: usize,
};

/// Synchronous. The OS's state for an OS-governed descriptor; the platform's
/// default state otherwise (Permissions 5.1 step 8).
pub inline fn platformPermissionState(browser: *BrowserPlatform, requester: *const Requester, descriptor: *const PermissionDescriptor) PlatformPermission {
    comptime gate(.os_permissions, "platformPermissionState");
    return impl.platformPermissionState(browser, requester, descriptor);
}

/// Permissions 5.2 step 3: the OS access request for a governed descriptor;
/// the platform's policy for an ungoverned one in the prompt state.
pub inline fn requestPermission(browser: *BrowserPlatform, requester: *const Requester, descriptors: []const PermissionDescriptor, reply: Reply(PermissionDecisions)) void {
    comptime gate(.os_permissions, "requestPermission");
    return impl.requestPermission(browser, requester, descriptors, reply);
}

/// A hint that a pending request's realm ended (take a prompt down, stop a
/// camera). The platform still completes the Reply. Any capability.
pub inline fn cancelRequest(browser: *BrowserPlatform, id: RequestId) void {
    return impl.cancelRequest(browser, id);
}

// ---- 6.10.2 Dialogs, printing, console and windows ----

pub const DialogKind = enum(u8) { alert, confirm, prompt, beforeunload };

pub const DialogRequest = extern struct {
    kind: DialogKind,
    message: Str = .{},
    /// prompt's default value.
    default_value: Str = .{},
};

/// The user's answer: `accepted` (OK / leave), and prompt's text.
pub const DialogResult = extern struct {
    accepted: bool,
    text: Str = .{},
};

/// HTML 8.9.1's simple dialogs, asked only when the WebDriver BiDi user
/// prompt handler is "none"; Crane pauses until the Reply (section 4).
pub inline fn runSimpleDialog(browser: *BrowserPlatform, requester: *const Requester, request: *const DialogRequest, reply: Reply(DialogResult)) void {
    comptime gate(.simple_dialogs, "runSimpleDialog");
    return impl.runSimpleDialog(browser, requester, request, reply);
}

/// HTML 8.9.2 printing steps.
pub inline fn printDocument(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(Unit)) void {
    comptime gate(.printing, "printDocument");
    return impl.printDocument(browser, requester, reply);
}

/// window.open's request (HTML 7.2.2.1, "the rules for choosing a navigable").
pub const TraversableRequest = extern struct {
    url: Str,
    features: Str = .{},
    noopener: bool = false,
};

pub const TraversableDecision = enum(u8) { allow, block };

pub const TraversableChangeKind = enum(u8) { created, closed, activated };

pub const TraversableChange = extern struct {
    kind: TraversableChangeKind,
    /// `created`: the opener's tab, 0 if none.
    opener: TabId = 0,
};

/// Popup blocking.
pub inline fn createTopLevelTraversable(browser: *BrowserPlatform, requester: *const Requester, request: *const TraversableRequest) TraversableDecision {
    comptime gate(.windows, "createTopLevelTraversable");
    return impl.createTopLevelTraversable(browser, requester, request);
}

pub inline fn traversableChanged(browser: *BrowserPlatform, tab: TabId, change: *const TraversableChange) void {
    comptime gate(.windows, "traversableChanged");
    return impl.traversableChanged(browser, tab, change);
}

/// outerWidth, screenX (CSSOM View).
pub inline fn windowRect(browser: *BrowserPlatform, tab: TabId) Rect {
    comptime gate(.windows, "windowRect");
    return impl.windowRect(browser, tab);
}

/// moveTo / resizeTo.
pub inline fn requestWindowRect(browser: *BrowserPlatform, tab: TabId, rect: Rect) void {
    comptime gate(.windows, "requestWindowRect");
    return impl.requestWindowRect(browser, tab, rect);
}

pub const ConsoleSourceKind = enum(u8) { tab, worker };

pub const ConsoleSource = extern struct {
    kind: ConsoleSourceKind,
    /// The tab, or the worker's id.
    id: u64,
};

pub const ConsoleLevel = enum(u8) { log, debug, info, warn, @"error" };

/// Console Standard 2.3 Printer. Required (kit default: stderr).
pub inline fn printConsoleMessage(browser: *BrowserPlatform, source: *const ConsoleSource, level: ConsoleLevel, text: Str) void {
    return impl.printConsoleMessage(browser, source, level, text);
}

// ---- 6.10.3 File pickers [file_picker] ----

pub const FilePickerMode = enum(u8) { open, open_multiple, save, directory };

pub const FilePickerOptions = extern struct {
    mode: FilePickerMode,
    /// MIME types and extensions, as the accept attribute lists them.
    accept: StrList = .{},
    /// The capture attribute; empty: none.
    capture: Str = .{},
    suggested_name: Str = .{},
};

pub const PickedFile = extern struct {
    token: FileToken,
    name: Str,
    mime_type: Str = .{},
    size: u64,
    last_modified: WallTime,
    /// A file of a chosen directory: its path from the directory, the
    /// directory's own name first ("photos/2026/a.jpg") - File's
    /// webkitRelativePath. Empty for a file chosen on its own.
    relative_path: Str = .{},
    /// Of a chosen directory (`userDirectory`): a directory in it that has
    /// nothing in it, which no file would tell of. It has no token.
    is_empty_directory: bool = false,
};

/// The files chosen; none: canceled. BORROWED for `deliver`.
pub const PickedFiles = extern struct {
    ptr: [*]const PickedFile,
    len: usize,
};

/// HTML 4.10.5.1.17's File Upload picker, showPicker(), File System Access.
pub inline fn showFilePicker(browser: *BrowserPlatform, requester: *const Requester, options: *const FilePickerOptions, reply: Reply(PickedFiles)) void {
    comptime gate(.file_picker, "showFilePicker");
    return impl.showFilePicker(browser, requester, options, reply);
}

/// Outcome of `readPickedFile`: File API distinguishes a file missing on disk
/// (`NotFoundError`) from one modified since its snapshot or unreadable
/// (`NotReadableError`).
pub const PickedFileReadStatus = enum(u8) { ok, not_found, not_readable };

/// One chunk from `readPickedFile`. `bytes` is BORROWED for `deliver` and empty
/// when `status != .ok` or at EOF.
pub const PickedFileRead = extern struct {
    status: PickedFileReadStatus = .ok,
    bytes: Bytes = .{},
};

/// How `readPickedFile` reads: `snapshot`, only while the file is the one
/// that was chosen - its size and modification time as they were (File API
/// 7.1: a file whose snapshot state changed is NotReadableError) - or
/// `unchecked`, as it now is, whatever its size and time (the uploads and
/// IndexedDB's store: the user's ruling blobsrc2-9, the browser majority). A
/// file that is gone is `.not_found` either way.
pub const PickedFileReadMode = enum(u8) { snapshot, unchecked };

/// A picked file's bytes; files stay where the OS keeps them.
pub inline fn readPickedFile(browser: *BrowserPlatform, file: FileToken, offset: u64, length: u32, mode: PickedFileReadMode, reply: Reply(PickedFileRead)) void {
    comptime gate(.file_picker, "readPickedFile");
    return impl.readPickedFile(browser, file, offset, length, mode, reply);
}

pub inline fn releasePickedFile(browser: *BrowserPlatform, file: FileToken) void {
    comptime gate(.file_picker, "releasePickedFile");
    return impl.releasePickedFile(browser, file);
}

/// A file the HOST chose by its path, with no picker: a remote end's
/// DOM.setFileInputFiles (Blink's FileInputType::SetFilesFromPaths), an
/// automation's "set input files". Answers the PickedFile a picker would -
/// its token read by `readPickedFile` and let go by `releasePickedFile`, and
/// let go at the Browser's end when Crane never does. Dropped when `path`
/// (BORROWED for the call) names no regular file the platform can read.
pub inline fn userFile(browser: *BrowserPlatform, path: Str, reply: Reply(PickedFile)) void {
    comptime gate(.file_picker, "userFile");
    return impl.userFile(browser, path, reply);
}

/// The files of a directory the HOST chose by its path (a remote end's
/// DOM.setFileInputFiles on an input with webkitdirectory: Blink's
/// FileInputType::SetFilesFromDirectory): every regular file under it, at
/// any depth, each with its own token and its `relative_path`, and every
/// directory that is empty (`PickedFile.is_empty_directory`; File and Directory
/// Entries API: a page goes through a directory that is dropped). Dropped when
/// `path` (BORROWED for the call) names no directory the platform can list.
pub inline fn userDirectory(browser: *BrowserPlatform, path: Str, reply: Reply(PickedFiles)) void {
    comptime gate(.file_picker, "userDirectory");
    return impl.userDirectory(browser, path, reply);
}

// ---- 6.10.4 Screen and system state (required; defaults allowed) ----

pub const OrientationType = enum(u8) { portrait_primary, portrait_secondary, landscape_primary, landscape_secondary };

/// CSSOM View 2.3 and 4.3; Screen Orientation.
pub const ScreenInfo = extern struct {
    width: i32,
    height: i32,
    avail_width: i32,
    avail_height: i32,
    color_depth: u32,
    pixel_depth: u32,
    device_pixel_ratio: f64,
    orientation: OrientationType,
    orientation_angle: u16,
};

pub const ColorScheme = enum(u8) { light, dark };
pub const ReducedMotion = enum(u8) { no_preference, reduce };
pub const Contrast = enum(u8) { no_preference, more, less, custom };
pub const ReducedTransparency = enum(u8) { no_preference, reduce };

/// Media Queries 5's user preferences (section 12): prefers-color-scheme,
/// -reduced-motion, -contrast, -reduced-transparency and forced-colors.
pub const UserPreferences = extern struct {
    color_scheme: ColorScheme = .light,
    reduced_motion: ReducedMotion = .no_preference,
    contrast: Contrast = .no_preference,
    forced_colors: bool = false,
    /// Section 12.2. Chrome ships it alone (wpt.fyi css/mediaqueries/
    /// prefers-reduced-transparency.html Chrome 17/17, Firefox and Safari
    /// 13/17, 2026-11-28; Gecko's pref layout.css.prefers-reduced-transparency
    /// .enabled is false): no-preference, as headless Chrome answers.
    reduced_transparency: ReducedTransparency = .no_preference,
};

pub const Visibility = enum(u8) { visible, hidden };

/// The screens, BORROWED for `deliver` (Window Management).
pub const ScreenList = extern struct {
    ptr: [*]const ScreenInfo,
    len: usize,
};

/// The screen that a window stands on unless somebody has put it elsewhere, whichever Browser's: for who asks before there is one, or beside all of them (CDP's
/// Emulation.getScreenInfos; GitHub #2377). `screenInfo` is what it is to a Browser.
pub inline fn primaryScreen() ScreenInfo {
    return impl.primaryScreen();
}

/// The platform's current screen snapshot; changes arrive as events.
pub inline fn screenInfo(browser: *BrowserPlatform) ScreenInfo {
    return impl.screenInfo(browser);
}

/// HTML 8.10.1.3.
pub inline fn isOnline(browser: *BrowserPlatform) bool {
    return impl.isOnline(browser);
}

/// The Browser's user preferences: its BrowserOptions.preferences on the
/// built-in platforms (kit/browser_state), never the operating system's.
pub inline fn userPreferences(browser: *BrowserPlatform) UserPreferences {
    return impl.userPreferences(browser);
}

/// HTML's system visibility state.
pub inline fn systemVisibility(browser: *BrowserPlatform, tab: TabId) Visibility {
    return impl.systemVisibility(browser, tab);
}

/// The refresh interval, in nanoseconds, of the display `tab` is on: HTML's
/// rendering opportunities account for "hardware refresh rate constraints".
/// Crane's frame clock (src/browser/rendering.zig) puts a navigable's
/// rendering opportunities, and a dedicated worker's animation frames, on a
/// grid of this interval. Any thread. Default 60 Hz (16_666_667).
pub inline fn displayRefreshInterval(browser: *BrowserPlatform, tab: TabId) u64 {
    return impl.displayRefreshInterval(browser, tab);
}

pub inline fn screenDetails(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(ScreenList)) void {
    comptime gate(.screen_details, "screenDetails");
    return impl.screenDetails(browser, requester, reply);
}

// ---- 6.10.5 Media ----

pub const MediaSupport = enum(u8) { unsupported, maybe, probably };

/// What a decoder has learned. Written by `pushMediaData`.
pub const MediaMetadata = extern struct {
    duration: f64 = 0,
    width: u32 = 0,
    height: u32 = 0,
    /// How many tracks of each kind it has found in the resource, and never fewer than it said before (GitHub #223). A decoder that says a frame's size has a
    /// video track by that.
    audio_tracks: u32 = 0,
    video_tracks: u32 = 0,
};

pub const MediaResult = enum(u8) { need_more, unsupported, decode_error, metadata, current_data };

pub const VideoSize = extern struct {
    width: u32,
    height: u32,
};

/// HTML canPlayType.
pub inline fn mediaCanPlayType(browser: *BrowserPlatform, mime: Str) MediaSupport {
    comptime gate(.media_decoding, "mediaCanPlayType");
    return impl.mediaCanPlayType(browser, mime);
}

/// OWNED until `closeMediaDecoder`.
pub inline fn openMediaDecoder(browser: *BrowserPlatform, mime: Str) Error!*MediaDecoder {
    comptime gate(.media_decoding, "openMediaDecoder");
    return impl.openMediaDecoder(browser, mime);
}

/// Synchronous; on `metadata` / `current_data` it has written `metadata`.
/// `current_data` only once the decoder really has data at the current
/// playback position - a container header or metadata alone never gives it.
pub inline fn pushMediaData(decoder: *MediaDecoder, bytes: Bytes, end_of_stream: bool, metadata: *MediaMetadata) MediaResult {
    comptime gate(.media_decoding, "pushMediaData");
    return impl.pushMediaData(decoder, bytes, end_of_stream, metadata);
}

/// The video's intrinsic size at `seconds` (a resolution change mid-stream);
/// false if the decoder cannot say (no video, no frame there yet), and the
/// element keeps its last size.
pub inline fn mediaVideoSize(decoder: *MediaDecoder, seconds: f64, size: *VideoSize) bool {
    comptime gate(.media_decoding, "mediaVideoSize");
    return impl.mediaVideoSize(decoder, seconds, size);
}

pub inline fn closeMediaDecoder(decoder: *MediaDecoder) void {
    comptime gate(.media_decoding, "closeMediaDecoder");
    return impl.closeMediaDecoder(decoder);
}

// Image decoding [image_decoding] (decisions 19, 19a, 19c). Crane runs MIME
// Sniffing's rules for images and HTML's image steps above the protocol; the
// platform turns one complete resource's bytes into pixels.

/// The limits Crane sets on one decode (decision 19: decoded-size limits sit
/// on Crane's side of the protocol). An image whose header declares more is
/// refused before any pixel memory is allocated.
pub const ImageLimits = extern struct {
    /// The largest width, and the largest height.
    max_dimension: u32,
    /// The largest width * height.
    max_pixels: u64,
    /// Which colours the caller can take: a picture says which its numbers are
    /// (an ICC profile, a PNG's cICP), and they are converted (GitHub #2011).
    colors: Colors = .srgb,
    /// How long an animated picture has been played, in ms: it is as it is then. 0, its first frame, is the "default image" that HTML has a canvas and everybody else read.
    time: u64 = 0,
    /// Whether the picture stands as its Exif data say that it is to be turned (CSS Images 3 5.1 `from-image`), and not as its rows are in the file.
    is_turned: bool = true,

    pub const Colors = enum(u8) {
        /// The nearest that sRGB has.
        srgb = 0,
        /// Display P3's, of a picture that has some that sRGB has no numbers for;
        /// `DecodedImage.space` says so.
        srgb_or_p3 = 1,
        /// None: the numbers as the file has them, whatever it says they are
        /// (HTML 8.11.2, colorSpaceConversion "none").
        as_in_file = 2,
    };
};

/// The colour space of a picture's numbers (CSS Color 4 10.2, 10.3).
pub const ImageSpace = enum(u8) { srgb = 0, display_p3 = 1 };

/// How a decode ended. HTML breaks an image only when "the image dimensions
/// cannot be obtained"; once a decoder knows them, data that ends early or
/// goes bad leaves an image - the pixels decoded before that point, the rest
/// transparent black - and not an error, as every browser treats it (Blink
/// keeps a partially decoded frame, Gecko's Decoder::CompleteDecode finishes
/// the frame the data left, ImageIO returns the rows it reached; lane
/// imgpart, 2026-10-12). Where a format's dimensions become known is the
/// decoder's to say, as the browsers place it.
pub const ImageDecodeStatus = enum(u8) {
    /// Every pixel decoded, without error: the media data decodes "without
    /// errors" (HTML's fully decodable).
    complete = 0,
    /// The data ended before the image did.
    truncated = 1,
    /// The data was invalid after the dimensions were known: a decoding
    /// error stopped the decode, or the image data the datastream holds is
    /// short or ill-formed.
    corrupt = 2,
};

/// One decoded image: `width` x `height` pixels, rows top to bottom, each
/// pixel R, G, B, A as 8-bit samples with straight (not premultiplied)
/// alpha, in `space`. What the file says of its colours has been looked at: a
/// profile of three primaries and a curve for each, or H.273's numbers; whatever
/// else one says counts as sRGB (GitHub #2011). Of an animated image, its default
/// image (the first frame). `pixels` (width * height * 4 bytes)
/// is OWNED, allocated with the allocator `decodeImage` was given.
pub const DecodedImage = extern struct {
    width: u32,
    height: u32,
    pixels: Bytes,
    /// Complete, or how a partial decode ended (ImageDecodeStatus): then
    /// the pixels it did not reach are transparent black.
    status: ImageDecodeStatus,
    /// A partial decode that reached no pixel data at all: every pixel is
    /// transparent black. False for a complete decode, and whenever a
    /// platform cannot tell.
    empty: bool,
    /// What its numbers are, of those that `ImageLimits.colors` lets it have.
    space: ImageSpace = .srgb,
    /// They are others than the file's: who wants those asks for `.as_in_file`.
    converted: bool = false,

    /// Memory for `len` bytes of pixels, with nothing written to it: a
    /// photograph's is megabytes, which `Allocator.alloc` and `free` each fill
    /// once in a build that checks. A decoder clears what it does not reach.
    pub fn allocPixels(allocator: std.mem.Allocator, len: usize) error{OutOfMemory}![]u8 {
        if (len == 0) return &.{};
        return (allocator.rawAlloc(len, .of(u8), @returnAddress()) orelse return error.OutOfMemory)[0..len];
    }

    /// `pixels`, a decode's or `allocPixels`' own, back to their allocator.
    pub fn freePixels(allocator: std.mem.Allocator, pixels: []u8) void {
        if (pixels.len != 0) allocator.rawFree(pixels, .of(u8), @returnAddress());
    }

    /// The image's pixels, back to the allocator that it was decoded with.
    pub fn free(self: DecodedImage, allocator: std.mem.Allocator) void {
        freePixels(allocator, @constCast(self.pixels.slice()));
    }
};

/// Why a decode failed. Every one leaves HTML's image "broken".
pub const ImageError = error{
    OutOfMemory,
    /// The `image_decoding` capability is unsupported.
    NotSupported,
    /// The platform decodes images, but not of this MIME type.
    UnsupportedFormat,
    /// Not a valid image of the type, as far as its dimensions: HTML's
    /// "corrupted in some fatal way such that the image dimensions cannot be
    /// obtained". Damage after them is a partial DecodedImage instead.
    Corrupt,
    /// The image's declared size exceeds the limits.
    TooLarge,
};

/// Whether this platform can decode a parsed, lowercase image MIME essence.
/// No allocation, I/O, state or cache; synchronous and callable on any thread.
/// HTML uses this before fetching a picture source. Guard image_decoding first.
pub inline fn imageMimeTypeSupported(essence: Str) bool {
    comptime gate(.image_decoding, "imageMimeTypeSupported");
    return impl.imageMimeTypeSupported(essence);
}

/// Decode one complete image resource. `mime` is the image's type as Crane
/// determined it (MIME Sniffing's rules for images, above the protocol): the
/// platform decodes by it and does not sniff; a type it does not decode is
/// `UnsupportedFormat`. `bytes` is BORROWED - all of the resource the fetch
/// delivered, which may end early: an image whose dimensions it holds is
/// returned, its `status` saying whether the rest decoded. Stateless,
/// synchronous, any thread - HTML decodes "in parallel", so Crane may call it
/// off the agent's thread.
pub inline fn decodeImage(allocator: std.mem.Allocator, mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!DecodedImage {
    comptime gate(.image_decoding, "decodeImage");
    return impl.decodeImage(allocator, mime, bytes, limits);
}

/// What an image's header says (`decodeImageMetadata`): its width and
/// height as `decodeImage` would give them - after EXIF orientation, of an
/// animated image its default image's canvas.
pub const ImageMetadata = extern struct {
    width: u32,
    height: u32,
    /// The file gives no size of its own - an SVG with neither a `width` nor a `height` (GitHub #1277) - and the two are the default ones,
    /// 300 by 150 CSS pixels held to `ratio`. A layout makes such a picture as wide as its place (CSS 2 10.3.2), and no density divides it.
    sizeless: bool = false,
    /// ... and the ratio of width and height that it has all the same, its `viewBox`'s; 0 with none, and for every other picture but an SVG that `lacks` one of the two, or has one that is 0.
    ratio: f64 = 0,
    /// The one of the two that an SVG says nothing of, where it says the other: that here is the default one, or by `ratio`, and in a layout as large as the place of the picture asks for.
    lacks: Lacks = .nothing,
    /// The file may have several frames, one after the other: `ImageLimits.time` says which. (Its header says so, and no more is read.)
    moves: bool = false,
    /// It is turned by a quarter for its Exif data, so that its width and its height are those of the file the other way round; and whether it is turned at all, or seen as in a mirror.
    is_sideways: bool = false,
    is_turned: bool = false,
    /// How large it is meant to be seen, in CSS pixels, where its Exif data says so by a resolution (HTML 4.8.4.3.12, "preferred density-corrected dimensions"): of the picture as it is given here,
    /// turned or not. 0 and 0 where it does not, which is as large as its pixels.
    seen_width: u32 = 0,
    seen_height: u32 = 0,

    pub const Lacks = enum(u8) { nothing, width, height };
};

/// The header of one image resource, without its pixels: what HTML's image
/// steps need when the fetch ends ("the user agent is able to determine
/// image request's image's width and height", or that "the image dimensions
/// cannot be obtained"), with the pixels decoded later by `decodeImage`
/// only when something draws them or img.decode() asks. Gecko's metadata
/// decode (image/RasterImage.cpp, RasterImage::DecodeMetadata, which the
/// load event waits for) and Blink's metadata decoder
/// (DeferredImageDecoder::SetDataInternal, which feeds only
/// metadata_decoder_ and checks IsSizeAvailable) [ruling imgdecode1-1].
/// The contract that makes the two interchangeable: it fails exactly when
/// `decodeImage` on the same arguments would fail - with the same error,
/// OutOfMemory aside - and otherwise its width and height are `decodeImage`'s. Header
/// only: no pixel memory is allocated. `bytes` is BORROWED. Stateless,
/// synchronous, any thread. Guard image_decoding first.
pub inline fn decodeImageMetadata(mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!ImageMetadata {
    comptime gate(.image_decoding, "decodeImageMetadata");
    return impl.decodeImageMetadata(mime, bytes, limits);
}

// Image encoding [image_encoding] (the integrator, 2026-11-12, lane quick1;
// the shape of image_decoding). Crane runs HTML 4.12.5.5 "a serialization of
// the bitmap as a file" above the protocol - the type, lowercased and checked
// here, its fallback to PNG, the conversion to straight alpha - and the
// platform turns one bitmap's pixels into one file of that type.

/// The pixels to encode: `width` x `height`, rows top to bottom, each pixel
/// R, G, B, A as 8-bit samples with straight (not premultiplied) alpha, in
/// `space` - a 2D context's bitmap, as Crane unpremultiplied it. (Display P3 in a
/// PNG alone, which says so: the others are given sRGB.) `pixels`
/// (width * height * 4 bytes) is BORROWED for the call. A picture that is made
/// as it goes has `rows` instead, and no `pixels`.
pub const EncodeSource = extern struct {
    width: u32,
    height: u32,
    pixels: Bytes = .empty,
    rows: ?*const RowSource = null,
    space: ImageSpace = .srgb,
};

/// The rows of a bitmap that is never there whole: a page's picture may be as
/// long as the page is.
pub const RowSource = extern struct {
    context: *anyopaque,
    /// Rows from `y` on, as many as there are for now and one at least, each of
    /// width * 4 bytes as those of `EncodeSource.pixels`: BORROWED until the
    /// next are asked for. They are asked for in order, on the thread and in the
    /// call that encodes. Empty: there was no memory for them (OutOfMemory).
    rowsFrom: *const fn (context: *anyopaque, y: u32) callconv(.c) Bytes,
    /// Every pixel is known to be opaque.
    is_opaque: bool = false,
};

/// Why an encode failed. Every one makes HTML's serialization null.
pub const ImageEncodeError = error{
    OutOfMemory,
    /// The `image_encoding` capability is unsupported.
    NotSupported,
    /// The platform encodes images, but not of this MIME type - or the
    /// source's pixels are not width * height * 4 bytes.
    UnsupportedFormat,
    /// The format cannot hold an image of these dimensions (PNG: either
    /// above 2^31 - 1, or zero), refused before anything is allocated.
    TooLarge,
};

/// Whether this platform can encode a lowercase image MIME essence: what
/// HTML 4.12.5.5 asks before falling back to PNG ("If the user agent does
/// not support the requested type, then it must create the file using the
/// PNG format"). No allocation, I/O, state or cache; synchronous and callable
/// on any thread. Guard image_encoding first.
pub inline fn imageEncodingMimeTypeSupported(essence: Str) bool {
    comptime gate(.image_encoding, "imageEncodingMimeTypeSupported");
    return impl.imageEncodingMimeTypeSupported(essence);
}

/// Encode `source` as one file of the type `mime` - an essence for which
/// `imageEncodingMimeTypeSupported` is true; any other is `UnsupportedFormat`.
/// `quality` is HTML's quality level, 0.0 to 1.0, for a format that has one;
/// a negative value asks for the platform's default (HTML: "the user agent
/// must use its default quality value"). The file is OWNED, allocated with
/// `allocator`. A format that records resolution or a colour space records
/// 96 dpi and sRGB (HTML 4.12.5.5). Stateless, synchronous, any thread - HTML
/// serializes "in parallel", so Crane may call it off the agent's thread.
pub inline fn encodeImage(allocator: std.mem.Allocator, mime: Str, source: EncodeSource, quality: f64) ImageEncodeError!Bytes {
    comptime gate(.image_encoding, "encodeImage");
    return impl.encodeImage(allocator, mime, source, quality);
}

// Font decoding [font_decoding] (decision 20). Crane runs CSS's font steps
// above the protocol - the @font-face src list, CSS Font Loading, font
// matching, the first available font; the platform turns font data into a
// face's description and metrics, and says which faces it has. Nothing here
// renders: the metrics are the ones CSS reads without layout (the ex, cap, ch
// and ic units and font-size-adjust's ex-height, cap-height, ch-width,
// ic-width and ic-height), plus the ascent, descent and line gap.
//
// Every platform sanitizes web font data before its font engine sees it, as
// Blink and Gecko run the OpenType Sanitizer first (Blink's DecodeWebFont,
// Gecko's gfxUserFontEntry::SanitizeOpenTypeData) and WebKit runs CoreText's
// parser or its memory-safe one: the built-in platforms share kit/sfnt, so
// which fonts load does not depend on the platform.
//
// A consumer, for example the cascade's first-available-font resolver:
//
//     if (platform.capabilities.font_decoding != .unsupported) {
//         var face = platform.decodeFont(allocator, .from(bytes), .from(fragment), limits) catch |err| {
//             // CSS Font Loading 2.2 step 5.2: the load fails.
//             return err;
//         };
//         defer face.deinit(allocator);
//         // CSS Values 4 ex: "a value of 0.5em must be assumed" without one.
//         const ex = face.metrics.x_height.ratio(face.metrics.units_per_em) orelse 0.5;
//     } else {
//         // No font loads; every font-relative unit takes CSS's fallback.
//     }
//
// The cascade's font_size_adjust.MetricResolver (rows 117/118) reads the
// first available font's ratio as `metric.ratio(units_per_em)` - null when
// the font lacks it, and then the metric's CSS fallback: ex-height
// `x_height` else 0.5; cap-height `cap_height` else ascent / units_per_em;
// ch-width `zero_advance` (`zero_vertical_advance` typeset upright) else 0.5
// (1 upright); ic-width `ideographic_advance` else 1; ic-height
// `ideographic_vertical_advance` else 1. The computed font picks the face:
// an @font-face face's decodeFont result, else installedFontFace for a
// family name, else genericFontFace for a generic; a null from those is a
// font known to be missing (the resolver's null, so the next family is
// tried). Its style (with its oblique angle), weight and width are the
// FontRequest's; its size is not needed, the ratios being size-independent.

/// The limits Crane sets on one web font (decision 20, decision 19's rule:
/// the limits sit on Crane's side of the protocol). Larger data is `TooLarge`
/// before anything is decompressed. Blink uses 128 MiB for both
/// (web_font_decoder.cc kMaxDecompressedSize); Gecko's sanitizer output stops
/// at 256 MiB (gfxOTSUtils.h); OTS refuses a file over 1 GiB, a decompressed
/// sum over 300 MiB and a table over 150 MiB.
pub const FontLimits = extern struct {
    /// The resource as fetched.
    max_bytes: u64,
    /// The sfnt a WOFF or WOFF2 resource decompresses to.
    max_sfnt_bytes: u64,
    /// What else its letters are read with (`DecodedFont.letters`): the features that a style asks for (CSS Fonts 4 7.2), the last one of a name. BORROWED.
    features: ?[*]const FontFeature = null,
    feature_count: u32 = 0,
};

/// A feature of a font: its four letters, big-endian, and 0 for off, 1 for on, or which of several forms it is to have.
///
/// And one that is none, `of_language`: its value is the tag of the language whose rules the text has, where the font has some of its own for that (`FontLetters.languages`).
pub const FontFeature = extern struct {
    tag: u32,
    value: u32,

    /// (No feature has such a name: that is of letters.)
    pub const of_language: u32 = 0;
    /// (Nor this one:) its text stands on lines that go down, where a feature that moves a letter along its line ("halt", "palt") does nothing, and its like for such lines does ("vhal", "vpal").
    pub const of_line_down: u32 = 1;

    /// Whether `features` are those of a text on lines that go down.
    pub fn goDown(features: []const FontFeature) bool {
        for (features) |feature| if (feature.tag == of_line_down) return true;
        return false;
    }

    /// The language that `features` say; 0: what the font does for any.
    pub fn languageIn(features: []const FontFeature) u32 {
        for (features) |feature| if (feature.tag == of_language) return feature.value;
        return 0;
    }
};

/// A face's slope, as the font reports it (OS/2 fsSelection ITALIC and
/// OBLIQUE): CSS Fonts 4 2.4's font-style.
pub const FontStyle = enum(u8) { normal = 0, italic = 1, oblique = 2 };

/// A metric a font may lack, in font units. Absent means the font has no
/// such table or glyph, and the caller applies CSS's fallback; a platform
/// never reports a guessed value as present.
pub const FontUnits = extern struct {
    value: f32 = 0,
    present: bool = false,

    pub fn of(value: f32) FontUnits {
        return .{ .value = value, .present = true };
    }

    /// The metric as a fraction of the em, null when absent - what the
    /// font-relative units and font-size-adjust multiply by the font size.
    pub fn ratio(self: FontUnits, units_per_em: u16) ?f32 {
        if (!self.present or units_per_em == 0) return null;
        return self.value / @as(f32, @floatFromInt(units_per_em));
    }
};

/// One face's metrics, in font units (`units_per_em` to the em). Each
/// optional metric names the CSS fallback its absence takes.
pub const FontMetrics = extern struct {
    units_per_em: u16,
    /// Above the baseline, positive.
    ascent: f32,
    /// Below the baseline, positive.
    descent: f32,
    line_gap: f32,
    /// The x-height: the ex unit and font-size-adjust's ex-height. Absent:
    /// 0.5em (CSS Values 4 ex).
    x_height: FontUnits,
    /// The cap-height: the cap and rcap units and cap-height. Absent: the
    /// font's ascent (CSS Values 4 cap).
    cap_height: FontUnits,
    /// The horizontal advance of U+0030 ZERO: the ch unit and ch-width.
    /// Absent: 0.5em (CSS Values 4 ch).
    zero_advance: FontUnits,
    /// The vertical advance of U+0030, from vhea/vmtx: the ch unit when the
    /// glyph is typeset upright. Absent: 1em (CSS Values 4 ch: "0.5em wide
    /// by 1em tall").
    zero_vertical_advance: FontUnits,
    /// The horizontal advance of U+6C34 (水): the ic unit and ic-width.
    /// Absent: 1em (CSS Values 4 ic).
    ideographic_advance: FontUnits,
    /// The vertical advance of U+6C34, from vhea/vmtx: ic-height, and the
    /// ic unit typeset upright. Absent: 1em.
    ideographic_vertical_advance: FontUnits,
    /// Where the hanging baseline and the ideographic-under one are over the
    /// alphabetic one, from BASE. Absent: 0.6em and the font's descent (CSS
    /// Inline 3 A.2).
    hanging_baseline: FontUnits = .{},
    ideographic_baseline: FontUnits = .{},
    /// The ideographic-over one, which is an em over that where the font has the one alone, and that of mathematics.
    ideographic_over_baseline: FontUnits = .{},
    /// How far the ink of its ideographs goes, over the alphabetic baseline both.
    ideographic_ink_over: FontUnits = .{},
    ideographic_ink_under: FontUnits = .{},
    mathematical_baseline: FontUnits = .{},
    /// The alphabetic one itself, over where the letters stand that they are all counted from. Absent: there.
    alphabetic_baseline: FontUnits = .{},
    /// It has letters in colours of their own (`CBDT`, `sbix`, `COLR`): pictures, as those of emoji are.
    has_colours: bool = false,
    /// How large the scripts of a formula in it are, and the scripts of those: its MATH table's percentages, and where it says none those that
    /// MathML Core 5.1 has.
    script_scale: f32 = 0.71,
    script_script_scale: f32 = 0.5041,
};

/// One face: what it says it is and its metrics. The four names are the
/// font's own (the name table's US English record, CSS Fonts 4 4.3.3.1,
/// else its first): `family` name ID 16 or 1, `style_name` 17 or 2,
/// `full_name` 4, `postscript_name` 6, each empty when the font has none.
/// They borrow from `strings`, which is OWNED - one allocation, freed by
/// `deinit` with the allocator the operation was given.
pub const DecodedFont = extern struct {
    family: Str,
    style_name: Str,
    full_name: Str,
    postscript_name: Str,
    /// OS/2 usWeightClass, clamped to 1-1000: CSS Fonts 4 2.2's font-weight.
    weight: u16,
    style: FontStyle,
    /// Percent, from OS/2 usWidthClass by CSS Fonts 4 2.3's font-width
    /// table (1 ultra-condensed 50% ... 9 ultra-expanded 200%).
    stretch: f32,
    metrics: FontMetrics,
    /// `decodeFont` was given a PostScript name and this face has it. False
    /// when no name was given, or none matched and the first face was used.
    matched_name: bool = false,
    strings: Bytes,
    /// What a text in this face is measured with, OWNED: `takeLetters` hands it
    /// on. Null where the platform does not read it, and from the operations
    /// that say what face there is (`installedFontFace`, `genericFontFace`).
    letters: ?*FontLetters = null,

    pub fn deinit(self: *DecodedFont, allocator: std.mem.Allocator) void {
        allocator.free(self.strings.slice());
        if (self.letters) |letters| letters.deinit();
        self.* = undefined;
    }

    /// The letters, which the caller owns from here on (`FontLetters.deinit`).
    pub fn takeLetters(self: *DecodedFont) ?*FontLetters {
        defer self.letters = null;
        return self.letters;
    }
};

/// What a text is measured with that is set in a font of a page's own: how far
/// each character takes the line on, and what the face has between two of them.
/// Made with the face, from a file that is a stranger's, so whatever it says is
/// within bounds. A font that has a range of weights, widths or sizes has other
/// advances at each: `at` gives those of one place.
///
/// OWNED by whoever asked for the face. One agent uses it at a time.
pub const FontLetters = struct {
    context: *anyopaque,
    functions: *const Functions,
    /// It is a variable font: its advances go by where a style puts its axes.
    has_axes: bool = false,
    /// It has an axis of the optical size (`opsz`): its advances go by the font
    /// size too.
    has_sizes: bool = false,
    /// It has letters of its own for each of the features of small capitals that were asked for (`smcp`, `c2sc`, `pcap`, `c2pc`, `unic`).
    has_small_capitals: bool = false,
    /// The languages that it has rules of their own for, by their tags (OpenType 1.9.1, "Language system tags"), whatever script these are of.
    languages: []const u32 = &.{},

    pub const Functions = struct {
        at: *const fn (context: *anyopaque, axes: FontAxes) error{OutOfMemory}!*const FontAdvances,
        deinit: *const fn (context: *anyopaque) void,
    };

    /// The advances where the font's axes stand at `axes`; each is kept within the
    /// axis it has, and a font without axes has one answer. BORROWED until `deinit`.
    pub fn at(self: *FontLetters, axes: FontAxes) error{OutOfMemory}!*const FontAdvances {
        return self.functions.at(self.context, axes);
    }

    pub fn deinit(self: *FontLetters) void {
        self.functions.deinit(self.context);
    }
};

/// Where a style puts the axes of a variable font (CSS Fonts 4 7.2: `wght`,
/// `wdth`, `slnt`, `ital`, `opsz`; then what font-variation-settings says).
pub const FontAxes = struct {
    weight: f32 = 400,
    /// Percent.
    width: f32 = 100,
    /// Of an oblique style, in degrees to the right.
    slant: f32 = 0,
    italic: bool = false,
    /// The font size in px, which is the optical size; null: the font's own
    /// (`font-optical-sizing: none`).
    size: ?f32 = 16,
    /// BORROWED. The last one of a name counts.
    settings: []const Setting = &.{},

    /// `tag`: the axis' four letters, big-endian.
    pub const Setting = struct { tag: u32, value: f32 };
};

/// What a face shows for several letters at once where nobody says otherwise
/// (`GSUB`, the features `rlig`, `liga` and `clig`): "fi" as one glyph, and in a font
/// of symbols "arrow_forward". All in 1/2048 em.
pub const FontLigatures = struct {
    /// Those of two letters, in the order of the letters.
    pairs: []const Pair = &.{},
    /// Those of three and more, of ASCII, in a font that has them for names: the names of
    /// the words (`nameOf`) in their order, and how wide the glyph of each is.
    words: []const u64 = &.{},
    advances: []const u16 = &.{},
    /// The words are there whatever a style says of ligatures (`rlig`).
    are_required: bool = false,

    /// No word is longer. ("signal_cellular_connected_no_internet_4_bar" has 43 letters.)
    pub const most_letters = 64;

    /// `letters`: the first one in the upper half. `units`: how much wider the one
    /// glyph is than the two letters by themselves.
    pub const Pair = struct { letters: u32, units: i16 };

    /// The pairs that begin with `first`.
    pub fn pairsOf(self: *const FontLigatures, first: u21) []const Pair {
        if (first > 0xFFFF) return &.{};
        const letters = @as(u32, @intCast(first)) << 16;
        const start = self.placeOf(letters);
        var end = start;
        while (end < self.pairs.len and self.pairs[end].letters >> 16 == first) end += 1;
        return self.pairs[start..end];
    }

    /// What the glyph for `first` and `second` adds to their two advances; null where
    /// there is none.
    pub fn between(self: *const FontLigatures, first: u21, second: u21) ?i16 {
        if (first > 0xFFFF or second > 0xFFFF) return null;
        const letters = @as(u32, @intCast(first)) << 16 | @as(u32, @intCast(second));
        const at = self.placeOf(letters);
        return if (at < self.pairs.len and self.pairs[at].letters == letters) self.pairs[at].units else null;
    }

    /// Where the pair `letters` is, or would be.
    fn placeOf(self: *const FontLigatures, letters: u32) usize {
        var low: usize = 0;
        var high = self.pairs.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.pairs[middle].letters < letters) low = middle + 1 else high = middle;
        }
        return low;
    }

    /// How wide the glyph is that the face has for all of `word`.
    pub fn ofWord(self: *const FontLigatures, word: []const u8) ?u16 {
        const wanted = nameOf(word);
        var low: usize = 0;
        var high = self.words.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.words[middle] == wanted) return self.advances[middle];
            if (self.words[middle] < wanted) low = middle + 1 else high = middle;
        }
        return null;
    }

    pub fn nameOf(word: []const u8) u64 {
        return std.hash.Wyhash.hash(0, word);
    }
};

/// The advances of a face, all in 1/2048 em. (What its lines are measured with is
/// the face's: `DecodedFont.metrics`.)
pub const FontAdvances = struct {
    /// What a text field counts as one character, and how wide a box around every glyph
    /// is, with their fractions, for a field counts many of them (OS/2 xAvgCharWidth;
    /// head xMax less xMin). The first may be that of the font's ideographs, which says
    /// nothing of the other letters: where it is over 1.7 zeros it is a zero's advance
    /// here, and nothing is known of the second (Blink's
    /// LayoutTextControl::HasValidAvgCharWidth).
    average: f32 = 0,
    widest: ?f32 = null,
    /// By a character's upper bits the page that has it, from 1 on; 0 for none.
    tops: []const u16 = &.{},
    pages: []const [256]u16 = &.{},
    pairs: FontPairs = .{},
    ligatures: FontLigatures = .{},
    joins: FontJoins = .{},
    /// Of a face that has rules for the letters of a script of India, or of one whose letters are joined.
    syllables: ?FontSyllables = null,
    /// A style asks for fractions, and the face has some: a run of digits and strokes is asked of `syllables` too, character by character (src/picture/glyphs/fractions.zig).
    has_fractions: bool = false,
    /// The marks of Chinese and Japanese that the face can take the empty half of, by their characters, along a line and down one (src/picture/glyphs/halves.zig).
    halves: []const FontHalf = &.{},
    halves_down: []const FontHalf = &.{},
    /// Whether the face's ‘ and “ for the text's language are an em wide, as an ideograph is, before a feature takes the empty half of them away.
    wide_quotes: [2]bool = @splat(false),
    /// Of a text on lines that go down whose style asks for a feature that moves letters there ("vhal", "vpal"): by their characters how much less than an em each takes where it stands upright.
    stands: []const FontHalf = &.{},

    /// In a page: the face does not have the character.
    pub const absent: u16 = 0xFFFF;

    /// The advance of `character`; null where the face does not have it.
    pub fn of(self: *const FontAdvances, character: u21) ?u16 {
        const top = character >> 8;
        if (top >= self.tops.len or self.tops[top] == 0) return null;
        const units = self.pages[self.tops[top] - 1][character & 0xFF];
        return if (units == absent) null else units;
    }
};

/// A mark with an empty half without that: how far it is moved towards the end of its line then, and how much wider it is, both less than nothing or nothing, in 1/2048 em.
pub const FontHalf = struct {
    character: u16,
    moves: i16,
    narrows: i16,

    /// That of `character` among `all`.
    pub fn in(all: []const FontHalf, character: u21) ?*const FontHalf {
        var low: usize = 0;
        var high = all.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (all[middle].character == character) return &all[middle];
            if (all[middle].character < character) low = middle + 1 else high = middle;
        }
        return null;
    }
};

/// How wide the syllables of a script of India are in a face, whose letters become others beside one another (src/picture/glyphs/syllables.zig), and the letters of a word of Arabic or its kin (arabic.zig there).
pub const FontSyllables = struct {
    context: *anyopaque,
    /// How far each syllable of `characters`, a word of one script, takes the line on, in 1/2048 em, into `each`, which has room for as many as there are characters: how many they are; 0 where the face has no
    /// rules for that script. On the thread that the face's letters are asked on.
    widths: *const fn (context: *anyopaque, characters: []const u21, each: []i32) usize,
};

/// By how much the letters of Arabic, Syriac and N'Ko in a face are wider where they are joined to those beside them, in 1/2048 em (src/picture/glyphs/joining.zig `Widths`): of each from U+0600 to
/// U+08FF, or of none; and of a lam and an alef, which are one.
pub const FontJoins = struct {
    letters: []const [3]i16 = &.{},
    lam_alef: [5][2]i16 = @splat(@splat(0)),
};

/// The kerning of a face: what is added to the advance of a character where a
/// certain other one comes after it, in 1/2048 em.
pub const FontPairs = struct {
    /// The first character that is in no pair: ideographs, kana and the syllables of
    /// Korean, and what comes after them. (A text of them asks for none.)
    pub const end = 0x2E80;

    /// The characters that begin a pair, in the order of their code points, and
    /// the row of each: many have one, as "A" and "Á" do.
    firsts: []const u16 = &.{},
    rows: []const u16 = &.{},
    /// Where each row begins in `seconds` and `units`, and where the last ends.
    starts: []const u32 = &.{},
    /// In a row, the characters that end a pair, in the order of their code points.
    seconds: []const u16 = &.{},
    units: []const i16 = &.{},
    /// Of a variable font whose kerning goes by its axes too: which of `moved` is added
    /// to the units of each pair, by its place there and one more; 0 for none. All of the
    /// above is the font's, and `moved` is that of one place of its axes: empty where the
    /// font stands as it is drawn itself.
    moves: []const u16 = &.{},
    moved: []const i16 = &.{},

    /// The pairs that begin with one character.
    pub const Row = struct {
        seconds: []const u16 = &.{},
        units: []const i16 = &.{},
        moves: []const u16 = &.{},
        moved: []const i16 = &.{},

        /// Of the pair with `seconds[i]`.
        pub fn unitsAt(self: *const Row, i: usize) i16 {
            const units = self.units[i];
            if (self.moves.len == 0 or self.moves[i] == 0) return units;
            return units +| self.moved[self.moves[i] - 1];
        }
    };

    pub fn of(self: *const FontPairs, first: u21) Row {
        const row = self.rows[find(self.firsts, first) orelse return .{}];
        const from, const to = .{ self.starts[row], self.starts[row + 1] };
        return .{ .seconds = self.seconds[from..to], .units = self.units[from..to], .moves = if (self.moved.len == 0) &.{} else self.moves[from..to], .moved = self.moved };
    }

    pub fn between(self: *const FontPairs, first: u21, second: u21) i16 {
        const its = self.of(first);
        return its.unitsAt(find(its.seconds, second) orelse return 0);
    }

    fn find(sorted: []const u16, character: u21) ?usize {
        var from: usize = 0;
        var to = sorted.len;
        while (from < to) {
            const middle = from + (to - from) / 2;
            if (sorted[middle] == character) return middle;
            if (sorted[middle] < character) from = middle + 1 else to = middle;
        }
        return null;
    }
};

/// Why a web font cannot be used. Every one fails the load.
pub const FontError = error{
    OutOfMemory,
    /// The `font_decoding` capability is unsupported.
    NotSupported,
    /// Not a font format the platform reads: anything but an sfnt
    /// (TrueType, OpenType, a collection), WOFF or WOFF2 - EOT, SVG fonts,
    /// Type 1, garbage.
    UnsupportedFormat,
    /// A supported format that fails validation or that the platform's font
    /// engine refuses, including data that ends early: a font is used whole
    /// or not at all.
    Corrupt,
    /// The data, or the sfnt it declares, exceeds the limits.
    TooLarge,
};

/// Decode one complete web font resource: validate it as the browsers'
/// sanitizers do, and describe the face it holds. `bytes` is BORROWED.
///
/// A collection (an sfnt collection, or a WOFF2 one) yields one face, chosen
/// by `postscript_name` - the URL fragment of the src that named it (CSS
/// Fonts 4 4.3.2), empty for none: the face whose PostScript name equals it
/// exactly, else the first face, with `matched_name` saying which happened.
/// That is WebKit's behaviour (FontCustomPlatformDataCoreText.cpp
/// extractFontCustomPlatformDataShared), decided mechanism by mechanism
/// (golden rule 2): selecting the matching face is the spec's, which Blink
/// (fragment ignored) and Gecko (collections rejected) split on; falling back
/// to face 0 when none matches is Blink's and WebKit's. A single font is its
/// own first face.
///
/// With it come the face's letters (`DecodedFont.letters`), so that a text in the
/// font can be measured before anybody has drawn a letter of it.
///
/// Stateless, synchronous, any thread. The result is OWNED (`deinit`).
pub inline fn decodeFont(allocator: std.mem.Allocator, bytes: Bytes, postscript_name: Str, limits: FontLimits) FontError!DecodedFont {
    comptime gate(.font_decoding, "decodeFont");
    return impl.decodeFont(allocator, bytes, postscript_name, limits);
}

/// The face that `decodeFont` gives of the same bytes, as an OpenType file of its own: what its letters are drawn from (`LayoutSource.fontFile`; GitHub #717). It has been through
/// the same checks. OWNED by the caller.
pub inline fn openTypeFont(allocator: std.mem.Allocator, bytes: Bytes, postscript_name: Str, limits: FontLimits) FontError!Bytes {
    comptime gate(.font_decoding, "openTypeFont");
    return impl.openTypeFont(allocator, bytes, postscript_name, limits);
}

/// CSS Fonts 4 2.1.5's generic font families.
pub const GenericFontFamily = enum(u8) {
    serif = 0,
    sans_serif = 1,
    monospace = 2,
    cursive = 3,
    fantasy = 4,
    system_ui = 5,
    emoji = 6,
    math = 7,
    fangsong = 8,
    ui_serif = 9,
    ui_sans_serif = 10,
    ui_monospace = 11,
    ui_rounded = 12,
};

/// The face a caller wants from a family: CSS Fonts 4 5.2's font style
/// matching is the platform's to apply within an installed family.
pub const FontRequest = extern struct {
    weight: u16 = 400,
    style: FontStyle = .normal,
    /// Degrees, positive a clockwise slant, as CSS's font-style: oblique
    /// <angle>. Meaningful only when `style` is `.oblique` (0 otherwise); a
    /// plain `oblique` carries 14, CSS's default. The built-in platforms
    /// match by style class and ignore it; a platform that matches a
    /// variable font's 'slnt' axis or several oblique faces reads it (5.2).
    oblique_angle: f32 = 0,
    /// Percent.
    stretch: f32 = 100,
    /// The content language (BCP 47), empty for none: a platform may choose
    /// its defaults per script, as browsers do.
    language: Str = .{},
};

/// The face the platform maps a generic family to (CSS Fonts 4 2.1.5), or
/// null when it maps none - as the ui-* families on "platforms without an
/// appropriate system font". The result is OWNED (`deinit`). Stateless,
/// synchronous, any thread.
pub inline fn genericFontFace(allocator: std.mem.Allocator, generic: GenericFontFamily, request: FontRequest) FontError!?DecodedFont {
    comptime gate(.font_decoding, "genericFontFace");
    return impl.genericFontFace(allocator, generic, request);
}

/// The face of an installed family a font-family list names (CSS Fonts 4
/// 5.1: family names match case-insensitively), the face within it nearest
/// `request`; null when no such family is installed. The result is OWNED
/// (`deinit`). Stateless, synchronous, any thread.
pub inline fn installedFontFace(allocator: std.mem.Allocator, family: Str, request: FontRequest) FontError!?DecodedFont {
    comptime gate(.font_decoding, "installedFontFace");
    return impl.installedFontFace(allocator, family, request);
}

/// The installed face an @font-face src's local() names (CSS Fonts 4
/// 4.3.3.1): the face whose full name (name ID 4) or PostScript name (6), in
/// its US English record, is `face_name`; null when none is. The result is OWNED
/// (`deinit`). Stateless, synchronous, any thread.
pub inline fn localFontFace(allocator: std.mem.Allocator, face_name: Str) FontError!?DecodedFont {
    comptime gate(.font_decoding, "localFontFace");
    return impl.localFontFace(allocator, face_name);
}

/// The file of the font that a rule's `local()` names (CSS Fonts 4 4.3.3.1), by its full name or by its PostScript name, in small letters or in capitals; null for none. It is among the fonts that
/// a `font-family` finds by the name of their family, which on the built-in platforms are Crane's own: a page is measured by those on every machine, and does not learn from this which fonts there
/// are on one (docs/deviations.md). OWNED by the caller. Stateless, synchronous, any thread.
pub inline fn localFontFile(allocator: std.mem.Allocator, face_name: Str) FontError!?Bytes {
    comptime gate(.font_decoding, "localFontFile");
    return impl.localFontFile(allocator, face_name);
}

/// CSS Fonts 4 2.7's system font keywords.
pub const SystemFontKeyword = enum(u8) {
    caption = 0,
    icon = 1,
    menu = 2,
    message_box = 3,
    small_caption = 4,
    status_bar = 5,
};

/// A system font keyword's values. CSS Fonts 4 2.7: a property the
/// platform has no preference for takes its initial value - an empty
/// `family` (initial: the user agent's default family) and a zero `size`
/// (use medium) say so; style, weight and stretch are normal, 400 and 100%
/// then. `family` borrows from `strings`, which is OWNED (`deinit`).
///
/// font_system.Resolver's SystemValues (rows 118/119) take these one for
/// one: families from `family` (`system-ui` when `system_ui`), style and
/// `oblique_angle`, absolute weight, width from `stretch`, size from
/// `size`. `systemFont` failing (NotSupported, the capability
/// compiled out) is the resolver's null: 2.7's fallback.
pub const SystemFont = extern struct {
    family: Str,
    /// `family` is the platform's system UI face, the one system-ui maps
    /// to: Crane may name it `system-ui` rather than a private name (such as
    /// darwin's ".AppleSystemUIFont").
    system_ui: bool,
    /// CSS px; 0 for no preference.
    size: f32,
    style: FontStyle,
    /// Degrees, positive a clockwise slant, when `style` is `.oblique` and
    /// the platform reports a real oblique system font; 0 otherwise.
    oblique_angle: f32 = 0,
    weight: u16,
    /// Percent.
    stretch: f32,
    strings: Bytes,

    pub fn deinit(self: *SystemFont, allocator: std.mem.Allocator) void {
        allocator.free(self.strings.slice());
        self.* = undefined;
    }
};

/// The values of a system font keyword (CSS Fonts 4 2.7) for `language`
/// (BCP 47, empty for none). The result is OWNED (`deinit`). Stateless,
/// synchronous, any thread.
pub inline fn systemFont(allocator: std.mem.Allocator, keyword: SystemFontKeyword, language: Str) FontError!SystemFont {
    comptime gate(.font_decoding, "systemFont");
    return impl.systemFont(allocator, keyword, language);
}

// ----------------------------------------------------------------------------
// The installed font fallback [font_fallback] (GitHub #2048)
// ----------------------------------------------------------------------------

/// A character that no other font has, and what its text is like.
pub const FallbackRequest = extern struct {
    character: u32,
    /// The language of the text (BCP 47), empty where nothing says it: an ideograph has another shape in each of China, Japan, Korea, Taiwan and Hong Kong. BORROWED for the call.
    language: Str = .empty,
    /// 1 to 1000.
    weight: u16 = 400,
    /// The letters around it have feet, as those of Times do.
    has_serifs: bool = false,
    /// ... and lean.
    leans: bool = false,
    /// ... and are all of one width: a font whose letters are so too goes before the others that have the character.
    is_fixed: bool = false,
    /// An emoji is wanted as a picture (UTS #51 1.4.1): only a font whose letters have colours has it (`CBDT`, `sbix`, `COLR`). Else such a font is taken after all others.
    in_colours: bool = false,
};

/// A font of the machine, as an OpenType file whose letters the renderer can draw: with outlines, or in colours.
pub const FallbackFont = extern struct {
    /// The file, mapped and not read. It stands for as long as the process runs.
    data: Bytes = .{},
    /// Which font of a collection.
    which: u32 = 0,
    /// The file's own, and of no other, as `FontFile.key`.
    key: u64 = 0,
    /// How far the character takes the line on, in em: the text is measured by this before anybody has drawn a letter of it.
    advance: f32 = 0,
    /// How high the font's lines are over the baseline and under it, and what is between two of them, in em: a line with the character is as high as these where nothing says how high.
    ascent: f32 = 0,
    descent: f32 = 0,
    line_gap: f32 = 0,
    /// What the font is, which may not be what was asked for.
    weight: u16 = 400,
    leans: bool = false,
};

/// CSS Fonts 4 5.2 step 7: "the user agent performs an installed font fallback procedure to find the best match for the character to be rendered". It is asked only for a character that neither the
/// page's own fonts nor the renderer's have: what a family is called by its measures (Arial, Times) is the renderer's, so that the widths of a page do not hang on the machine wherever it can draw
/// the page itself. False where the machine has no usable font of the character, and where `PlatformOptions.without_font_fallback` said so. The answer to one question is the same for as long as the
/// process runs. Synchronous, any thread. Guard font_fallback first.
pub inline fn fallbackFont(request: *const FallbackRequest, out: *FallbackFont) bool {
    comptime gate(.font_fallback, "fallbackFont");
    return impl.fallbackFont(request, out);
}

/// A Media Capabilities decoding configuration.
pub const MediaDecodingConfig = extern struct {
    content_type: Str,
    is_video: bool,
    width: u32 = 0,
    height: u32 = 0,
    bitrate: u64 = 0,
    framerate: f64 = 0,
    channels: Str = .{},
    samplerate: u32 = 0,
};

pub const DecodingInfo = extern struct {
    supported: bool = false,
    smooth: bool = false,
    power_efficient: bool = false,
};

pub inline fn mediaDecodingInfo(browser: *BrowserPlatform, config: *const MediaDecodingConfig) DecodingInfo {
    comptime gate(.media_capabilities, "mediaDecodingInfo");
    return impl.mediaDecodingInfo(browser, config);
}

pub const CodecKind = enum(u8) { video_decoder, video_encoder, audio_decoder, audio_encoder };

/// A WebCodecs configuration: the codec string and its description.
pub const CodecConfig = extern struct {
    kind: CodecKind,
    codec: Str,
    description: Bytes = .{},
    width: u32 = 0,
    height: u32 = 0,
    sample_rate: u32 = 0,
    channels: u32 = 0,
    bitrate: u64 = 0,
};

pub const EncodedChunk = extern struct {
    key: bool,
    timestamp_us: i64,
    duration_us: u64 = 0,
    data: Bytes,
};

/// A decoded frame or an encoded chunk, BORROWED for the call.
pub const CodecOutput = extern struct {
    timestamp_us: i64,
    duration_us: u64 = 0,
    key: bool = false,
    data: Bytes,
    width: u32 = 0,
    height: u32 = 0,
};

/// A codec's outputs and errors, from any thread.
pub const CodecSink = extern struct {
    context: ?*anyopaque,
    output: *const fn (context: ?*anyopaque, output: *const CodecOutput) callconv(.c) void,
    failed: *const fn (context: ?*anyopaque, message: Str) callconv(.c) void,
};

/// OWNED until `closeCodec`.
pub inline fn openCodec(browser: *BrowserPlatform, config: *const CodecConfig, output: CodecSink) Error!*Codec {
    comptime gate(.webcodecs, "openCodec");
    return impl.openCodec(browser, config, output);
}

pub inline fn codecInput(codec: *Codec, chunk: *const EncodedChunk, reply: Reply(Unit)) void {
    comptime gate(.webcodecs, "codecInput");
    return impl.codecInput(codec, chunk, reply);
}

pub inline fn codecFlush(codec: *Codec, reply: Reply(Unit)) void {
    comptime gate(.webcodecs, "codecFlush");
    return impl.codecFlush(codec, reply);
}

pub inline fn closeCodec(codec: *Codec) void {
    comptime gate(.webcodecs, "closeCodec");
    return impl.closeCodec(codec);
}

/// requestMediaKeySystemAccess's request.
pub const KeySystemRequest = extern struct {
    key_system: Str,
    init_data_types: StrList = .{},
    content_types: StrList = .{},
};

pub const KeySystemAccess = extern struct {
    key_system: Str,
};

pub const KeySessionType = enum(u8) { temporary, persistent_license };

pub const KeySessionId = extern struct {
    id: u64,
};

/// Encrypted Media Extensions; messages arrive as `key_session_message`.
pub inline fn requestKeySystemAccess(browser: *BrowserPlatform, requester: *const Requester, request: *const KeySystemRequest, reply: Reply(KeySystemAccess)) void {
    comptime gate(.encrypted_media, "requestKeySystemAccess");
    return impl.requestKeySystemAccess(browser, requester, request, reply);
}

pub inline fn createKeySession(browser: *BrowserPlatform, key_system: Str, session_type: KeySessionType, reply: Reply(KeySessionId)) void {
    comptime gate(.encrypted_media, "createKeySession");
    return impl.createKeySession(browser, key_system, session_type, reply);
}

pub inline fn keySessionGenerateRequest(browser: *BrowserPlatform, session: KeySessionId, init_data_type: Str, init_data: Bytes, reply: Reply(Unit)) void {
    comptime gate(.encrypted_media, "keySessionGenerateRequest");
    return impl.keySessionGenerateRequest(browser, session, init_data_type, init_data, reply);
}

pub inline fn keySessionUpdate(browser: *BrowserPlatform, session: KeySessionId, response: Bytes, reply: Reply(Unit)) void {
    comptime gate(.encrypted_media, "keySessionUpdate");
    return impl.keySessionUpdate(browser, session, response, reply);
}

pub inline fn closeKeySession(browser: *BrowserPlatform, session: KeySessionId, reply: Reply(Unit)) void {
    comptime gate(.encrypted_media, "closeKeySession");
    return impl.closeKeySession(browser, session, reply);
}

pub const MediaDeviceKind = enum(u8) { audioinput, audiooutput, videoinput };

/// A device as the platform names it: raw id and label. Crane salts and
/// hashes ids per origin and applies "device information exposure".
pub const MediaDeviceInfo = extern struct {
    kind: MediaDeviceKind,
    device_id: Str,
    group_id: Str = .{},
    label: Str = .{},
};

pub const MediaDeviceList = extern struct {
    ptr: [*]const MediaDeviceInfo,
    len: usize,
};

/// A chooser's answer: a device, or none.
pub const MediaDeviceChoice = extern struct {
    chosen: bool,
    device: MediaDeviceInfo,
};

pub const CaptureKind = enum(u8) { video, audio };

/// Constraints the platform applies (Media Capture and Streams); 0 = none.
pub const CaptureConstraints = extern struct {
    width: u32 = 0,
    height: u32 = 0,
    frame_rate: f64 = 0,
    sample_rate: u32 = 0,
    channel_count: u32 = 0,
    facing_mode: Str = .{},
};

pub const CaptureRequest = extern struct {
    kind: CaptureKind,
    /// Empty: the default device.
    device_id: Str = .{},
    constraints: CaptureConstraints = .{},
};

pub const CaptureOpened = extern struct {
    source: *CaptureSource,
    device: MediaDeviceInfo,
};

pub const TrackSettings = extern struct {
    width: u32 = 0,
    height: u32 = 0,
    frame_rate: f64 = 0,
    sample_rate: u32 = 0,
    channel_count: u32 = 0,
    device_id: Str = .{},
};

pub const TrackCapabilities = extern struct {
    max_width: u32 = 0,
    max_height: u32 = 0,
    max_frame_rate: f64 = 0,
    sample_rates: StrList = .{},
};

pub const ConstraintResult = extern struct {
    satisfied: bool,
    /// The constraint that could not be met, if any.
    failed_constraint: Str = .{},
};

/// A captured frame or audio buffer, BORROWED for the call.
pub const CapturedFrame = extern struct {
    kind: CaptureKind,
    timestamp_us: i64,
    data: Bytes,
    width: u32 = 0,
    height: u32 = 0,
};

/// Frames to Crane, from any thread.
pub const FrameSink = extern struct {
    context: ?*anyopaque,
    frame: *const fn (context: ?*anyopaque, frame: *const CapturedFrame) callconv(.c) void,
};

/// Raw ids and labels; enumerateDevices().
pub inline fn enumerateMediaDevices(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(MediaDeviceList)) void {
    comptime gateAny(&.{ .camera, .microphone }, "enumerateMediaDevices");
    return impl.enumerateMediaDevices(browser, requester, reply);
}

/// getUserMedia's source. OWNED from delivery until `closeCaptureSource`.
pub inline fn openCaptureSource(browser: *BrowserPlatform, requester: *const Requester, request: *const CaptureRequest, reply: Reply(CaptureOpened)) void {
    comptime gateAny(&.{ .camera, .microphone }, "openCaptureSource");
    return impl.openCaptureSource(browser, requester, request, reply);
}

pub inline fn captureSettings(source: *CaptureSource) TrackSettings {
    comptime gateAny(&.{ .camera, .microphone }, "captureSettings");
    return impl.captureSettings(source);
}

pub inline fn captureCapabilities(source: *CaptureSource) TrackCapabilities {
    comptime gateAny(&.{ .camera, .microphone }, "captureCapabilities");
    return impl.captureCapabilities(source);
}

pub inline fn applyCaptureConstraints(source: *CaptureSource, constraints: *const CaptureConstraints, reply: Reply(ConstraintResult)) void {
    comptime gateAny(&.{ .camera, .microphone }, "applyCaptureConstraints");
    return impl.applyCaptureConstraints(source, constraints, reply);
}

pub inline fn setCaptureSink(source: *CaptureSource, sink: FrameSink) void {
    comptime gateAny(&.{ .camera, .microphone }, "setCaptureSink");
    return impl.setCaptureSink(source, sink);
}

pub inline fn closeCaptureSource(source: *CaptureSource) void {
    comptime gateAny(&.{ .camera, .microphone }, "closeCaptureSource");
    return impl.closeCaptureSource(source);
}

pub const DisplayMediaOptions = extern struct {
    video: bool = true,
    audio: bool = false,
};

/// getDisplayMedia.
pub inline fn chooseDisplaySurface(browser: *BrowserPlatform, requester: *const Requester, options: *const DisplayMediaOptions, reply: Reply(CaptureOpened)) void {
    comptime gate(.screen_capture, "chooseDisplaySurface");
    return impl.chooseDisplaySurface(browser, requester, options, reply);
}

pub const AudioSampleFormat = enum(u8) { f32, s16 };

pub const AudioFormat = extern struct {
    sample_rate: u32,
    channels: u32,
    sample_format: AudioSampleFormat = .f32,
};

/// An output stream; `device_id` null: the default. OWNED until
/// `closeAudioOutput`.
pub inline fn openAudioOutput(browser: *BrowserPlatform, requester: *const Requester, format: *const AudioFormat, device_id: ?Str) Error!*AudioOutput {
    comptime gate(.audio_output, "openAudioOutput");
    return impl.openAudioOutput(browser, requester, format, device_id);
}

/// Bytes of interleaved frames accepted.
pub inline fn writeAudio(output: *AudioOutput, frames: Bytes) usize {
    comptime gate(.audio_output, "writeAudio");
    return impl.writeAudio(output, frames);
}

/// Seconds.
pub inline fn audioOutputLatency(output: *AudioOutput) f64 {
    comptime gate(.audio_output, "audioOutputLatency");
    return impl.audioOutputLatency(output);
}

pub inline fn closeAudioOutput(output: *AudioOutput) void {
    comptime gate(.audio_output, "closeAudioOutput");
    return impl.closeAudioOutput(output);
}

/// Audio Output Devices' selectAudioOutput.
pub inline fn selectAudioOutput(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(MediaDeviceChoice)) void {
    comptime gate(.audio_output, "selectAudioOutput");
    return impl.selectAudioOutput(browser, requester, reply);
}

/// A SpeechSynthesisVoice. Strings OWNED by the allocator `speechVoices` took.
pub const Voice = extern struct {
    voice_uri: Str,
    name: Str,
    lang: Str,
    local_service: bool,
    default: bool,
};

pub const Utterance = extern struct {
    text: Str,
    lang: Str = .{},
    voice_uri: Str = .{},
    volume: f32 = 1,
    rate: f32 = 1,
    pitch: f32 = 1,
};

pub const SpeechEndKind = enum(u8) { ended, canceled, interrupted, failed };

pub const SpeechEnd = extern struct {
    kind: SpeechEndKind,
    /// SpeechSynthesisErrorCode when `failed`.
    error_code: Str = .{},
};

pub inline fn speechVoices(browser: *BrowserPlatform, allocator: std.mem.Allocator) Error![]Voice {
    comptime gate(.speech_synthesis, "speechVoices");
    return impl.speechVoices(browser, allocator);
}

pub inline fn speak(browser: *BrowserPlatform, requester: *const Requester, utterance: *const Utterance, reply: Reply(SpeechEnd)) void {
    comptime gate(.speech_synthesis, "speak");
    return impl.speak(browser, requester, utterance, reply);
}

pub inline fn pauseSpeech(browser: *BrowserPlatform) void {
    comptime gate(.speech_synthesis, "pauseSpeech");
    return impl.pauseSpeech(browser);
}

pub inline fn resumeSpeech(browser: *BrowserPlatform) void {
    comptime gate(.speech_synthesis, "resumeSpeech");
    return impl.resumeSpeech(browser);
}

pub inline fn cancelSpeech(browser: *BrowserPlatform) void {
    comptime gate(.speech_synthesis, "cancelSpeech");
    return impl.cancelSpeech(browser);
}

pub const RecognitionOptions = extern struct {
    lang: Str = .{},
    continuous: bool = false,
    interim_results: bool = false,
    max_alternatives: u32 = 1,
};

pub const RecognitionId = extern struct {
    id: u64,
};

/// Results arrive as `speech_event`s.
pub inline fn startRecognition(browser: *BrowserPlatform, requester: *const Requester, options: *const RecognitionOptions) Error!RecognitionId {
    comptime gate(.speech_recognition, "startRecognition");
    return impl.startRecognition(browser, requester, options);
}

pub inline fn stopRecognition(browser: *BrowserPlatform, id: RecognitionId) void {
    comptime gate(.speech_recognition, "stopRecognition");
    return impl.stopRecognition(browser, id);
}

pub const MediaSessionPlaybackState = enum(u8) { none, paused, playing };

pub const MediaSessionState = extern struct {
    title: Str = .{},
    artist: Str = .{},
    album: Str = .{},
    playback_state: MediaSessionPlaybackState = .none,
    /// The actions with handlers ("play", "pause", ...).
    actions: StrList = .{},
};

pub inline fn setMediaSession(browser: *BrowserPlatform, tab: TabId, state: *const MediaSessionState) void {
    comptime gate(.media_session, "setMediaSession");
    return impl.setMediaSession(browser, tab, state);
}

pub const PictureInPictureWindow = extern struct {
    width: u32,
    height: u32,
};

pub inline fn enterPictureInPicture(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(PictureInPictureWindow)) void {
    comptime gate(.picture_in_picture, "enterPictureInPicture");
    return impl.enterPictureInPicture(browser, requester, reply);
}

pub inline fn exitPictureInPicture(browser: *BrowserPlatform, tab: TabId, reply: Reply(Unit)) void {
    comptime gate(.picture_in_picture, "exitPictureInPicture");
    return impl.exitPictureInPicture(browser, tab, reply);
}

pub const PresentationConnection = extern struct {
    id: u64,
    url: Str,
};

pub const Availability = extern struct {
    available: bool,
};

pub inline fn startPresentation(browser: *BrowserPlatform, requester: *const Requester, urls: StrList, reply: Reply(PresentationConnection)) void {
    comptime gate(.presentation, "startPresentation");
    return impl.startPresentation(browser, requester, urls, reply);
}

pub inline fn watchRemotePlaybackAvailability(browser: *BrowserPlatform, requester: *const Requester, media_url: Str, reply: Reply(Availability)) void {
    comptime gate(.remote_playback, "watchRemotePlaybackAvailability");
    return impl.watchRemotePlaybackAvailability(browser, requester, media_url, reply);
}

// ---- 6.10.6 Clipboard [clipboard] (decision 8) ----

pub const ClipboardRepresentation = extern struct {
    mime_type: Str,
    data: Bytes,
};

pub const ClipboardEntry = extern struct {
    ptr: [*]const ClipboardRepresentation,
    len: usize,
};

/// BORROWED for the call (and for `deliver`).
pub const ClipboardItems = extern struct {
    ptr: [*]const ClipboardEntry,
    len: usize,
    /// On a read's delivery: the serialized origin of the document whose
    /// write put these contents on the clipboard (the writer's
    /// `Requester.origin`), empty when they came from outside the Browser or
    /// the clipboard is empty - so Crane tells same-origin data from
    /// another's, as Gecko's data principal (widget/nsBaseClipboard.cpp
    /// GetDataSnapshot) and WebKit's pasteboard origin
    /// (UIProcess/mac/WebViewImpl.mm requestDOMPasteAccess) do. Ignored on a
    /// write: the platform takes the writer's origin from its Requester.
    origin: Str = .{},
    /// On a read's delivery: the clipboard change count (Clipboard API 4),
    /// "a value that changes each time the system clipboard data is
    /// modified" - NSPasteboard.changeCount, Windows'
    /// GetClipboardSequenceNumber. Ignored on a write.
    change_count: u64 = 0,
};

/// read()/readText() and a paste. The Async Clipboard API's permission rules
/// are Crane's, above.
pub inline fn readClipboard(browser: *BrowserPlatform, requester: *const Requester, types: []const Str, reply: Reply(ClipboardItems)) void {
    comptime gate(.clipboard, "readClipboard");
    return impl.readClipboard(browser, requester, types, reply);
}

/// write()/writeText() and execCommand copy/cut.
pub inline fn writeClipboard(browser: *BrowserPlatform, requester: *const Requester, items: *const ClipboardItems, reply: Reply(Unit)) void {
    comptime gate(.clipboard, "writeClipboard");
    return impl.writeClipboard(browser, requester, items, reply);
}

// ---- 6.10.7 Notifications, push and background work ----

pub const NotificationId = extern struct {
    id: u64,
};

pub const NotificationData = extern struct {
    id: NotificationId,
    title: Str,
    body: Str = .{},
    tag: Str = .{},
    icon_url: Str = .{},
    silent: bool = false,
    require_interaction: bool = false,
    actions: StrList = .{},
};

/// Notifications 2.6; clicks and closes arrive as `notification_event`s.
/// Delivers whether it was shown.
pub inline fn showNotification(browser: *BrowserPlatform, requester: *const Requester, notification: *const NotificationData, reply: Reply(bool)) void {
    comptime gate(.notifications, "showNotification");
    return impl.showNotification(browser, requester, notification, reply);
}

pub inline fn closeNotification(browser: *BrowserPlatform, id: NotificationId) void {
    comptime gate(.notifications, "closeNotification");
    return impl.closeNotification(browser, id);
}

pub inline fn maxNotificationActions(browser: *BrowserPlatform) u32 {
    comptime gate(.notifications, "maxNotificationActions");
    return impl.maxNotificationActions(browser);
}

pub const PushSubscriptionOptions = extern struct {
    user_visible_only: bool = true,
    application_server_key: Bytes = .{},
    /// The service worker registration's scope.
    scope: Str,
};

pub const PushSubscription = extern struct {
    endpoint: Str,
    p256dh: Bytes = .{},
    auth: Bytes = .{},
    expiration_ms: i64 = -1,
};

pub const PushSubscriptionState = extern struct {
    subscribed: bool,
    subscription: PushSubscription,
};

/// Push API; messages arrive as `push_message`s.
pub inline fn pushSubscribe(browser: *BrowserPlatform, requester: *const Requester, options: *const PushSubscriptionOptions, reply: Reply(PushSubscription)) void {
    comptime gate(.push, "pushSubscribe");
    return impl.pushSubscribe(browser, requester, options, reply);
}

pub inline fn pushUnsubscribe(browser: *BrowserPlatform, requester: *const Requester, scope: Str, reply: Reply(bool)) void {
    comptime gate(.push, "pushUnsubscribe");
    return impl.pushUnsubscribe(browser, requester, scope, reply);
}

pub inline fn pushSubscription(browser: *BrowserPlatform, requester: *const Requester, scope: Str, reply: Reply(PushSubscriptionState)) void {
    comptime gate(.push, "pushSubscription");
    return impl.pushSubscription(browser, requester, scope, reply);
}

pub inline fn registerBackgroundSync(browser: *BrowserPlatform, requester: *const Requester, tag: Str, reply: Reply(Unit)) void {
    comptime gate(.background_sync, "registerBackgroundSync");
    return impl.registerBackgroundSync(browser, requester, tag, reply);
}

pub const BackgroundFetchRequest = extern struct {
    id: Str,
    urls: StrList,
    title: Str = .{},
    download_total: u64 = 0,
};

pub inline fn startBackgroundFetch(browser: *BrowserPlatform, requester: *const Requester, request: *const BackgroundFetchRequest, reply: Reply(Unit)) void {
    comptime gate(.background_fetch, "startBackgroundFetch");
    return impl.startBackgroundFetch(browser, requester, request, reply);
}

/// Badging; null clears the badge, 0 shows a flag.
pub inline fn setAppBadge(browser: *BrowserPlatform, requester: *const Requester, value: ?u64) void {
    comptime gate(.badging, "setAppBadge");
    return impl.setAppBadge(browser, requester, value);
}

/// HTML 8.10.1.4.
pub inline fn registerProtocolHandler(browser: *BrowserPlatform, requester: *const Requester, scheme: Str, url: Str) void {
    comptime gate(.protocol_handlers, "registerProtocolHandler");
    return impl.registerProtocolHandler(browser, requester, scheme, url);
}

// ---- 6.10.8 Location, sensors and device state ----

pub const PositionOptions = extern struct {
    enable_high_accuracy: bool = false,
    timeout_ms: u32 = std.math.maxInt(u32),
    maximum_age_ms: u32 = 0,
};

pub const PositionErrorCode = enum(u8) { none, permission_denied, position_unavailable, timeout };

/// A position (GeolocationCoordinates) or its error.
pub const PositionResult = extern struct {
    error_code: PositionErrorCode = .none,
    latitude: f64 = 0,
    longitude: f64 = 0,
    accuracy: f64 = 0,
    /// NaN: not available.
    altitude: f64 = std.math.nan(f64),
    altitude_accuracy: f64 = std.math.nan(f64),
    heading: f64 = std.math.nan(f64),
    speed: f64 = std.math.nan(f64),
    timestamp: WallTime = .{ .ns_since_epoch = 0 },
};

pub const WatchId = extern struct {
    id: u64,
};

pub inline fn currentPosition(browser: *BrowserPlatform, requester: *const Requester, options: *const PositionOptions, reply: Reply(PositionResult)) void {
    comptime gate(.geolocation, "currentPosition");
    return impl.currentPosition(browser, requester, options, reply);
}

/// Positions arrive as `position` events.
pub inline fn watchPosition(browser: *BrowserPlatform, requester: *const Requester, options: *const PositionOptions) Error!WatchId {
    comptime gate(.geolocation, "watchPosition");
    return impl.watchPosition(browser, requester, options);
}

pub inline fn clearWatch(browser: *BrowserPlatform, id: WatchId) void {
    comptime gate(.geolocation, "clearWatch");
    return impl.clearWatch(browser, id);
}

pub const SensorType = enum(u8) { accelerometer, linear_acceleration, gravity, gyroscope, magnetometer, ambient_light, absolute_orientation, relative_orientation, proximity, geolocation };

/// Readings arrive as `sensor_reading` events. OWNED until `stopSensor`.
pub inline fn startSensor(browser: *BrowserPlatform, requester: *const Requester, sensor_type: SensorType, frequency: f64) Error!*SensorHandle {
    comptime gate(.sensors, "startSensor");
    return impl.startSensor(browser, requester, sensor_type, frequency);
}

pub inline fn stopSensor(sensor: *SensorHandle) void {
    comptime gate(.sensors, "stopSensor");
    return impl.stopSensor(sensor);
}

/// Readings arrive as `orientation` events.
pub inline fn startDeviceOrientation(browser: *BrowserPlatform, requester: *const Requester) Error!void {
    comptime gate(.device_orientation, "startDeviceOrientation");
    return impl.startDeviceOrientation(browser, requester);
}

pub inline fn stopDeviceOrientation(browser: *BrowserPlatform) void {
    comptime gate(.device_orientation, "stopDeviceOrientation");
    return impl.stopDeviceOrientation(browser);
}

pub const BatteryStatus = extern struct {
    charging: bool = true,
    /// Seconds; +inf: unknown.
    charging_time: f64 = 0,
    discharging_time: f64 = std.math.inf(f64),
    level: f64 = 1.0,
};

/// Changes arrive as `battery_changed`.
pub inline fn batteryStatus(browser: *BrowserPlatform) BatteryStatus {
    comptime gate(.battery, "batteryStatus");
    return impl.batteryStatus(browser);
}

/// Vibration's "perform vibration"; false: no vibration mechanism.
pub inline fn vibrate(browser: *BrowserPlatform, pattern: []const u32) bool {
    comptime gate(.vibration, "vibrate");
    return impl.vibrate(browser, pattern);
}

pub const ConnectionType = enum(u8) { unknown, bluetooth, cellular, ethernet, none, wifi, wimax, other };

pub const ConnectionInfo = extern struct {
    connection_type: ConnectionType = .unknown,
    effective_type: Str = .{},
    downlink_mbps: f64 = 0,
    rtt_ms: u32 = 0,
    save_data: bool = false,
};

pub inline fn connectionInfo(browser: *BrowserPlatform) ConnectionInfo {
    comptime gate(.network_information, "connectionInfo");
    return impl.connectionInfo(browser);
}

pub const PressureSource = enum(u8) { cpu };

pub const PressureObserverId = extern struct {
    id: u64,
};

/// Readings arrive as `pressure_changed`.
pub inline fn startPressureObserver(browser: *BrowserPlatform, requester: *const Requester, source: PressureSource, sample_interval_ms: u32) Error!PressureObserverId {
    comptime gate(.compute_pressure, "startPressureObserver");
    return impl.startPressureObserver(browser, requester, source, sample_interval_ms);
}

pub inline fn stopPressureObserver(browser: *BrowserPlatform, id: PressureObserverId) void {
    comptime gate(.compute_pressure, "stopPressureObserver");
    return impl.stopPressureObserver(browser, id);
}

pub const Posture = enum(u8) { continuous, folded };

pub inline fn devicePosture(browser: *BrowserPlatform) Posture {
    comptime gate(.device_posture, "devicePosture");
    return impl.devicePosture(browser);
}

pub const IdleDetectorId = extern struct {
    id: u64,
};

/// States arrive as `idle_changed`.
pub inline fn startIdleDetection(browser: *BrowserPlatform, requester: *const Requester, threshold_ms: u64) Error!IdleDetectorId {
    comptime gate(.idle_detection, "startIdleDetection");
    return impl.startIdleDetection(browser, requester, threshold_ms);
}

pub inline fn stopIdleDetection(browser: *BrowserPlatform, id: IdleDetectorId) void {
    comptime gate(.idle_detection, "stopIdleDetection");
    return impl.stopIdleDetection(browser, id);
}

// ---- 6.10.9 Devices [usb, hid, serial, bluetooth, nfc, midi, gamepad] ----

pub const DeviceKind = enum(u8) { usb, hid, serial, bluetooth, nfc, midi };

pub const DeviceId = extern struct {
    id: u64,
};

/// A requestDevice / requestPort filter set: each filter's fields, as
/// key=value strings in the order the page gave them.
pub const DeviceFilters = extern struct {
    filters: StrList = .{},
    exclusion_filters: StrList = .{},
};

pub const DeviceInfo = extern struct {
    id: DeviceId,
    kind: DeviceKind,
    name: Str = .{},
    vendor_id: u16 = 0,
    product_id: u16 = 0,
};

pub const DeviceChoice = extern struct {
    chosen: bool,
    device: DeviceInfo,
};

pub const DeviceList = extern struct {
    ptr: [*]const DeviceInfo,
    len: usize,
};

pub const OpenedDevice = extern struct {
    handle: *DeviceHandle,
};

/// One request shape for every device kind: `operation` names it (a USB
/// control/bulk/interrupt/isochronous transfer, a HID report, a serial
/// read/write/signal, a GATT read/write/notify, an NFC read/write, a MIDI
/// send), with its parameters and data.
pub const DeviceRequest = extern struct {
    operation: Str,
    parameters: StrList = .{},
    data: Bytes = .{},
    length: u32 = 0,
};

pub const DeviceResponse = extern struct {
    status: Str = .{},
    data: Bytes = .{},
};

/// One button of a gamepad, as GamepadButton has it: how far it is pressed, from 0 to 1, whether that is pressed - a switch says
/// so itself, and of an analog one its provider knows from where on - and whether it is touched (as pressed, where nothing
/// feels a touch).
pub const GamepadButtonState = extern struct {
    value: f64 = 0,
    pressed: bool = false,
    touched: bool = false,
};

/// The layout of a gamepad's buttons and axes: GamepadMappingType.
pub const GamepadMapping = enum(u8) { none, standard };

/// What a gamepad can be asked to do to a hand: GamepadHapticEffectType.
pub const GamepadEffects = extern struct {
    dual_rumble: bool = false,
    trigger_rumble: bool = false,
};

/// A finger on one of a gamepad's touch surfaces, its place from -1 to 1 across and down.
pub const GamepadTouch = extern struct {
    /// The same one for as long as the finger stays.
    id: u32 = 0,
    surface: u32 = 0,
    x: f64 = 0,
    y: f64 = 0,
};

/// A touch surface, in units of its device; 0 by 0 where it does not say.
pub const GamepadTouchSurface = extern struct {
    width: u32 = 0,
    height: u32 = 0,
};

/// A gamepad that is connected, and how it stands now. Its provider has brought it to the specification's terms: buttons and axes
/// in the order of `mapping`, an axis from -1 to 1 (left and up are -1), a button from 0 to 1.
pub const GamepadState = extern struct {
    /// Its provider's name for it, the same for as long as it is connected.
    device: u64,
    /// What a page reads as its `id`: the product, never the one piece of it (no serial number). UTF-8, `id_length` bytes.
    id: [256]u8 = @splat(0),
    id_length: u32 = 0,
    mapping: GamepadMapping = .none,
    effects: GamepadEffects = .{},
    axis_count: u32 = 0,
    button_count: u32 = 0,
    /// No page reads the touches yet: no browser has `Gamepad.touches`.
    touch_count: u32 = 0,
    touch_surface_count: u32 = 0,
    axes: [32]f64 = @splat(0),
    /// A flight stick may say that it has 128.
    buttons: [128]GamepadButtonState = @splat(.{}),
    touches: [16]GamepadTouch = @splat(.{}),
    touch_surfaces: [4]GamepadTouchSurface = @splat(.{}),
};

/// GamepadHapticEffectType.
pub const GamepadEffectKind = enum(u8) { dual_rumble, trigger_rumble };

/// A vibration that a page asked for: GamepadEffectParameters. The magnitudes are from 0 to 1.
pub const GamepadEffect = extern struct {
    kind: GamepadEffectKind,
    /// Milliseconds: both together are no more than 5,000.
    start_delay: u32 = 0,
    duration: u32 = 0,
    strong_magnitude: f64 = 0,
    weak_magnitude: f64 = 0,
    left_trigger: f64 = 0,
    right_trigger: f64 = 0,
};

/// Who moves the motors of the gamepads that the embedder supplies (`hearGamepadEffects`).
pub const GamepadEffectListener = extern struct {
    context: ?*anyopaque,
    /// Play `effect` on `device` from now on, in place of the one that it plays; null: be still. BORROWED for the call. On the
    /// thread that asked for it, the Browser's.
    call: *const fn (context: ?*anyopaque, device: u64, effect: ?*const GamepadEffect) callconv(.c) void,
};

/// The chooser: requestDevice / requestPort / Bluetooth requestDevice.
pub inline fn chooseDevice(browser: *BrowserPlatform, requester: *const Requester, kind: DeviceKind, filters: *const DeviceFilters, reply: Reply(DeviceChoice)) void {
    comptime gateAny(&.{ .usb, .hid, .serial, .bluetooth, .nfc, .midi }, "chooseDevice");
    return impl.chooseDevice(browser, requester, kind, filters, reply);
}

/// getDevices() / getPorts().
pub inline fn grantedDevices(browser: *BrowserPlatform, requester: *const Requester, kind: DeviceKind, reply: Reply(DeviceList)) void {
    comptime gateAny(&.{ .usb, .hid, .serial, .bluetooth, .nfc, .midi }, "grantedDevices");
    return impl.grantedDevices(browser, requester, kind, reply);
}

/// OWNED from delivery until `closeDevice`.
pub inline fn openDevice(browser: *BrowserPlatform, device: DeviceId, reply: Reply(OpenedDevice)) void {
    comptime gateAny(&.{ .usb, .hid, .serial, .bluetooth, .nfc, .midi }, "openDevice");
    return impl.openDevice(browser, device, reply);
}

pub inline fn closeDevice(handle: *DeviceHandle) void {
    comptime gateAny(&.{ .usb, .hid, .serial, .bluetooth, .nfc, .midi }, "closeDevice");
    return impl.closeDevice(handle);
}

/// Input (reports, notifications, readings, messages, disconnects) arrives as
/// `device_event`s.
pub inline fn deviceRequest(handle: *DeviceHandle, request: *const DeviceRequest, reply: Reply(DeviceResponse)) void {
    comptime gateAny(&.{ .usb, .hid, .serial, .bluetooth, .nfc, .midi }, "deviceRequest");
    return impl.deviceRequest(handle, request, reply);
}

/// The gamepads that are connected now, as many as `out` has room for; the answer is how many there are. Any thread.
pub inline fn gamepads(browser: *BrowserPlatform, out: []GamepadState) usize {
    comptime gate(.gamepad, "gamepads");
    return impl.gamepads(browser, out);
}

/// The embedder's gamepads, all of them, as they are now: what `gamepads` answers from here on. What differs from the last list is
/// told as `gamepads_changed`. BORROWED for the call. Any thread.
pub inline fn supplyGamepads(browser: *BrowserPlatform, pads: []const GamepadState) Error!void {
    comptime gate(.gamepad, "supplyGamepads");
    return impl.supplyGamepads(browser, pads);
}

/// Play `effect` on `device`, in place of the one that it plays. False: it has no such device, or nobody moves its motors. Crane
/// counts the time itself, and says nothing at the end.
pub inline fn playGamepadEffect(browser: *BrowserPlatform, device: u64, effect: *const GamepadEffect) bool {
    comptime gate(.gamepad, "playGamepadEffect");
    return impl.playGamepadEffect(browser, device, effect);
}

/// `device` is to be still now.
pub inline fn stopGamepadEffect(browser: *BrowserPlatform, device: u64) void {
    comptime gate(.gamepad, "stopGamepadEffect");
    return impl.stopGamepadEffect(browser, device);
}

/// Who hears of the effects that pages play on the embedder's gamepads; null: nobody. It is copied. The Browser's thread.
pub inline fn hearGamepadEffects(browser: *BrowserPlatform, listener: ?*const GamepadEffectListener) void {
    comptime gate(.gamepad, "hearGamepadEffects");
    return impl.hearGamepadEffects(browser, listener);
}

// ---- 6.10.10 Payments, credentials, sharing, input and UI ----

pub const PaymentId = extern struct {
    id: u64,
};

/// A PaymentRequest, its method data and details serialized as JSON.
pub const PaymentRequestData = extern struct {
    id: PaymentId,
    method_data_json: Str,
    details_json: Str,
    options_json: Str = .{},
};

pub const PaymentResponse = extern struct {
    method_name: Str,
    details_json: Str,
};

pub const PaymentComplete = enum(u8) { unknown, success, fail };

pub inline fn canMakePayment(browser: *BrowserPlatform, requester: *const Requester, request: *const PaymentRequestData, reply: Reply(bool)) void {
    comptime gate(.payment, "canMakePayment");
    return impl.canMakePayment(browser, requester, request, reply);
}

pub inline fn showPayment(browser: *BrowserPlatform, requester: *const Requester, request: *const PaymentRequestData, reply: Reply(PaymentResponse)) void {
    comptime gate(.payment, "showPayment");
    return impl.showPayment(browser, requester, request, reply);
}

pub inline fn completePayment(browser: *BrowserPlatform, id: PaymentId, result: PaymentComplete, reply: Reply(Unit)) void {
    comptime gate(.payment, "completePayment");
    return impl.completePayment(browser, id, result, reply);
}

pub inline fn abortPayment(browser: *BrowserPlatform, id: PaymentId, reply: Reply(bool)) void {
    comptime gate(.payment, "abortPayment");
    return impl.abortPayment(browser, id, reply);
}

/// WebAuthn options and results, as their JSON serializations
/// (PublicKeyCredential's toJSON / parse*OptionsFromJSON shapes).
pub const CredentialOptions = extern struct {
    options_json: Str,
};

pub const CredentialResult = extern struct {
    credential_json: Str,
};

pub inline fn createCredential(browser: *BrowserPlatform, requester: *const Requester, options: *const CredentialOptions, reply: Reply(CredentialResult)) void {
    comptime gate(.webauthn, "createCredential");
    return impl.createCredential(browser, requester, options, reply);
}

pub inline fn getCredential(browser: *BrowserPlatform, requester: *const Requester, options: *const CredentialOptions, reply: Reply(CredentialResult)) void {
    comptime gate(.webauthn, "getCredential");
    return impl.getCredential(browser, requester, options, reply);
}

pub inline fn platformAuthenticatorAvailable(browser: *BrowserPlatform, reply: Reply(bool)) void {
    comptime gate(.webauthn, "platformAuthenticatorAvailable");
    return impl.platformAuthenticatorAvailable(browser, reply);
}

/// FedCM / Digital Credentials request and token, as JSON.
pub const IdentityRequest = extern struct {
    request_json: Str,
};

pub const IdentityCredential = extern struct {
    token: Str,
};

pub inline fn requestIdentityCredential(browser: *BrowserPlatform, requester: *const Requester, request: *const IdentityRequest, reply: Reply(IdentityCredential)) void {
    comptime gate(.identity_credentials, "requestIdentityCredential");
    return impl.requestIdentityCredential(browser, requester, request, reply);
}

/// Web Share data; files as picked-file tokens.
pub const ShareData = extern struct {
    title: Str = .{},
    text: Str = .{},
    url: Str = .{},
    file_count: u32 = 0,
};

pub inline fn canShare(browser: *BrowserPlatform, data: *const ShareData) bool {
    comptime gate(.share, "canShare");
    return impl.canShare(browser, data);
}

pub inline fn share(browser: *BrowserPlatform, requester: *const Requester, data: *const ShareData, reply: Reply(bool)) void {
    comptime gate(.share, "share");
    return impl.share(browser, requester, data, reply);
}

pub const ContactPropertyList = extern struct {
    /// "address", "email", "icon", "name", "tel".
    properties: StrList,
};

pub const ContactsRequest = extern struct {
    properties: StrList,
    multiple: bool = false,
};

/// The selected contacts as JSON (ContactInfo dictionaries).
pub const ContactList = extern struct {
    contacts_json: Str,
};

pub inline fn contactProperties(browser: *BrowserPlatform, reply: Reply(ContactPropertyList)) void {
    comptime gate(.contacts, "contactProperties");
    return impl.contactProperties(browser, reply);
}

pub inline fn selectContacts(browser: *BrowserPlatform, requester: *const Requester, request: *const ContactsRequest, reply: Reply(ContactList)) void {
    comptime gate(.contacts, "selectContacts");
    return impl.selectContacts(browser, requester, request, reply);
}

/// Fullscreen API: whether the tab went fullscreen.
pub inline fn requestFullscreen(browser: *BrowserPlatform, requester: *const Requester, tab: TabId, reply: Reply(bool)) void {
    comptime gate(.fullscreen, "requestFullscreen");
    return impl.requestFullscreen(browser, requester, tab, reply);
}

pub inline fn exitFullscreen(browser: *BrowserPlatform, tab: TabId) void {
    comptime gate(.fullscreen, "exitFullscreen");
    return impl.exitFullscreen(browser, tab);
}

pub inline fn requestPointerLock(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(bool)) void {
    comptime gate(.pointer_lock, "requestPointerLock");
    return impl.requestPointerLock(browser, requester, reply);
}

pub inline fn exitPointerLock(browser: *BrowserPlatform, tab: TabId) void {
    comptime gate(.pointer_lock, "exitPointerLock");
    return impl.exitPointerLock(browser, tab);
}

/// Keyboard Lock; `keys` empty: every key.
pub inline fn lockKeys(browser: *BrowserPlatform, requester: *const Requester, keys: StrList, reply: Reply(Unit)) void {
    comptime gate(.keyboard_lock, "lockKeys");
    return impl.lockKeys(browser, requester, keys, reply);
}

pub inline fn unlockKeys(browser: *BrowserPlatform, tab: TabId) void {
    comptime gate(.keyboard_lock, "unlockKeys");
    return impl.unlockKeys(browser, tab);
}

pub const KeyboardMapEntry = extern struct {
    code: Str,
    key: Str,
};

pub const KeyboardMap = extern struct {
    ptr: [*]const KeyboardMapEntry,
    len: usize,
};

pub inline fn keyboardLayoutMap(browser: *BrowserPlatform, reply: Reply(KeyboardMap)) void {
    comptime gate(.keyboard_map, "keyboardLayoutMap");
    return impl.keyboardLayoutMap(browser, reply);
}

pub const WakeLockType = enum(u8) { screen };

pub const WakeLockId = extern struct {
    id: u64,
};

/// Screen Wake Lock.
pub inline fn requestWakeLock(browser: *BrowserPlatform, requester: *const Requester, kind: WakeLockType, reply: Reply(WakeLockId)) void {
    comptime gate(.wake_lock, "requestWakeLock");
    return impl.requestWakeLock(browser, requester, kind, reply);
}

pub inline fn releaseWakeLock(browser: *BrowserPlatform, id: WakeLockId) void {
    comptime gate(.wake_lock, "releaseWakeLock");
    return impl.releaseWakeLock(browser, id);
}

pub const EyeDropperResult = extern struct {
    /// sRGBHex, "#rrggbb".
    srgb_hex: [8]u8,
};

pub inline fn openEyeDropper(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(EyeDropperResult)) void {
    comptime gate(.eyedropper, "openEyeDropper");
    return impl.openEyeDropper(browser, requester, reply);
}

pub const FontData = extern struct {
    postscript_name: Str,
    full_name: Str,
    family: Str,
    style: Str,
};

pub const FontList = extern struct {
    ptr: [*]const FontData,
    len: usize,
};

/// Local Font Access.
pub inline fn queryLocalFonts(browser: *BrowserPlatform, requester: *const Requester, reply: Reply(FontList)) void {
    comptime gate(.local_fonts, "queryLocalFonts");
    return impl.queryLocalFonts(browser, requester, reply);
}

/// VirtualKeyboard; geometry arrives as `virtual_keyboard_geometry`.
pub inline fn showVirtualKeyboard(browser: *BrowserPlatform, tab: TabId) void {
    comptime gate(.virtual_keyboard, "showVirtualKeyboard");
    return impl.showVirtualKeyboard(browser, tab);
}

pub inline fn hideVirtualKeyboard(browser: *BrowserPlatform, tab: TabId) void {
    comptime gate(.virtual_keyboard, "hideVirtualKeyboard");
    return impl.hideVirtualKeyboard(browser, tab);
}

// ============================================================================
// 6.11 Address space [address_space]
// ============================================================================
//
// Reserved address space, committed and decommitted in place: the pages a
// Browser's own heap is made of (tmp/redesign/node-memory-architecture.md
// 6.6, as amended by node-memory-plan-v2.md). Each Browser reserves one range
// aligned to its size; its node cage, its general pools and its allocator
// metadata are parts of it (runtime.BrowserScope.Heap). The model is
// PartitionAlloc's page allocator (base/allocator/partition_allocator/src/
// partition_alloc/page_allocator.h, page_allocator_internals_posix.h at
// Chromium 145): reserve inaccessible, commit by changing protection, decommit
// by discarding in place, never unmapping a part while the range lives - as
// V8 takes its pages from the embedder's v8::PageAllocator.
//
// Offsets and lengths are multiples of `pageSize()`, which is a run-time value
// on aarch64-linux (4-64 KiB): nothing here assumes a page size at compile
// time. Every operation may be called from any thread; the ranges are the
// caller's, and two threads never operate on one page at once.
//
// Gated on `address_space`, a capability no page sees: Crane's own platforms
// (darwin, linux, testing) all have it; kit/headless answers
// `error.NotSupported`, and a Browser on a platform without it fails
// `Browser.init` cleanly (runtime.BrowserScope.reserveHeap).

/// What a reserved range is for. The OS's tools show the range under it -
/// darwin's VM tag (vmmap and footprint: "App-Specific Tag 1" to "4", tags 240
/// to 243, beside Chrome's 251-255 and V8's 255), Linux's VMA name
/// (`[anon:crane-node-cage]` in /proc/<pid>/maps, Linux 5.17 and later) - and
/// on Linux it decides the range's transparent huge pages.
pub const AddressLabel = enum(u8) {
    /// A Browser's node cage: every compressed link decodes into it. Linux
    /// also excludes it from transparent huge pages (MADV_NOHUGEPAGE: a
    /// sparse class-stable pool costs 2 MiB per touched super page under THP
    /// `always`, and khugepaged undoes span decommit; oss review R4).
    node_cage = 0,
    /// Pointer-bearing Crane structs: the objects pool.
    objects = 1,
    /// Page-controlled bytes: text, attribute values, bodies.
    bytes = 2,
    /// The heap's own metadata - header, span table, free bitmaps, the
    /// Browser's tables - outside the cage, where no link decodes (oss R1).
    heap_metadata = 3,
};

/// A reserved range: `base` is a multiple of the alignment it was reserved
/// with (plus its alignment offset), `size` a multiple of `pageSize()`.
pub const AddressRange = extern struct {
    base: usize,
    size: usize,
};

/// What a committed page may be used for.
pub const PageAccess = enum(u8) { none = 0, read = 1, read_write = 2 };

/// The OS page size: the unit of every offset and length in this group. Read
/// at run time (std.heap.pageSize): 16 KiB on Apple silicon, 4 KiB on x86-64,
/// 4 to 64 KiB on aarch64-linux. Any thread.
pub inline fn pageSize() usize {
    comptime gate(.address_space, "pageSize");
    return impl.pageSize();
}

/// Reserve `size` bytes of address space, inaccessible and uncommitted, whose
/// `base` is `alignment_offset` above a multiple of `alignment` (a power of
/// two, at least `pageSize()`; the offset a page multiple below it). Named
/// `label` in the OS's tools. Exact-size hints first - random aligned
/// addresses, so consecutive reservations do not land where the last one was
/// released (oss review R12) - then over-reserve and trim, PartitionAlloc's
/// AllocPagesWithAlignOffset. `error.OutOfMemory` when the process's address
/// space (or its RLIMIT_AS) has no room. The result is OWNED by the caller
/// until `releaseAddressSpace`. Any thread.
pub inline fn reserveAddressSpace(size: usize, alignment: usize, alignment_offset: usize, label: AddressLabel) Error!AddressRange {
    comptime gate(.address_space, "reserveAddressSpace");
    return impl.reserveAddressSpace(size, alignment, alignment_offset, label);
}

/// Rename `[offset, offset + length)` of `range` - a part none of whose pages
/// is committed yet - as `label`: a Browser names its cage, metadata and pools
/// once, at reservation, before anything lives there. darwin maps the part
/// again in place with the new tag (MAP_FIXED over its own inaccessible
/// reservation - never over a live page); Linux names the VMA once
/// (PR_SET_VMA_ANON_NAME; absent before Linux 5.17, as in PartitionAlloc) and
/// applies the label's huge-page advice. Best effort: a platform that cannot
/// label leaves the part as it was. Any thread.
pub inline fn labelAddressSpace(range: AddressRange, offset: usize, length: usize, label: AddressLabel) void {
    comptime gate(.address_space, "labelAddressSpace");
    return impl.labelAddressSpace(range, offset, length, label);
}

/// Make `[offset, offset + length)` of `range` readable and writable with its
/// memory accounted again: a part never committed, or one `decommitPages`
/// released (whose contents are then unspecified). Linux: one mprotect, never
/// MAP_FIXED over a live range (oss R24). darwin: mprotect, then
/// MADV_FREE_REUSE - without it a page decommitted with MADV_FREE_REUSABLE and
/// written again stays out of the task's footprint (oss R3, measured: 64 of 64
/// MiB missing), PartitionAlloc's RecommitSystemPages. `error.OutOfMemory`
/// when the OS will not commit (strict overcommit, RLIMIT_DATA). Any thread.
pub inline fn commitPages(range: AddressRange, offset: usize, length: usize) Error!void {
    comptime gate(.address_space, "commitPages");
    return impl.commitPages(range, offset, length);
}

/// Give the memory of `[offset, offset + length)` of `range` back to the OS,
/// keeping the pages reserved and accessible: the next touch reads zero
/// (Linux) or either zero or the old bytes (darwin - write whatever a freed
/// block must say before decommitting it). The part must be committed and
/// readable-and-writable throughout: darwin's MADV_FREE_REUSABLE fails with
/// EPERM on an inaccessible page or a range with one in it and releases
/// nothing, so a caller decommits BEFORE it protects (oss R3; PartitionAlloc
/// discards before it changes protection, "the opposite order resulted in PMF
/// regression on Mac"), and never across a super page it has not committed.
/// darwin: MADV_FREE_REUSABLE, falling back to MADV_DONTNEED when it fails
/// (PartitionAlloc: it "sometimes fails"); Linux: MADV_DONTNEED. An error when
/// the OS refused both. Any thread.
pub inline fn decommitPages(range: AddressRange, offset: usize, length: usize) Error!void {
    comptime gate(.address_space, "decommitPages");
    return impl.decommitPages(range, offset, length);
}

/// Set the access of `[offset, offset + length)` of `range`: the bug-finding
/// build's inaccessible freed spans and released Browsers. Contents are kept;
/// to release memory and make it inaccessible, `decommitPages` first, then
/// this. Any thread.
pub inline fn protectPages(range: AddressRange, offset: usize, length: usize, access: PageAccess) Error!void {
    comptime gate(.address_space, "protectPages");
    return impl.protectPages(range, offset, length, access);
}

/// Return the whole of `range` to the OS, once, at its owner's end. After it,
/// a stale pointer into the range faults until the OS hands the address to a
/// later reservation. Any thread.
pub inline fn releaseAddressSpace(range: AddressRange) void {
    comptime gate(.address_space, "releaseAddressSpace");
    return impl.releaseAddressSpace(range);
}

// ============================================================================
// 6.12 Remote debugging transport [devtools_transport]
// ============================================================================
//
// The Chrome DevTools Protocol's transport (src/devtools; CDP part 1,
// tmp/plans/cdp-part1-design.md 2.1): a TCP listener on the loopback interface
// only - Chrome's DevToolsHttpHandler binds 127.0.0.1 unless told otherwise
// (content/browser/devtools/devtools_http_handler.cc) and Crane never binds
// another address - its accepted connections, and the inherited pipe pair of
// Chrome's --remote-debugging-pipe (devtools_pipe_handler.cc: fd 3 reads, fd
// 4 writes). Blocking calls, made from the remote end's own threads, never
// from a Browser thread: a connection's reader blocks in `devtoolsRead`, its
// writer in `devtoolsWrite`, and `devtoolsShutdown` from another thread ends
// both on a socket (the connection's end); the acceptor and a pipe's reader
// and writer wait on their descriptor and a `DevtoolsWake` together, with no
// timeout, so an idle remote end makes no syscalls and the waker (the
// server's stop, the connection's end) ends the wait - Chrome's
// DevToolsHttpHandler waits on its IO thread's message loop, whose socket
// watcher wakes only for a connection or a quit task. Darwin and Linux:
// kit/posix. iOS has no remote debugging: kit/headless answers
// `error.NotSupported`.

/// A listening socket, OWNED until `devtoolsCloseListener`. `port` is the
/// port it listens on (the one asked for, or the one the OS chose for 0).
pub const DevtoolsListener = extern struct {
    handle: i64,
    port: u16,
};

/// One end of a byte stream - an accepted connection, or one direction of
/// an inherited pipe. OWNED until `devtoolsClose`.
pub const DevtoolsStream = extern struct {
    handle: i64,
};

/// The two inherited pipe ends of --remote-debugging-pipe.
pub const DevtoolsPipe = extern struct {
    read: DevtoolsStream,
    write: DevtoolsStream,
};

/// What ends a wait of `devtoolsAccept`, `devtoolsReadOrWake` or
/// `devtoolsWriteOrWake` from another
/// thread: once `devtoolsWake` was called on it, every wait on it returns at
/// once (it stays woken). OWNED until `devtoolsWakeClose`. Its descriptors
/// are the platform's.
pub const DevtoolsWake = extern struct {
    read: i64,
    write: i64,
};

/// A new wake, not woken.
pub inline fn devtoolsWakeNew() Error!DevtoolsWake {
    comptime gate(.devtools_transport, "devtoolsWakeNew");
    return impl.devtoolsWakeNew();
}

/// Wake every wait on `wake`, now and later. Any thread.
pub inline fn devtoolsWake(wake: DevtoolsWake) void {
    comptime gate(.devtools_transport, "devtoolsWake");
    return impl.devtoolsWake(wake);
}

/// Release `wake`. Nothing may be waiting on it.
pub inline fn devtoolsWakeClose(wake: DevtoolsWake) void {
    comptime gate(.devtools_transport, "devtoolsWakeClose");
    return impl.devtoolsWakeClose(wake);
}

/// Listen on 127.0.0.1:`port` (0: any free port). `error.Busy` when the
/// port is taken, `error.AccessDenied` when the OS refuses it.
pub inline fn devtoolsListen(port: u16) Error!DevtoolsListener {
    comptime gate(.devtools_transport, "devtoolsListen");
    return impl.devtoolsListen(port);
}

/// Wait for a connection on `listener`, with no timeout, until one comes or
/// `wake` is woken: null then (the caller is stopping). The connection is
/// OWNED by the caller.
pub inline fn devtoolsAccept(listener: DevtoolsListener, wake: DevtoolsWake) Error!?DevtoolsStream {
    comptime gate(.devtools_transport, "devtoolsAccept");
    return impl.devtoolsAccept(listener, wake);
}

/// Read what has arrived, at most `buffer.len` bytes, blocking until
/// something has. 0: the peer closed its end, or `devtoolsShutdown` ended
/// the read.
pub inline fn devtoolsRead(stream: DevtoolsStream, buffer: []u8) Error!usize {
    comptime gate(.devtools_transport, "devtoolsRead");
    return impl.devtoolsRead(stream, buffer);
}

/// `devtoolsRead`, waiting with no timeout until something arrives or
/// `wake` is woken: null then (the caller's connection was shut). The pipe's
/// reader needs it: `devtoolsShutdown` cannot end a read blocked on a pipe
/// (shutdown(2) is for sockets), so the connection's end wakes the reader
/// instead (Chrome's DevToolsPipeHandler never waits for its pipe reader:
/// devtools_pipe_handler.cc PipeIOBase::Shutdown).
pub inline fn devtoolsReadOrWake(stream: DevtoolsStream, buffer: []u8, wake: DevtoolsWake) Error!?usize {
    comptime gate(.devtools_transport, "devtoolsReadOrWake");
    return impl.devtoolsReadOrWake(stream, buffer, wake);
}

/// Write all of `bytes` (BORROWED), blocking until the OS has taken them.
/// `error.Io` when the peer has gone.
pub inline fn devtoolsWrite(stream: DevtoolsStream, bytes: Bytes) Error!void {
    comptime gate(.devtools_transport, "devtoolsWrite");
    return impl.devtoolsWrite(stream, bytes);
}

/// `devtoolsWrite` that never waits once `wake` is woken: false when it would
/// have to, and some of `bytes` may have gone then. For a pipe, whose client
/// may never read again (GitHub #1872): `devtoolsShutdown` ends a write blocked
/// on a socket, and nothing ends one blocked on a pipe.
pub inline fn devtoolsWriteOrWake(stream: DevtoolsStream, bytes: Bytes, wake: DevtoolsWake) Error!bool {
    comptime gate(.devtools_transport, "devtoolsWriteOrWake");
    return impl.devtoolsWriteOrWake(stream, bytes, wake);
}

/// End both directions of `stream` without releasing it: a read blocked in
/// another thread returns 0, a write fails. Any thread.
pub inline fn devtoolsShutdown(stream: DevtoolsStream) void {
    comptime gate(.devtools_transport, "devtoolsShutdown");
    return impl.devtoolsShutdown(stream);
}

/// Release `stream`. Nothing may be blocked on it.
pub inline fn devtoolsClose(stream: DevtoolsStream) void {
    comptime gate(.devtools_transport, "devtoolsClose");
    return impl.devtoolsClose(stream);
}

/// Stop listening and release `listener`. Nothing may be blocked on it.
pub inline fn devtoolsCloseListener(listener: DevtoolsListener) void {
    comptime gate(.devtools_transport, "devtoolsCloseListener");
    return impl.devtoolsCloseListener(listener);
}

/// Take the pipe pair the process inherited: `read_fd` to read the
/// client's messages from, `write_fd` to write to it (Chrome's 3 and 4).
/// `error.NotFound` when either descriptor is not open.
pub inline fn devtoolsOpenInheritedPipe(read_fd: i32, write_fd: i32) Error!DevtoolsPipe {
    comptime gate(.devtools_transport, "devtoolsOpenInheritedPipe");
    return impl.devtoolsOpenInheritedPipe(read_fd, write_fd);
}

/// An opaque TLS server configuration (certificate chain, private key, cipher
/// policy), OWNED until `devtoolsTlsServerClose`.
pub const DevtoolsTlsServer = opaque {};

/// One accepted TLS connection wrapping a `DevtoolsStream`, OWNED until
/// `devtoolsTlsClose`.
pub const DevtoolsTlsStream = opaque {};

/// Options for `devtoolsTlsServerNew`.
pub const DevtoolsTlsOptions = extern struct {
    /// Host-supplied PEM certificate (and optional chain). Empty: generate an
    /// ephemeral self-signed ECDSA P-256 X.509 v3 certificate for this server.
    cert_pem: Bytes = .empty,
    /// Host-supplied PEM private key (required when `cert_pem` is non-empty).
    key_pem: Bytes = .empty,
    /// Optional host/IP literal to include in the ephemeral certificate's SAN
    /// beside `localhost`, `127.0.0.1` and `::1`. Empty: `"localhost"`.
    common_name: Str = .empty,
};

/// Result of `devtoolsTlsServerNew`: the server handle and the leaf
/// certificate's raw DER SHA-256 fingerprint (for client pinning).
pub const DevtoolsTlsServerInfo = extern struct {
    handle: *DevtoolsTlsServer,
    cert_sha256: [32]u8,
};

/// Listen on `host`:`port` (`host` empty, `"localhost"`, `"127.0.0.1"` or
/// `"::1"` for loopback; any other IPv4/IPv6 literal such as `"0.0.0.0"` or a
/// LAN interface IP for non-loopback; non-IP hostnames are refused with
/// `error.AccessDenied` without DNS). `port` 0 picks any free port. Callers
/// binding a non-loopback address MUST wrap accepted connections in TLS.
pub inline fn devtoolsListenAddress(host: Str, port: u16) Error!DevtoolsListener {
    comptime gate(.devtools_transport, "devtoolsListenAddress");
    return impl.devtoolsListenAddress(host, port);
}

/// Create a TLS 1.2/1.3 server configuration with either host-supplied PEM
/// cert/key or an ephemeral self-signed ECDSA P-256 certificate, returning its
/// SHA-256 DER fingerprint. OWNED by the caller until `devtoolsTlsServerClose`.
pub inline fn devtoolsTlsServerNew(allocator: std.mem.Allocator, options: *const DevtoolsTlsOptions) Error!DevtoolsTlsServerInfo {
    comptime gate(.devtools_transport, "devtoolsTlsServerNew");
    return impl.devtoolsTlsServerNew(allocator, options);
}

/// Release a TLS server configuration. No active `DevtoolsTlsStream` may still
/// reference it.
pub inline fn devtoolsTlsServerClose(server: *DevtoolsTlsServer) void {
    comptime gate(.devtools_transport, "devtoolsTlsServerClose");
    return impl.devtoolsTlsServerClose(server);
}

/// Wrap an accepted TCP `stream` in TLS and run the server handshake, aborting
/// immediately (returning `null`) if `wake` is woken. The caller keeps
/// ownership of the underlying `stream` and closes it after `devtoolsTlsClose`.
pub inline fn devtoolsTlsAccept(allocator: std.mem.Allocator, server: *DevtoolsTlsServer, stream: DevtoolsStream, wake: DevtoolsWake) Error!?*DevtoolsTlsStream {
    comptime gate(.devtools_transport, "devtoolsTlsAccept");
    return impl.devtoolsTlsAccept(allocator, server, stream, wake);
}

/// Read decrypted bytes from `stream`, waiting until data arrives or `wake` is
/// woken (`null` then). Returns `0` on orderly peer close (`close_notify`/EOF).
pub inline fn devtoolsTlsRead(stream: *DevtoolsTlsStream, buffer: []u8, wake: DevtoolsWake) Error!?usize {
    comptime gate(.devtools_transport, "devtoolsTlsRead");
    return impl.devtoolsTlsRead(stream, buffer, wake);
}

/// Encrypt and write all of `bytes` to `stream`.
pub inline fn devtoolsTlsWrite(stream: *DevtoolsTlsStream, bytes: Bytes) Error!void {
    comptime gate(.devtools_transport, "devtoolsTlsWrite");
    return impl.devtoolsTlsWrite(stream, bytes);
}

/// Send TLS `close_notify` (best-effort) and release `stream`. Does not close
/// the underlying `DevtoolsStream`.
pub inline fn devtoolsTlsClose(stream: *DevtoolsTlsStream) void {
    comptime gate(.devtools_transport, "devtoolsTlsClose");
    return impl.devtoolsTlsClose(stream);
}

// ============================================================================
// 6.13 Processes for pages [page_processes]
// ============================================================================
//
// A page may run in a process of its own (GitHub #691): what ends that process -
// a fault of Crane's, the engine giving up, the system's memory killer - ends the
// page and nothing else. The browser starts it (`startPageProcess`) and the two
// talk over one stream of bytes in both directions (`PageChannel`; src/ipc says
// what stands in it). The system closes a process's end when the process ends,
// however it ends, so the other side always hears of it. Blocking calls, made
// from threads of the channel's own. Darwin and Linux: kit/posix. iOS allows a
// browser no children but through BrowserEngineKit, whose web content extension
// and its connection would stand behind these same operations: kit/headless
// answers `error.NotSupported`, and pages run in the one process.

/// One end of the stream of bytes between two processes, OWNED until
/// `pageChannelClose`.
pub const PageChannel = extern struct {
    handle: i64,
};

/// This very program's file (`holdOwnProgram`), OWNED until `letOwnProgramGo`. Below 0: none is held.
pub const OwnProgram = extern struct {
    handle: i64 = -1,
};

/// What `startPageProcess` starts. BORROWED for the call.
pub const PageProcessOptions = extern struct {
    /// The program's path; empty: this very program, the file that the process was
    /// started from.
    program: Str = .empty,
    /// Where `program` is empty: that file, where it is held.
    own: OwnProgram = .{},
    /// Its arguments, behind its name: few and short (what a page's process needs
    /// comes in the channel's first message).
    arguments: StrList = .{},
    /// Its end of its channel, BORROWED for the call: of a pair that the caller has made
    /// (`newPageChannelPair`) and may have written to. Below 0: a new pair's.
    channel: PageChannel = .{ .handle = -1 },
    /// It is to be copied, and has no page itself (`PageProcess.copier`). `error.NotSupported` where
    /// the platform copies none (`page_process_copies`).
    is_copied: bool = false,
};

/// A started process. Its `id` is the system's, OWNED until `waitPageProcess` has
/// answered; the browser's end of its channel is OWNED on its own.
pub const PageProcess = extern struct {
    id: i64,
    /// Below 0 where the caller gave the process its end.
    channel: PageChannel,
    /// Of one that `is_copied`: where `copyPageProcess` asks it. OWNED as the channel. Below 0: none.
    copier: PageChannel = .{ .handle = -1 },
};

/// How a process ended.
pub const PageProcessEnd = extern struct {
    how: How,
    /// The exit status, or the signal's number.
    code: i32,

    pub const How = enum(u8) { exited, signaled, unknown };
};

/// Start a process for a page: `options.program` with nothing of this process open
/// in it but its end of the channel and stderr (its stdin and stdout are empty: the
/// browser's are its clients'). `error.AccessDenied` or `error.NotFound` for a program that
/// cannot be started. Any thread.
pub inline fn startPageProcess(options: *const PageProcessOptions) Error!PageProcess {
    comptime gate(.page_processes, "startPageProcess");
    return impl.startPageProcess(options);
}

/// What `startDrivenBrowser` starts. BORROWED for the call.
pub const DrivenBrowserOptions = extern struct {
    /// The program's path. A name without a folder is the one that lies beside this very program.
    program: Str,
    /// Its arguments, behind its name.
    arguments: StrList = .{},
};

/// A browser that is a program of its own, and that this one drives (`crane --remote-debugging-pipe`).
pub const DrivenBrowser = extern struct {
    /// As `PageProcess.id`: OWNED until `waitPageProcess` has answered.
    id: i64,
    /// What it says on its pipe is read, and what it is to do is written. OWNED, each end: `devtoolsClose`.
    pipe: DevtoolsPipe,
    /// What it writes on stderr. OWNED.
    errors: DevtoolsStream,
};

/// Start a browser whose DevTools pipe is this program's: it reads descriptor 3 and writes descriptor 4, as
/// Chrome's `--remote-debugging-pipe` has them, its stdin and stdout are empty, and nothing else of this process is
/// open in it but what is marked for no program in particular (Linux). Its pipe ends when this process does, however that ends. `error.NotFound` or
/// `error.AccessDenied` for a program that cannot be started. Any thread.
pub inline fn startDrivenBrowser(options: *const DrivenBrowserOptions) Error!DrivenBrowser {
    comptime gate(.page_processes, "startDrivenBrowser");
    return impl.startDrivenBrowser(options);
}

/// Hold this program's own file, so that a page's process can be started from it for as long as this one
/// runs, though the file is replaced or deleted meanwhile, as an update does. A system that always finds the
/// file of a program that runs holds nothing. It is no error where it cannot be held: a start may fail then,
/// once there is another file, or none, where it was.
pub inline fn holdOwnProgram() OwnProgram {
    comptime gate(.page_processes, "holdOwnProgram");
    return impl.holdOwnProgram();
}

/// Let go of it, and of whatever the starts had to make of it. After the last one that it was given to.
pub inline fn letOwnProgramGo(own: OwnProgram) void {
    comptime gate(.page_processes, "letOwnProgramGo");
    return impl.letOwnProgramGo(own);
}

/// What there is for page's processes.
pub const PageProcessRoom = extern struct {
    /// Bytes of memory: the machine's, or the container's where that allows less.
    memory: u64,
    /// How many there can be by the system's limits for one user and for a container.
    processes: u32,
    /// How many threads all of them can have together, where it is threads that the system counts. The largest number: it does not.
    threads: u32 = std.math.maxInt(u32),
};

/// Read afresh: what others of the user's programs have of it is not taken away. Any thread.
pub inline fn pageProcessRoom() PageProcessRoom {
    comptime gate(.page_processes, "pageProcessRoom");
    return impl.pageProcessRoom();
}

/// What a page's process finds as it starts.
pub const InheritedPageChannel = extern struct {
    /// Its end of its channel, OWNED.
    channel: PageChannel,
    /// Where it is asked for copies, if it was started for them (`PageProcessOptions.is_copied`): it has
    /// no page itself. OWNED. Below 0: it was not.
    copier: PageChannel = .{ .handle = -1 },
};

/// In a process that `startPageProcess` started, once, before it starts any thread
/// or program. The terminal's signals are the browser's from here on: this process
/// does not hear them. `error.NotFound` in any other process.
pub inline fn inheritedPageChannel() Error!InheritedPageChannel {
    comptime gate(.page_processes, "inheritedPageChannel");
    return impl.inheritedPageChannel();
}

/// A process as the one behind `copier` is now, with `channel` (BORROWED for the call) for its end of
/// a channel of its own, and as if `startPageProcess` had started it: what that one has made is there,
/// in memory that the two share until one of them writes to it. Its id. It waits for the answer: any
/// thread that may, one at a time for each `copier`.
///
/// After an error `copier` gives none any more. `error.Io`: nobody has said whether there is a copy, for that one
/// went, or answered too late, and a copy that is there has the other end of `channel`. After any other
/// there is none, and `channel` is as it was: `error.Busy` from one with a thread that it does not know of
/// (`copyThisProcess`), `error.NotFound` where that one had gone before it was asked.
pub inline fn copyPageProcess(copier: PageChannel, channel: PageChannel) Error!i64 {
    comptime gate(.page_process_copies, "copyPageProcess");
    return impl.copyPageProcess(copier, channel);
}

/// Wait until a copy is asked for: its end of its channel, OWNED. An error: nobody asks any more.
pub inline fn waitForPageCopy(copier: PageChannel) Error!PageChannel {
    comptime gate(.page_process_copies, "waitForPageCopy");
    return impl.waitForPageCopy(copier);
}

/// This process a second time: true in the copy, which has the calling thread alone and
/// `channel` in the place of its own; false in this one, which goes on as it was. `threads`: how
/// many it has, the calling one among them, by what the caller knows. Those others stand still: they
/// hold no lock, and are in the middle of nothing, that the copy will need. `error.Busy` where there
/// is one more. What was drawn at random before is the same in both.
pub inline fn copyThisProcess(copier: PageChannel, channel: PageChannel, threads: u32) Error!bool {
    comptime gate(.page_process_copies, "copyThisProcess");
    return impl.copyThisProcess(copier, channel, threads);
}

/// Wait until process `id` has ended and let go of it: how it ended. Once for each
/// started process. It may block for as long as the process lives: a caller that
/// wants the end kills it first.
pub inline fn waitPageProcess(id: i64) PageProcessEnd {
    comptime gate(.page_processes, "waitPageProcess");
    return impl.waitPageProcess(id);
}

/// End process `id` at once, whatever it does (SIGKILL): nothing of it runs any
/// more. Before `waitPageProcess` has answered. Any thread.
pub inline fn killPageProcess(id: i64) void {
    comptime gate(.page_processes, "killPageProcess");
    return impl.killPageProcess(id);
}

/// Two joined ends in this one process, for a channel between two threads (a test's
/// two halves). Both OWNED.
pub inline fn newPageChannelPair() Error![2]PageChannel {
    comptime gate(.page_processes, "newPageChannelPair");
    return impl.newPageChannelPair();
}

/// Read what has arrived, at most `buffer.len` bytes, waiting until something has.
/// 0: the other end has gone, or `pageChannelShutdown` ended the read.
pub inline fn pageChannelRead(channel: PageChannel, buffer: []u8) Error!usize {
    comptime gate(.page_processes, "pageChannelRead");
    return impl.pageChannelRead(channel, buffer);
}

/// Write `head` and then `body`: how many bytes of the two together were taken. With
/// `waits` all of them, however long the other end takes to read; without it what
/// there is room for now, 0 too. `error.Io` when the other end has gone.
pub inline fn pageChannelWrite(channel: PageChannel, head: Bytes, body: Bytes, waits: bool) Error!usize {
    comptime gate(.page_processes, "pageChannelWrite");
    return impl.pageChannelWrite(channel, head, body, waits);
}

/// End both directions without letting go of the end: a read or a write that blocks
/// in another thread returns. Any thread.
pub inline fn pageChannelShutdown(channel: PageChannel) void {
    comptime gate(.page_processes, "pageChannelShutdown");
    return impl.pageChannelShutdown(channel);
}

/// Let go of the end. Nothing may be blocked on it.
pub inline fn pageChannelClose(channel: PageChannel) void {
    comptime gate(.page_processes, "pageChannelClose");
    return impl.pageChannelClose(channel);
}

// ============================================================================
// 7. Platform events
// ============================================================================

pub const PlatformEventKind = enum(u16) {
    screen_changed,
    online_changed,
    languages_changed,
    preferences_changed,
    visibility_changed,
    memory_pressure,
    permission_changed,
    media_devices_changed,
    capture_ended,
    capture_muted,
    notification_event,
    push_message,
    position,
    sensor_reading,
    orientation,
    device_event,
    /// `gamepads` has a new answer.
    gamepads_changed,
    battery_changed,
    idle_changed,
    pressure_changed,
    connection_changed,
    key_session_message,
    speech_event,
    virtual_keyboard_geometry,
    window_rect_changed,
};

pub const MemoryPressureLevel = enum(u8) { normal, warning, critical };

pub const NotificationAction = enum(u8) { click, close };

/// What the platform reports unasked. `kind` says which fields are set; the
/// rest are zero. BORROWED for `EventSink.post`.
pub const PlatformEvent = extern struct {
    kind: PlatformEventKind,
    tab: TabId = 0,
    /// online_changed, capture_muted: the new value.
    flag: bool = false,
    screen: ScreenInfo = std.mem.zeroes(ScreenInfo),
    preferences: UserPreferences = .{},
    visibility: Visibility = .visible,
    memory_pressure: MemoryPressureLevel = .normal,
    /// permission_changed.
    permission: PermissionDescriptor = .{ .name = .other },
    origin: Str = .{},
    top_level_origin: Str = .{},
    permission_state: PermissionState = .prompt,
    /// capture_ended, capture_muted.
    capture_source: ?*CaptureSource = null,
    /// notification_event.
    notification: NotificationId = .{ .id = 0 },
    notification_action: NotificationAction = .click,
    /// position.
    watch: WatchId = .{ .id = 0 },
    position: PositionResult = .{},
    /// sensor_reading.
    sensor: ?*SensorHandle = null,
    /// device_event.
    device: ?*DeviceHandle = null,
    /// window_rect_changed, virtual_keyboard_geometry.
    rect: Rect = .{},
    /// Readings, messages and payloads (sensor values, push data, key session
    /// messages, speech results, device input), BORROWED.
    data: Bytes = .{},
    /// A label for `data` (the event type of a device event, a speech event's
    /// name, a key session's message type).
    detail: Str = .{},
};

/// Crane's receiver for platform events, given to `createBrowserPlatform`.
pub const EventSink = extern struct {
    context: ?*anyopaque,
    /// Any thread. The event is BORROWED for the call; Crane copies it and
    /// queues the steps on the event loops that need it. Never runs script
    /// inside.
    post: *const fn (context: ?*anyopaque, event: *const PlatformEvent) callconv(.c) void,
};

// ============================================================================
// TRANSITIONAL: today's backends, re-exported so their callers keep importing
// `@import("platform")` while the protocol replaces them (the integrator's
// ruling for step 0, 2026-10-09). None of these is part of the contract: each
// goes with the recipes step named beside it, once its replacement is in place
// and tested (decision 15 as changed: nothing old is deleted before that). lint-platform counts every use
// as `platform.<name>` against its baseline, so today's callers are allowed
// and a new one fails. They are std-only except timer_backend, which reads the
// `clock` bridge - the facade's one import beyond its leaf set, until it goes.
// ============================================================================

/// Recipes step 2c (the event loop's wait; step 0 counted it dead).
pub const timer_backend = @import("timer_backend.zig");
/// Recipes step 11 (the clipboard).
pub const clipboard_backend = @import("clipboard_backend.zig");
pub const ClipboardBackend = clipboard_backend.ClipboardBackend;
pub const StubClipboardBackend = clipboard_backend.StubClipboardBackend;
pub const DeniedClipboardBackend = clipboard_backend.DeniedClipboardBackend;
pub const ClipboardFormat = clipboard_backend.ClipboardFormat;
pub const ClipboardItem = clipboard_backend.ClipboardItem;
pub const ClipboardResult = clipboard_backend.ClipboardResult;

// ============================================================================
// The contract, checked
// ============================================================================

comptime {
    @setEvalBranchQuota(200_000);
    checkPlatform(impl);
}

/// Every check the contract makes of a platform's `protocol` namespace: each
/// operation declared with exactly its type, and the declarations of contract
/// 1.3. A third-party platform (-Dplatform-module) is held to the same.
fn checkPlatform(comptime platform: type) void {
    const label = "platform `" ++ (if (@hasDecl(platform, "name")) platform.name else "?") ++ "` (platform_impl.protocol)";
    // 1.3: the declarations.
    for ([_][]const u8{ "name", "capabilities", "identity", "general_memory", "PlatformBrowserOptions" }) |required| {
        if (!@hasDecl(platform, required)) @compileError(label ++ " lacks `" ++ required ++ "` (docs/platform-protocol.md 1.3)");
    }
    if (@TypeOf(platform.name) != []const u8 and !isStringLiteral(@TypeOf(platform.name))) @compileError(label ++ ": `name` must be a []const u8");
    if (@TypeOf(platform.capabilities) != Capabilities) @compileError(label ++ ": `capabilities` must be a platform.Capabilities");
    if (@TypeOf(platform.identity) != Identity) @compileError(label ++ ": `identity` must be a platform.Identity");
    if (@TypeOf(platform.general_memory) != GeneralMemoryPolicy) @compileError(label ++ ": `general_memory` must be a platform.GeneralMemoryPolicy");
    checkBrowserOptions(label, platform.PlatformBrowserOptions);
    for (@typeInfo(@This()).@"struct".decl_names) |decl_name| {
        if (operationType(decl_name)) |expected| checkOperation(label, platform, decl_name, expected);
    }
}

/// The type of the operation of this name - every public inline function here
/// is one - or null for any other declaration.
fn operationType(comptime decl_name: []const u8) ?std.builtin.Type.Fn {
    const f = switch (@typeInfo(@TypeOf(@field(@This(), decl_name)))) {
        .@"fn" => |f| f,
        else => return null,
    };
    return if (f.attrs.@"callconv" == .@"inline") f else null;
}

/// The check of one operation, by its type: it compiles nothing of it. A
/// function, so a test can hold a platform of its own to it.
pub fn checkOperation(comptime label: []const u8, comptime platform: type, comptime operation: []const u8, comptime expected: std.builtin.Type.Fn) void {
    switch (conformance(platform, operation, expected)) {
        .matches => {},
        .missing => @compileError(label ++ " lacks protocol operation `" ++ operation ++ "`"),
        .not_a_function => @compileError(label ++ ": `" ++ operation ++ "` is not a function"),
        .mistyped => @compileError(label ++ ": `" ++ operation ++ "` is " ++
            @typeName(@TypeOf(@field(platform, operation))) ++ "; the protocol's signature is " ++ signatureText(expected)),
    }
}

/// Compiles every operation of the bound platform whole, for a stub that
/// nothing calls has to type-check too. The contract's own tests ask for it,
/// once for each platform (tests/platform/protocol_conformance_test.zig), and
/// no other program: what a program asks for here is in its code, and the
/// operations of a platform were seven eighths of the small test programs
/// that call none of them (GitHub #1937).
pub fn compileEveryOperation() void {
    comptime {
        @setEvalBranchQuota(200_000);
        for (@typeInfo(@This()).@"struct".decl_names) |decl_name| {
            if (operationType(decl_name) != null) _ = &@field(impl, decl_name);
        }
    }
}

fn isStringLiteral(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .one and @typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8,
        else => false,
    };
}

/// PlatformBrowserOptions: an extern struct whose every field has a default,
/// so `.{}` is valid.
fn checkBrowserOptions(comptime label: []const u8, comptime T: type) void {
    const info = switch (@typeInfo(T)) {
        .@"struct" => |s| s,
        else => @compileError(label ++ ": `PlatformBrowserOptions` must be an extern struct"),
    };
    if (info.layout != .@"extern") @compileError(label ++ ": `PlatformBrowserOptions` must be an extern struct (C-representable, contract 1.4)");
    for (info.field_names, info.field_attrs) |field_name, field_attrs| {
        if (field_attrs.default_value_ptr == null) @compileError(label ++ ": `PlatformBrowserOptions." ++ field_name ++ "` needs a default, so `.{}` is valid");
    }
}

/// How a platform's declaration of one operation compares with the
/// protocol's. A function the comptime check and tests/platform share, so the
/// comparison itself is unit-tested (a compile error cannot be a test's
/// expected outcome).
pub const Conformance = enum { matches, missing, not_a_function, mistyped };

/// Compare `platform`'s declaration `operation` with the protocol's type
/// `expected`: exactly the same parameter and return types, not generic.
pub fn conformance(comptime platform: type, comptime operation: []const u8, comptime expected: std.builtin.Type.Fn) Conformance {
    if (!@hasDecl(platform, operation)) return .missing;
    const actual = switch (@typeInfo(@TypeOf(@field(platform, operation)))) {
        .@"fn" => |f| f,
        else => return .not_a_function,
    };
    if (actual.is_generic or actual.return_type != expected.return_type or actual.param_types.len != expected.param_types.len) return .mistyped;
    for (actual.param_types, expected.param_types) |a, e| {
        if (a != e) return .mistyped;
    }
    return .matches;
}

fn signatureText(comptime f: std.builtin.Type.Fn) []const u8 {
    var text: []const u8 = "fn (";
    for (f.param_types, 0..) |p, i| text = text ++ (if (i == 0) "" else ", ") ++ @typeName(p.?);
    return text ++ ") " ++ @typeName(f.return_type.?);
}
