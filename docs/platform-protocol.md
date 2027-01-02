# The platform protocol

**Status: design, approved by the user's decisions of 2026-10-09; nothing is built yet.** When
`src/platform/protocol.zig` exists, its signatures and doc comments are the contract and this file
summarises it - it never overrides the code. How to move existing code onto the protocol is in
[platform-protocol-recipes.md](platform-protocol-recipes.md), in order. The survey it was designed
against (every OS and host touchpoint, file by file) is tmp/plans/platform-inventory.md, and the
reasoning and engine precedent behind it are tmp/plans/platform-protocol-design.md (both local
working documents). Why the seam is designed whole before anything migrates:
[the lesson](lessons/architecture-design-the-protocol-before-migrating.md).

Crane's platform is an adapter, as its JavaScript engine is (docs/engine-protocol.md). Everything
platform-specific - the OS services Crane needs on every target AND the capabilities a browser offers
pages (camera, clipboard, notifications, layout, ...) - is reached through one module, `platform`,
bound at build time to one platform implementation. Nothing else in src/ calls an OS API.

## 1. Shape

```
src/platform/protocol.zig            module "platform" - THE PROTOCOL
    const impl = @import("platform_impl").protocol;   bound by build.zig
    pub inline fn monotonicNow() Instant { return impl.monotonicNow(); }
    ... one forwarding function per operation; its signature is the contract
    comptime { conformance check }    every pub inline fn, exact types (engine_protocol.zig's check)

src/platform/adapters/darwin/        macOS and iOS (comptime os.tag branches inside)
src/platform/adapters/linux/         Linux
src/platform/adapters/testing/       the build machine's real OS services (darwin's or linux's)
                                     plus compiled-in test capabilities - what the WPT runner and
                                     the test tiers build with (section 9)
src/platform/kit/                    Crane's reusable implementations, one module per part, which
                                     any platform - built-in or third-party - may use:
    posix/      clocks, files, entropy, threads over libc
    curl/       the network: libcurl + BoringSSL (moved from src/fetch/network, src/websocket)
    sqlite/, memory_store/   storage engines (no LevelDB: the user's ruling 2026-11-21)
    crypto/     WebCrypto primitives: Zig std.crypto + mbedTLS
    headless/   every capability's "unsupported" answer, and the headless defaults
    memory_clipboard/   a per-Browser in-memory clipboard (darwin, linux and testing; D2)
    image_decoding/   built-in image decoders: PNG, BMP, GIF and ICO in Zig, JPEG, WebP, AVIF and SVG
                through image_codecs/ (pinned libjpeg-turbo with vector code of Crane's own,
                libwebp, dav1d, Expat + NanoSVG) - every built-in platform runs it (D1)
    image_decoding/   built-in image decoders: PNG, BMP and GIF in Zig, JPEG and SVG through
                image_codecs/ (pinned libjpeg-turbo with vector code of Crane's own, Expat +
                NanoSVG) - every built-in platform runs it (D1)
    image_decoding/   built-in image decoders: PNG, BMP and GIF in Zig, JPEG, WebP and SVG through
                image_codecs/ (pinned libjpeg-turbo, libwebp, Expat + NanoSVG) - every built-in
                platform runs it (D1)
    sfnt/       web fonts in Zig: Crane's sanitizer (OTS's checks) and reader for sfnt,
                collections, WOFF and WOFF2 - every built-in platform runs it (decision 20)
    inflate/    a zlib inflater (image_decoding/png.zig's image data, WOFF's tables)
    image_encoding/   the built-in image encoders: PNG in Zig, JPEG and WebP over kit/image_codecs - every
                built-in platform runs it (the integrator, 2026-11-12, D1's pattern)
```

The kit is also every platform's static fallback: where a platform links a system library for a
capability (section 10, the link plans), the kit's implementation is what it compiles instead when the
system library is missing, does not do what Crane needs, or is not trusted - and a platform may carry
both and choose at build time.

**The adapter chooses, per capability, between built-in kit code and linking out to the OS** (the
user, 2026-11-09 21:09 UTC: "our default platform for running wpt should get its own implementation
of these things, similar to how we've done it for other platform specific needs for running wpt. The
platform itself that is compiled in will decide if these features are built within the platform or
dynamically link out to existing capabilities on the platform. For example, the clipboard too.").
Crane's default platforms, darwin and linux - what Crane's own browser (the release console) and the
production WPT runner compile in - therefore carry built-in implementations of the capabilities every
browser ships: image decoding through kit/image_decoding (D1), image encoding through
kit/image_encoding (PNG, which HTML requires, JPEG and WebP) and the clipboard through kit/memory_clipboard per
Browser (D2), as the testing platform does. Linking one out to the OS
(ImageIO, the system pasteboard) is that adapter's later choice, made in its link plan (section 10).

- Consumers write `const platform = @import("platform");` and call `platform.op(...)`. Dispatch is
  static: each operation is a `pub inline fn` whose body calls the bound implementation's function of
  the same name, so a call site compiles to a direct call. No table, no optional unwrap, no run-time
  host object.
- **Every `pub inline fn` in protocol.zig is an operation.** A comptime block checks that the bound
  implementation declares each one with exactly the protocol's parameter and return types (not
  generic) - a missing or mis-typed operation is a compile error naming it, whether or not anything
  calls it (docs/lessons/architecture-a-forwarding-facade-checks-only-what-gets-called.md). It also
  requires the declarations of section 1.3. Helpers built over operations (`monotonicMillis`,
  `Stopwatch`) are plain `pub fn`s. The contract's own tests compile the implementation's functions
  whole, once for each platform, so a stub nothing calls still type-checks; a program has the code of
  what it calls and no more.
- **`platform` is a leaf.** The facade imports only std, `platform_impl` and `platform_options` - the
  binding's -Dplatform-* choices, a module of each graph's own, since two graphs in one invocation
  differ in them (corrected in step 0: this said `build_options`, which every graph shares). Until
  the facade's TRANSITIONAL section goes (today's media, timer and clipboard backends, re-exported
  so their callers keep importing `platform`; each names the recipes step that removes it) it also
  imports the `clock` bridge. Its
  types are its own (Instant, HttpRequest, PermissionDescriptor, ...): fetch, storage, webcrypto,
  html and the impls convert at their edge. That is what lets fetch, storage, cookiestore, infra,
  hr_time, dom, html, impls, runtime, websocket, webcrypto, browser and the engine adapter all import
  it without a cycle. An implementation imports std, the facade, the kit parts it uses, and its C
  libraries and OS frameworks.

### 1.1 Choosing the platform

| Option | Meaning |
|---|---|
| `-Dplatform=darwin` / `linux` / `testing` | a built-in platform. Default: from the target (`darwin` for macOS and iOS, `linux` for Linux) |
| `-Dplatform-module=<path>` | (`-Dplatform=external` is implied) a THIRD-PARTY platform: the root file of an implementation that lives outside Crane (a Windows port, a console, an embedded board). build.zig makes it the `platform_impl` module, gives it the `platform` facade and the kit modules to import, and the same conformance check holds it to the contract. A package dependency can supply the path |
| `-Dplatform-without=<capability>,...` | compile capabilities OUT (section 5): each named capability reads `.unsupported` whatever the platform declares, so neither Crane's feature code nor the platform's implementation of it is in the binary, and the system library it would link is not linked |
| `-Dplatform-static=<item>,...` | compile the kit's static implementation for the named link-plan items instead of linking the system library (section 10); `all` for a fully static build |

The JavaScript engine is chosen the same way (`-Dengine=`), and the two are independent.

**Each artifact is built against its own platform.** build.zig builds its module graph through one
function per platform, so one invocation can build the library, the CLI and the iOS build against the
target's platform and the WPT runner and the test tiers against `testing`. Each artifact is already its
own compile, so this costs no extra analysis; within one compile every file belongs to one module, as
Zig requires (docs/lessons/architecture-a-module-bound-twice-cannot-share-a-compile.md).

### 1.2 Third-party platforms

The protocol is a public contract. An outside implementation is a Zig module whose root declares
`pub const protocol` - a namespace holding every operation and the declarations of 1.3 - and is
selected with `-Dplatform-module`. It
may reuse any kit part - a Windows platform would typically write its own clocks, files, threads and
system clipboard and take kit/curl for the network, kit/sqlite for storage, kit/crypto for WebCrypto
and kit/headless for every capability it does not implement yet. Kit parts are separate modules, each
linking only its own C library, so a platform that does not use kit/curl does not link libcurl.

Rules for any platform: types crossing the protocol are the facade's; a capability is declared
`.native`, `.emulated` (with its deviations listed at the constant) or `.unsupported`; every operation
of an `.unsupported` capability still exists with its exact type and gives the spec's unsupported
answer (kit/headless has them all, to alias); and web-visible behaviour must not depend on the
platform beyond what a capability declares (storage and crypto especially: sections 6.6, 6.8).

### 1.3 What every platform's `protocol` namespace declares

| Declaration | Type | Meaning |
|---|---|---|
| `protocol` | namespace | every operation of section 6, by name |
| `name` | `[]const u8` | for messages ("darwin", "testing") |
| `capabilities` | `platform.Capabilities` | section 5 |
| `identity` | `platform.Identity` | comptime identity constants (6.1) |
| `general_memory` | `platform.GeneralMemoryPolicy` | who supplies a Browser's general memory at build time (`.crane_pools` or `.platform_allocator`; not a `Support` tri-state) |
| `PlatformBrowserOptions` | `extern struct`, every field defaulted (so `.{}` is valid) | the platform's own per-Browser options (3.2): the testing platform's fake devices, prompt policy and console sink |

The facade also re-exports the bound implementation as `platform.adapter`, for surfaces only one
platform has (the testing platform's control surface, section 9). Code that uses it compiles on that
platform only, so only tests/ may use it; the lint counts `platform.adapter` anywhere else.

### 1.4 C compatibility

Decision 4 puts the C API last, so everything that crosses the protocol is C-representable from the
first step: records are `extern struct`s, enums have explicit integer tags, strings and byte runs are
`Str` / `Bytes` (pointer and length), callbacks are `callconv(.c)` function pointers with a context
pointer, and `Reply(T)` (section 4) is an extern struct. Zig error unions and slices appear only at
the Zig surface, each with a mechanical C form (a status code; pointer and length). The C API is then
a thin export (include/crane.h), not a second design.

## 2. Types and ownership

The types are the ownership rule, as in the engine protocol.

| Type | Meaning |
|---|---|
| `Instant` | `extern struct { ns: u64 }` on the monotonic clock, arbitrary origin. HR-Time 2.1's monotonic clock. |
| `WallTime` | `extern struct { ns_since_epoch: i64 }`, the wall clock; it jumps. HR-Time 2.1's wall clock. |
| `LocalDateTime` | `extern struct { year: i32, month: u8, day: u8, hour: u8, minute: u8, second: u8 }`, local Gregorian fields; month and day are one-based, hour is 0–23. |
| `Str`, `Bytes` | Pointer and length. BORROWED for the call unless an operation says it returns one OWNED (then allocated with the allocator passed in). |
| `Error` | `error{ OutOfMemory, NotSupported, AccessDenied, NotFound, AlreadyExists, NoSpace, Io, Canceled, Busy }` for operations that can fail. `NotSupported` only from an operation whose capability is `.unsupported`. Network failures are `HttpError` (6.7), storage failures `StoreError` (6.6), crypto failures `CryptoError` (6.8). |
| `BrowserPlatform` | Opaque per-Browser platform state (section 3). OWNED by the Browser: `createBrowserPlatform` / `destroyBrowserPlatform`. Every per-Browser operation takes it first. |
| `Requester` | Who asks, BORROWED for the call: `request_id: RequestId`, `tab: TabId`, `frame: FrameId`, `origin` and `top_level_origin` (serialized - the permission key's inputs, Permissions 3.2), `secure_context`, `transient_activation`. No realm or engine value crosses. |
| `TabId` | `u64`: a top-level traversable (a tab) of a Browser, named by its top-level browsing context's id - the id the host lists (`Browser.traversableIds`) and keeps for the tab's life (the integrator's ruling B, 2026-11-21, lane life1). `0` means every top-level traversable of the Browser: an operation asked about tab 0 answers for all of them, and an event posted for tab 0 applies to each (a platform that tracks no tabs, as the headless ones, posts 0). Operations and events that name a tab: `systemVisibility`, `displayRefreshInterval`, `windowRect`/`requestWindowRect`, `cssEnvironmentVariable`, `visibility_changed`, `window_rect_changed`; the DOM providers that still pass 0 are listed where they do. |
| `RequestId` | `u64`, unique per Browser; names a pending request for `cancelRequest`. |
| `Reply(T)` | One asynchronous answer (section 4). OWNED by the platform from the call until it calls exactly one of `deliver` / `drop`. |
| `EventSink` | Crane's receiver for what the platform reports unasked (section 7); given to `createBrowserPlatform`, BORROWED by the platform until `destroyBrowserPlatform` returns. |
| `EventLoopPort` | One event loop's OS side - its sockets, its wait, its wake (6.7). OWNED by the event loop; used on its thread only, except `wakeEventLoopPort`. |
| `Transfer` | OWNED by its port until its client's last callback or a cancel. |
| `WebSocket` | OWNED by its caller until `releaseWebSocket`; polled on the requesting agent by its existing owned timer. |
| `Store`, `StoreTransaction`, `StoreCursor` | Storage engine handles (6.6), OWNED until closed / committed or aborted / closed. |
| `MediaDecoder`, `Codec`, `CaptureSource`, `AudioOutput`, `DeviceHandle`, `SensorHandle` | Capability objects, OWNED by Crane from a successful open until its close call. |
| `FileToken` | A file the user picked (6.10.3), OWNED until `releasePickedFile`. |
| `Thread` | OWNED by the spawner until `joinThread` or `detachThread`. |
| `SignalStack` | OWNED by the thread that attached it until `detachSignalStack`; handle 0: none was made. |
| Returned slices | Allocated with the allocator the caller passed; the caller's. |

## 3. Per-Browser state

Capabilities are compiled in (decision 3), so there is no run-time host object. What differs between
two Browsers in one process is DATA, held by the platform per Browser:

```zig
pub inline fn createBrowserPlatform(allocator: Allocator, options: *const BrowserOptions, events: EventSink) Error!*BrowserPlatform
pub inline fn destroyBrowserPlatform(browser: *BrowserPlatform) void
```

### 3.1 BrowserOptions (the protocol's)

| Field | Meaning |
|---|---|
| `profile_dir: ?Str` | Where the Browser's stores live. Null: in memory, nothing written to disk (decision 12; docs/instances.md). The CLI and the console pass `--user-data-dir` here, and null without it; `defaultDataDirectory(name)` is the per-channel default a host may choose. |
| `user_agent: Str` | Empty: the platform's default (from `identity`). |
| `preferred_languages: ?[]const Str` | Null: the platform's (OS) preference list. |
| `proxy: ?ProxyConfig` | Explicit proxies only for 0.1 (docs/instances.md). |
| `extra_trust_anchors_pem: Bytes` | Added to the platform's trust store (the WPT runner's cacert.pem). |
| `preferences: UserPreferences` | The user's preferences (Media Queries 5 section 12) that `userPreferences` (6.10.4) answers: the embedder's, never read from the OS (main's ruling icon2-1, 2026-11-29). Default `.{}`: light, no-preference, no forced colors, on every OS - what headless Chrome answers on Linux. BrowserConfig.preferences and the C ABI's `color_scheme` set it; CDP Emulation.setEmulatedMedia overrides it per tab. |
| `watches_memory: bool` | Whether the platform watches the system's memory for this Browser and posts `memory_pressure` (section 7). False: its host tells it, as the browser's process tells its pages that are processes of their own (6.13), so that one thread watches for all of them. Default: true. |
| `platform: PlatformBrowserOptions` | The platform's own options (3.2). |

### 3.2 The platform's own options

Each platform declares `PlatformBrowserOptions` (section 1.3), which the facade re-exports under the same name.
Examples: the testing platform's fake capture devices, its prompt policy and its console sink
(section 9). darwin needs none for its UI - it uses the OS's own permission system and native system UI
over the app's key window (6.10, section 8) - and no app callbacks are required. A host built for one
platform sets that platform's fields; code meant for every platform leaves the field at `.{}`.

Per-Browser differences are options and state only. Implementations do not mix in one process, and
state the OS owns is the OS's: darwin's permission decisions are per app, shared by every Browser in
the process (section 8).

### 3.3 What the BrowserPlatform holds

The network context (DNS cache, connections, TLS sessions, proxy, trust - today process-global:
src/fetch/network/curl_backend.zig:46-55, connection_pool.zig:635, backend.zig:85), the profile's
stores, the in-memory clipboard (every built-in platform's today: kit/memory_clipboard), the testing platform's
per-Browser fake state, and the platform's observers (screen, network reachability, memory pressure)
that report through the EventSink.

Crane holds the Browser's BrowserPlatform as part of the Browser (BrowserScope, docs/instances.md
rule 2); a realm reaches it through `realm.browser_scope`. Built so far: Browser.init
creates it and Browser.deinit destroys it, as a supplement of the scope that
`html.platform_state.of(realm)` reads (src/html/platform_state.zig). Its EventSink is the Browser's
receiver (src/browser/platform_events.zig, a supplement of the scope made before the platform state, so
that it ends after it); one event is delivered so far, memory pressure (section 7). An observer starts
when the BrowserPlatform is made and has stopped when `destroyBrowserPlatform` returns: nothing is
posted after it (kit/browser_state calls the platform's `Extra.start` and, first in destroy,
`Extra.deinit`). A worker realm carries its creator's scope,
so a worker's requests use its Browser's BrowserPlatform.

## 4. Threads and asynchronous results

- **OS operations** may be called from any thread unless the operation says otherwise.
- **Per-Browser operations** are called on the thread of the agent that needs them: the Browser's
  thread for a window, frame or popup; a worker's own thread for a worker (decision 17). They return
  promptly. Where an OS API must run on a main queue (UIKit, AppKit, AVFoundation, UIPasteboard), the
  platform hops there itself and answers through the Reply.
- **An asynchronous operation takes a `Reply(T)`:**

```zig
pub fn Reply(comptime T: type) type {
    return extern struct {
        context: *anyopaque,
        /// The value is BORROWED for the call; Crane copies what it keeps.
        deliver: *const fn (context: *anyopaque, value: *const T) callconv(.c) void,
        /// No answer: canceled, or the platform cannot answer. Crane takes the spec's failure path.
        drop: *const fn (context: *anyopaque) callconv(.c) void,
    };
}
```

  The platform calls exactly one of `deliver` and `drop`, once, from any thread, at any time after
  the call - before the operation returns included. Crane never runs the request's steps inside
  either: both post a task to the requesting agent's event loop (its `runtime.TaskSink`, which wakes
  the loop's port). The task checks that the realm still has an engine and the request is still live
  before it runs the spec's steps (resolve, or the spec's rejection on drop), as Blink drops a result
  whose context is destroyed.
- **Cancellation.** When a realm ends with requests pending, Crane marks them dead and calls
  `cancelRequest(browser, id)` - a hint (take a prompt down, stop a camera). The platform still
  completes the Reply; a completion for a dead request only frees. The same at the Browser's end: a
  pending request's record outlives its Browser until the platform completes it, so a platform must
  complete or drop every Reply it was given.
- **A Reply's context may outlive its Browser** (GH #396). A caller that waits for its Reply (a
  futex, a pause until the answer) holds its context for the whole request. Every other caller hands
  the platform a `PlatformReplyLink` (src/html/platform_reply_link.zig) as the context: allocated from
  the Browser's HOST allocator, holding the Browser-side state that takes the answer weakly (detached
  at that state's end), run once, freed by the last of its two references. So **the embedder's host
  allocator - the one it passed to Browser.init - must outlive every platform Reply still
  outstanding**: a platform that completes a Reply after the Browser's end frees the link through it.
  A completion after the Browser's end touches nothing else of the Browser. Pinned by
  tests/html/dialog396_*_test.zig (dialogs, geolocation, the clipboard: delivered and dropped after
  the end). When a host answers a simple dialog the platform still shows, Crane calls `cancelRequest`
  for it (Chromium's JavaScriptDialogManager::CancelDialogs).
- **Synchronous spec steps over asynchronous platforms.** HTML's simple dialogs "pause until the user
  responds" (HTML 8.9.1, confirm step 7). Crane pauses by waiting on the agent's EventLoopPort without
  running that agent's tasks until the Reply arrives; the platform answers from the OS main queue
  while the agent's thread waits.

This is the dropped-end rule (docs/lessons/architecture-a-callback-the-engine-may-never-make-needs-a-dropped-end.md)
and the liveness rule (docs/lessons/architecture-native-owner-liveness-differs-from-realm-callability.md).

## 5. Capabilities

`platform.capabilities` is a comptime struct of `Support`: `.native` (the platform does it),
`.emulated` (built on what the platform has, with deviations listed at its constant), `.unsupported`
(the spec's unsupported path). It is the platform's declaration, with every capability named in
`-Dplatform-without` forced to `.unsupported`.

A gated operation names its capability once, in its body; calling it outside a check is a compile
error that says how to write it:

```zig
if (platform.capabilities.camera != .unsupported) {
    platform.openCaptureSource(browser, &requester, &request, reply);
} else {
    // Media Capture and Streams: no device - getUserMedia rejects with NotFoundError.
}
```

So **an unsupported capability compiles out on both sides**: Crane's feature code for it is in a
branch the compiler drops, and the platform's implementation is never referenced. A capability
answers its spec's unsupported path in every build that lacks it - the binary is smaller, never
different in kind. kit/headless implements every gated operation's unsupported answer, so a platform
aliases those until it implements one (`pub const openCaptureSource = headless.openCaptureSource;`).

Required of every platform (no capability): clocks, randomness, threads, files, the storage engine
(kit/memory_store at least), the crypto primitives (kit/crypto at least), the network, screen and
system state (defaults allowed), console output.

| Capability | darwin | linux | testing | Unsupported path |
|---|---|---|---|---|
| `persistent_storage` | native | native | native | stores in memory; StorageManager.persisted() false (Storage 5) |
| `file_urls` | native on macOS, unsupported on iOS (sandbox) | native | native | Fetch 4.3 scheme fetch "file": network error |
| `system_trust_store` | native on macOS: the trust settings domains' anchors and denials through Security.framework, read as Chrome and Firefox read them (not SecTrust: [ruling tls1-5], 6.7); unsupported on iOS, which has no trust settings API (decision 6 open there) | emulated (the distribution's CA bundle, which carries update-ca-certificates' and update-ca-trust's local roots: no revocation, no NSS database) | emulated (the host's bundle, or a test's fake trust settings per Browser: `platform.adapter.setTrustStore`) | only `extra_trust_anchors_pem` trusted |
| `http2` / `http3` | native when built with nghttp2 / unsupported | same | same | HTTP-network fetch step 8.3: an HTTP/2-only request is a network error / HTTP/1.1 and 2 only |
| `brotli` | native (kit/brotli) | native (same) | native (same) | CompressionStream/DecompressionStream reject "brotli"; the static HTTP backend does not advertise or decode br |
| `deflate_decoding` | native (the zlib build.zig.zon pins, linked by the bundled libcurl); unsupported with -Dsystem-curl | same | same | Fetch's gzip and deflate content codings decode with Zig's std.compress.flate (slower: 1.317x the instructions on a 1 MB body) |
| `thread_qos` | native | unsupported | as its host OS | default priority |
| `resident_memory` | native | native | native | diagnostics report nothing |
| `page_processes` | native on macOS, unsupported on iOS (6.13) | native | native | every page runs in the browser's one process: `--process-per-tab` is refused, and nobody sees another difference. `-Dplatform-without=page_processes` builds Crane so on any platform (GitHub #2149) |
| `page_process_copies` | unsupported | native with glibc, but where threads are checked | as linux, on Linux | a page's process is the program started once more, and holds what it makes at its start for itself. Taken out with `page_processes` |
| `address_space` | native (kit/posix: VM tags, MADV_FREE_REUSABLE / REUSE) | native (kit/posix: VMA names, MADV_NOHUGEPAGE on the node cage) | native (the host OS's) | no Browser heap: `Browser.init` fails with NotSupported (6.11); no page sees the difference |
| `layout` | unsupported (headless) | unsupported | unsupported (headless) | CSSOM View with no layout box: zero boxes, no hit (6.9) |
| `os_permissions` | native: the OS permission system, per app (section 8) | unsupported (no OS permission system: Crane's store and the platform's policy) | emulated (Crane's store; scripted policy, section 9) | a request in the prompt state is denied |
| `simple_dialogs` | native: system alerts over the key window (NSAlert; UIAlertController), the unsupported path with no window | unsupported | native (dismiss) | HTML 8.9.1 "cannot show simple dialogs" |
| `printing` | unsupported | unsupported | native (no output) | printing steps end without output |
| `file_picker` | native: NSOpenPanel / NSSavePanel; UIDocumentPickerViewController, PHPickerViewController - over the key window, the unsupported path with no window | unsupported | native (testdriver queue) | no files chosen (`cancel`) |
| `windows` | native | native | native | every popup allowed; rects ignored |
| `media_decoding` | native: kit/media_decoding (WAV linear PCM), built in (D4, the user 2026-11-09); AVFoundation if the adapter links out later | native: kit/media_decoding, built in (D4); GStreamer/FFmpeg if the adapter links out later | native: kit/media_decoding | canPlayType "" |
| `pdf_viewer` | native: HTML's "PDF viewer supported" (the user 2026-11-14) - a PDF in a navigable is the inline PDF viewer document Crane makes (opaque origin, a full-size embed); Crane never parses the PDF, drawing it is the renderer's (6.9) | native (same) | native (same) | HTML "PDF viewer supported" false: pdfViewerEnabled false, navigator.plugins / mimeTypes empty, a PDF navigation is handed off to external software (a download) |
| `downloads` | native: the files of 6.5 that are written a piece at a time (GitHub #707) | native (same) | native (same) | HTML "handle as a download": the request is made (download the hyperlink steps 9-10), then the download is canceled by the user agent (step 5.2) - nothing is saved. Where it is supported a client or the host still says whether a download is kept, and where (html.downloads.Store) |
| `font_decoding` | native (CoreText after kit/sfnt, decision 20) | native (kit/sfnt; fontconfig loaded at run time for installed faces) | native (kit/sfnt; fixed installed faces) | no web font loads (CSS Font Loading 2.2 step 5.2's failure); no face has metrics, so cap/rcap/ex/ch/ic take CSS Values 4's fallbacks; the system font keywords take CSS Fonts 4 2.7's initial values |
| `font_fallback` | native (CoreText's order, its files mapped by kit/font_files) | native (kit/font_files: the directories of fonts) | emulated: asked, and has none | a character that neither the page's own fonts nor the renderer's have is an empty frame, and as wide as a letter usually is |
| `image_decoding` | native: kit/image_decoding (PNG, BMP, GIF, ICO; vendored JPEG, WebP, AVIF and SVG), built in (D1, the user 2026-11-09); ImageIO (decision 19) if the adapter links out later | native: kit/image_decoding, built in (D1); the system libpng, libjpeg-turbo, libwebp, libavif if the adapter links out later | native: kit/image_decoding | every image is broken: "update the image data" fires error |
| `image_encoding` | native: kit/image_encoding (PNG, JPEG, WebP), built in (the integrator 2026-11-12, D1's pattern); ImageIO (CGImageDestination) if the adapter links out later | native: kit/image_encoding, built in; libpng if the adapter links out later | native: kit/image_encoding | every serialization of a bitmap as a file is null (HTML 4.12.5.5's encoder error): toDataURL "data:,", toBlob's callback gets null |
| `webcodecs`, `media_capabilities`, `encrypted_media` | unsupported | unsupported | unsupported | NotSupportedError |
| `camera`, `microphone` | unsupported until built (AVFoundation) | unsupported | native (fake devices) | enumerateDevices() empty; getUserMedia NotFoundError |
| `screen_capture` | unsupported | unsupported | unsupported | getDisplayMedia NotAllowedError |
| `audio_output` | unsupported until built | unsupported | native (silent sink) | no output device |
| `speech_synthesis`, `speech_recognition` | unsupported | unsupported | unsupported | no voices; recognition "service-not-allowed" |
| `clipboard` | emulated: kit/memory_clipboard per Browser, built in (D2, the user 2026-11-09), as headless Chrome's; native NSPasteboard / UIPasteboard (decision 8) if the adapter links out later | emulated: kit/memory_clipboard per Browser, built in (D2); native with a display (X11/Wayland) if the adapter links out later | emulated (in-memory per Browser) | Clipboard API read/write reject NotAllowedError |
| `notifications` | unsupported until built (UserNotifications) | unsupported | native (recorded) | never shown; permission "denied" |
| `push`, `background_sync`, `background_fetch` | unsupported | unsupported | unsupported | the API's no-service rejection |
| `geolocation` | unsupported until built (CoreLocation) | unsupported | emulated: a per-Browser scripted source (src/platform/adapters/testing/protocol.zig) that answers POSITION_UNAVAILABLE until a test scripts a position with `platform.adapter.setGeolocationMode` (and, optionally, a governed permission state with `setGeolocationPermission`); the CDP / MCP emulation override (HTML geolocation 12, `setEmulatedPositionData`) is read before any platform is asked and applies on every platform | POSITION_UNAVAILABLE |
| `sensors` (per type), `device_orientation` | unsupported | unsupported | unsupported | NotReadableError / no events |
| `usb`, `hid`, `serial`, `bluetooth`, `nfc`, `midi` | unsupported | unsupported | unsupported | no device chosen (NotFoundError) |
| `gamepad` | emulated: the gamepads that the embedder supplies (kit/browser_state; GitHub #276); none of the system's own (GameController) | emulated (same; no evdev) | emulated (same: a test is the embedder) | no gamepads |
| `payment`, `webauthn`, `identity_credentials`, `share`, `contacts` | unsupported | unsupported | unsupported | the API's rejection (NotSupportedError / NotAllowedError / AbortError) |
| `fullscreen`, `pointer_lock`, `keyboard_lock`, `wake_lock` | unsupported | unsupported | unsupported | the request fails as its spec says (TypeError, pointerlockerror, NotAllowedError) |
| `idle_detection`, `battery`, `vibration`, `badging`, `eyedropper`, `local_fonts`, `keyboard_map`, `screen_details`, `presentation`, `remote_playback`, `picture_in_picture`, `media_session`, `network_information`, `compute_pressure`, `device_posture`, `virtual_keyboard`, `protocol_handlers` | unsupported | unsupported | unsupported | each spec's default or rejection (6.10) |

"Unsupported until built" means the darwin platform declares `.unsupported` and aliases kit/headless
today; a lane that implements the capability flips the constant.

## 6. Operations

`src/platform/protocol.zig` groups them; each group names the spec it follows. "any" = any thread;
"agent" = the requesting agent's thread (section 4); [x] = gated on capability x.

### 6.1 Process and identity

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `initializeBeforeThreadCreation` | `() void` | first in a host's `main`, before any thread | Beside `attachSignalStack` and before engine.initializeBeforeThreadCreation, whose platform starts the engine's workers; the test runner's process start too. What a thread takes when it first runs: kit/posix on glibc gives the C library's allocator two arenas every thread shares, behind each thread's own tcache (`mallopt(M_ARENA_MAX, 2)`), as the browsers' threads share PartitionAlloc's root or mozjemalloc's default arena (two, not one: glibc's tcache is too small to keep a worker's isolate start from waiting on the main thread; ruling retain1-6); set later it left the arenas V8's workers made as they started (lane retain1, queue 104). Chromium's place for the same: ContentMainRunnerImpl::Initialize calls PartitionAllocSupport::ReconfigureEarlyish. Nothing elsewhere. On every system with kit/posix a standard stream that the program was started without is `/dev/null` from here on, before a file of its own gets the number. |
| `initializePlatform` | `(options: *const PlatformOptions) Error!void` | once, before any Browser | crane.Process calls it. Holds what is truly per process: curl_global_init, the process Io and its SIGIO/SIGPIPE dispositions (src/platform/host.zig:32-39). `without_pages`: the pages are processes of their own; kit/posix on glibc gives the allocator one arena for all threads then, so that `releaseFreeMemory` returns what any of them has freed. |
| `deinitializePlatform` | `() void` | at process end | |
| `endProcess` | `(code: u8) noreturn` | any | The process ends at once, wherever its threads are: no destructor, no exit handler, no buffer written; the system takes its memory back. A program's own `main` calls it once what outlives the process is written (tools/crane.zig, GitHub #1106); a library never does. kit/posix: `_exit(2)`. |
| `identity` | `pub const identity: Identity` | - | comptime: `navigator_platform`, `ua_os_token`, `oscpu`, `native_line_ending` (File API), `path_separator`, `storage_engine`. HTML 8.10.1.1 Client identification. |
| `defaultDataDirectory` | `(allocator, DataDirectoryName) Error!?[]u8` | any | A host's default profile root, OWNED, named per release channel so a nightly never opens a release's profile (tools/crane_channel.zig: macOS ~/Library/Application Support/Crane or Crane Nightly; Linux $XDG_DATA_HOME/crane or crane-nightly; null on iOS - the app passes its container). |
| `defaultLogDirectory` | `(allocator, DataDirectoryName) Error!?[]u8` | any | A host's directory for its own logs, OWNED, per release channel: macOS ~/Library/Logs/Crane or Crane Nightly; elsewhere $XDG_STATE_HOME/crane or crane-nightly (an empty or relative value is unset), else ~/.local/state/...; null on iOS or with no HOME. The CLI's crash log (GitHub #113). |
| `defaultConfigDirectory` | `(allocator, DataDirectoryName) Error!?[]u8` | any | A host's directory for its settings, OWNED: macOS ~/Library/Application Support/Crane; elsewhere $XDG_CONFIG_HOME/crane (an empty or relative value is unset), else ~/.config/crane; null on iOS or with no HOME. The CLI's one settings file for every channel: opt-in crash reports (GitHub #129). |
| `preferredLanguages` | `(allocator) Error![]Str` | any | The OS's preferred languages, OWNED. HTML 8.10.1.2. |
| `defaultTimeZone` | `(allocator) Error![]u8` | any | IANA id for the engine adapter's Date/Intl. |
| `localDateTime` | `(time: WallTime) LocalDateTime` | any | OS local calendar fields, including historical offsets. HTML `document.lastModified`. The queued PLATFORM fix for `defaultTimeZone`'s regular-file `/etc/localtime` fallback must align Date on those hosts. |
| `logicalProcessorCount` | `() u32` | any | navigator.hardwareConcurrency. |
| `deviceMemoryGiB` | `() f64` | any | navigator.deviceMemory before Device Memory's rounding. |
| `residentMemory` | `() ?MemoryReading` [resident_memory] | any | Diagnostics (tools). |
| `releaseFreeMemory` | `(level: MemoryRelease) usize` | any | Return the system allocator's free memory to the OS, on the calling thread (glibc `malloc_trim(0)`; darwin `malloc_zone_pressure_relief(NULL, 0)`, without effect on macOS 26 and later). `level`: `idle` (an event loop with nothing to run) or `pressure`. The bytes returned, 0 if none or unknown. It cannot be interrupted, so never on an event loop's thread that has a page: on a thread started for it and detached (`spawnThread`, `detachThread`); the caller holds the rule for when (`browser/memory_release.zig`). |

### 6.2 Clocks (HR-Time 2.1)

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `monotonicNow` | `() Instant` | any, hot | The monotonic clock's unsafe current time. Darwin `mach_absolute_time`, Linux `clock_gettime(CLOCK_MONOTONIC)`. No dispatch: performance.now and every Event.timeStamp pay one libc call. |
| `wallNow` | `() WallTime` | any | The wall clock's unsafe current time. |
| `sleepThread` | `(nanoseconds: u64) void` | any | TRANSITIONAL: exists until the network step replaces the remaining sleeps with port waits (recipes step 2), then is deleted. |
| helpers (`pub fn`) | `monotonicMillis`, `wallMillis`, `wallSeconds`, `Stopwatch` | any | Over the two clocks. |
| `browserClock` | `(browser) BrowserClock` | any | The Browser's clocks, fixed for its life: what its event loop, its timers (setTimeout, the frame clock, idle periods) and its window realms' HR-Time and Date reads measure time with. `BrowserClock` is a C-shaped value - a context and three `callconv(.c)` functions, `monotonic_now`, `wall_now` and `fast_forward_to`, all set or all null - copied by its holders; its context is BORROWED from the BrowserPlatform, which the Browser ends after its event loop and agent. darwin and linux answer `.real` (every function null: `monotonicNow` and `wallNow`, one predictable branch). The testing platform answers its VIRTUAL clock for a Browser that asked (section 9). `maybeFastForwardToWakeUp(wake_up)` is Chromium's TimeDomain::MaybeFastForwardToWakeUp: the event loop is idle and its next wake-up is `wake_up`; a virtual clock moves there (never back) and answers true, a real one false. |

### 6.3 Randomness

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `fillRandom` | `(bytes: []u8) void` | any | Cryptographically strong bytes from the OS. Cannot fail: the platform aborts if the OS cannot supply entropy. WebCrypto 10.1.1 getRandomValues, 10.1.2 randomUUID, every key generation, and every PRNG seed in Crane. |
| `fillBrowserRandom` | `(browser, bytes: []u8) bool` | any | The Browser's own random stream, for randomness a page can observe that need not be secret - its agent's Math.random seed (engine `AgentOptions.random_seed`) first. True, `bytes` filled, for a Browser that has one (the testing platform's seeded Browser, section 9), which a run replays from its seed; false, `bytes` untouched, everywhere else - the consumer keeps its own entropy. Never cryptographic: getRandomValues, randomUUID and key generation read `fillRandom` in every mode (no browser seeds them; a seed that reached them would be a predictable key the day it is set outside a test). A stream replays only if its consumers draw in the same order. |

### 6.4 Threads

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `spawnThread` | `(options: ThreadOptions, entry: *const fn (?*anyopaque) callconv(.c) void, context: ?*anyopaque) Error!Thread` | any | `ThreadOptions{ name, stack_size, qos }` [thread_qos for qos]. Worker agents, IndexedDB's workers, a C embedder's Browser thread (decision 13), a Browser's network thread (fetch.network.NetworkThread, lane netthread1). |
| `joinThread` | `(thread: Thread) void` | any | |
| `detachThread` | `(thread: Thread) void` | any | The thread releases itself when its entry returns; never joined. For a thread whose end nobody waits for by its handle (a release of the allocator's free memory). |
| `currentThreadToken` | `() usize` | any | Cheap non-zero token uniquely identifying the calling thread among live threads, stable for the thread's lifetime (Darwin aarch64: `mrs tpidrro_el0 & ~7`, Apple `libpthread` TSD base; Linux/other: `std.Thread.getCurrentId()`). Used on hot allocator paths (`runtime.heap`). |
| `attachSignalStack` | `() SignalStack` | any | Gives the calling thread an alternate signal stack (POSIX sigaltstack): where the process's fault handler runs when the thread's own stack ran out, so a stack overflow is reported instead of ending the process silently. OWNED until `detachSignalStack`; handle 0 when the thread keeps one it already has (at least as large) or the platform has none. Every `spawnThread` thread has one; this is for a thread the platform did not start - a root's main thread (first statement of `main`; the root sets `std_options.signal_stack_size = null`, because std's own stack is a 256 KB thread-local every thread that touches a thread-local pays for), a host's own threads, and the IndexedDB threads until they move to `spawnThread`. kit/posix maps it with a guard page each side, as Crashpad's `InitializeSignalStackForThread` does; never thread-local storage. A thread nobody attached (the JavaScript engine's own worker threads) has none, as before: a stack overflow there ends the process without a report. |
| `detachSignalStack` | `(stack: SignalStack) void` | the thread that attached it | Before that thread ends. Handle 0: nothing. |

Mutexes, conditions, futexes, atomics, `std.Thread.yield` and thread ids stay std - synchronisation,
not platform policy.

### 6.5 Files and storage locations

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `makeDirectoryPath` | `(path: Str) Error!void` | any | |
| `readFile` | `(allocator, path: Str, limit: usize) Error![]u8` | any | OWNED. The V8 snapshot, CLDR data, file: URLs [file_urls] (Fetch 4.3 scheme fetch "file"). |
| `writeFileAtomic` | `(path: Str, bytes: Bytes) Error!void` | any | Write, then rename. |
| `writeFilePrivate` | `(path: Str, bytes: Bytes) Error!void` | any | In place, created or truncated, mode 0600, never through a symbolic link at `path` (O_NOFOLLOW: `error.AccessDenied`). The MCP server's writes under its path policy (chrome-devtools-mcp's #writeFile). |
| `readFilePrivate` | `(allocator, path: Str, limit: usize) Error!PrivateFileRead` | any | A secret's bytes (OWNED), only from a regular file this user owns whose mode grants no one else anything (`mode & 0o077 == 0`, OpenSSH's private-key rule), checked by fstat on the descriptor read; else `.refused` with its permission bits, nothing read. Links followed. The CLI's `--mcp-token-file` (GitHub #110). |
| `realPath` | `(allocator, path: Str) Error![]u8` | any | OWNED. realpath(3): every link and `.`/`..` resolved. `error.NotFound` only for a missing component (ENOENT); a component that is a file is `error.Io`. |
| `tempDirectory` | `(allocator) Error![]u8` | any | OWNED. Node's os.tmpdir() on POSIX: TMPDIR, TMP or TEMP, else /tmp, no trailing slash (on iOS the system's TMPDIR). |
| `createFile` | `(path: Str, readers: FileReaders) Error!OpenFile` | any | A new, empty file for writing, its owner's alone (0600) or what the umask leaves of 0666. `error.AlreadyExists` when anything has the name, a symbolic link among it (O_EXCL): a download's name comes from a page (GitHub #707). |
| `createUnnamedFile` | `() Error!OpenFile` | any | A new file for writing and reading without a name (made with O_EXCL for its owner alone in `tempDirectory`, its name taken away at once): gone when it is closed or the process ends. A PDF that a client reads as a stream (GitHub #2487). |
| `appendToFile`, `closeFile` | `(file: OpenFile[, bytes: Bytes]) Error!void` | one at a time for a file | All of `bytes` at its end (`error.NoSpace`); the file is closed whatever `closeFile` answers. |
| `openFile` | `(path: Str, opening: .existing / .new) Error!OpenFile` | any | For reading and writing at any place; a new one 0600. Never through a symbolic link at `path`. A site's own files (GitHub #273); `closeFile` closes it too. |
| `readFileAt`, `writeFileAt` | `(file: OpenFile, offset: u64, buffer: []u8) Error!usize` / `(file, offset, bytes: Bytes) Error!void` | one at a time for a file | Fewer bytes than asked for only at the file's end. Writing behind the end makes the file longer, with zeros between. |
| `resizeFile`, `syncFile` | `(file: OpenFile[, size: u64]) Error!void` | one at a time for a file | What is new is zeros. Durable on return, as a store's commit is. |
| `renameFile` | `(from: Str, to: Str, existing: ExistingFile) Error!void` | any | On one volume. What had the name is replaced - the name, never what a link there leads to - or kept, `error.AlreadyExists`. |
| `makePrivateDirectory` | `(path: Str) Error!void` | any | New, 0700; `error.AlreadyExists` when anything has the name. |
| `deleteFile`, `deleteTree` | `(path: Str) Error!void` | any | |
| `fileInfo` | `(path: Str) Error!FileInfo` | any | `{ size, modified: WallTime, kind }` |
| `listDirectory` | `(allocator, path: Str) Error![]DirEntry` | any | OWNED. |
| `volumeSpace` | `(path: Str) Error!VolumeSpace` | any | `{ total, available }`: the input to Storage 6 "Usage and quota". |

Paths are absolute UTF-8. A Browser's storage locations are under its `profile_dir`; Crane's storage
model (Storage 4.2 storage keys, 4.6 storage bottles) stays above the protocol.

### 6.6 The storage engine (decision 10)

A transactional, ordered key-value store: the common shape of SQLite and an in-memory map, and of
what Crane's stores need (IndexedDB, localStorage persistence, Cache API, the permission store).
kit/sqlite and kit/memory_store implement it: SQLite on every platform with a profile directory (user
ruling 2026-11-21: Firefox and Safari keep their profile state in SQLite, Chrome its cookies), and
kit/memory_store for a Browser with none; darwin (macOS and iOS), linux and testing use both
(kit/browser_state dispatches by the `StorageEngine` each handle points at), and a platform may
supply its own. kit/sqlite (src/platform/kit/sqlite/root.zig, lane life1) keeps one database file
per store under `<profile>/stores/`, a `kv(key BLOB PRIMARY KEY, value BLOB) WITHOUT ROWID` table
whose BINARY collation is this section's byte order, WAL with synchronous=FULL (durable on return),
a connection per transaction (WAL snapshot reads), and one writer per store (a second is
`Conflict`). Its system library is declared by each adapter's `platform_build.zig` (section 10).
Crane calls the write operations of a persistent store from one thread per Browser, its storage
sequence (src/storage/sequence.zig, lane prof2): a commit's fsync never runs on an agent's thread.
Reads stay on the caller's thread, each on its own snapshot.

**Web-visible behaviour is above the protocol.** Keys are byte strings compared lexicographically
(unsigned bytes) - the one order every implementation must give, so an IndexedDB key range or cursor
order is the same on every platform: Crane encodes IndexedDB keys, object stores and indexes into
order-preserving byte keys above this layer. Transaction scheduling, version changes, quota and
eviction are Crane's.

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `openStore` | `(browser, name: Str, options: StoreOptions) StoreError!*Store` | any | Under the Browser's profile, or in memory. OWNED until `closeStore`. |
| `closeStore` | `(store) void` | any | |
| `deleteStore` | `(browser, name: Str) StoreError!void` | any | Clear-site-data, IDBFactory.deleteDatabase. |
| `beginTransaction` | `(store, mode: .read / .write) StoreError!*StoreTransaction` | the caller's, one thread per transaction | Snapshot isolation for reads; one writer at a time. |
| `commitTransaction` | `(txn) StoreError!void` | same | Durable on return when the store is persistent. |
| `abortTransaction` | `(txn) void` | same | |
| `storeGet` | `(txn, allocator, key: Bytes) StoreError!?[]u8` | same | OWNED value. |
| `storePut`, `storeDelete` | `(txn, key: Bytes, value: Bytes) / (txn, key: Bytes) StoreError!void` | same | |
| `storeDeleteRange` | `(txn, range: KeyRange) StoreError!void` | same | |
| `openCursor` | `(txn, range: KeyRange, direction: .forward / .reverse) StoreError!*StoreCursor` | same | |
| `cursorNext` | `(cursor, allocator) StoreError!?KeyValue` | same | OWNED key and value. |
| `closeCursor` | `(cursor) void` | same | |
| `compactStore` | `(browser, store: ?*Store, readers: .now / .wait) bool` | one that may write | Give back the room on the disk that a store took to write what it has, and needs no more; null: every store of the profile, opened or not. Commits do so by themselves, but not while a transaction reads that began before them: false then, to be asked again when it is over (`.wait` gives it a tenth of a second). What was committed stays, whenever the process ends. kit/sqlite: a write-ahead log over 8 MB is copied and cut; kit/memory_store has nothing to give back. |
| `storeSize` | `(txn, range: KeyRange) StoreError!u64` | same | The bytes of the keys and values in the range, in the transaction's view: what a site takes, for Storage 6. No value is read. |

`StoreError = error{ OutOfMemory, NotFound, Conflict, Corrupt, QuotaExceeded, Io, Closed }`.

### 6.7 Network (Fetch 4.7 HTTP-network fetch's transport; WebSockets' connection)

The platform moves bytes; every Fetch algorithm (redirects - the transport never follows them -,
cookies, CORS, caching, request bodies from streams) and the WebSocket protocol's state stay Crane's.
kit/curl implements it (libcurl + BoringSSL; decision 5 keeps it on iOS for 0.1, URLSession later as an
`.emulated` alternative).

**Transfers progress on the Browser's network thread** (lane netthread1, [ruling netthread1-1]): one
thread and one curl multi handle per Browser (kit/curl multi.zig; fetch.network.NetworkThread, owned
by the Browser's network context), as Chromium's network service, Gecko's socket thread and WebKit's
curlThread run theirs. A transfer is configured on its agent's thread and handed over; the thread
drives it while the agent runs script and publishes what arrives to the agent's port, waking the
agent's event loop (TaskSink.notify); the agent's network step delivers it. So the rows below read:
`pollEventLoopPort` delivers what the network thread published, on the agent's thread, every
callback inside it as before; `waitEventLoopPort` ends when the thread has news (no socket wait on the
agent's thread). The transfers themselves still live in src/fetch/network until recipes step 2 moves
them behind the port; only curl's multi calls are the kit's so far.

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `createEventLoopPort` | `(allocator, browser) Error!*EventLoopPort` | agent | One per event loop (the Browser's, each worker's), OWNED by it; bound to the Browser's network context. |
| `destroyEventLoopPort` | `(port) void` | agent | Cancels what still runs, with no callbacks. |
| `pollEventLoopPort` | `(port) bool` | agent | One non-blocking step; every transfer and WebSocket callback runs inside it, never inside a library call. True if anything ran. |
| `waitEventLoopPort` | `(port, deadline: ?Instant) void` | agent | Block until a socket is ready, the deadline (the next timer) passes or `wakeEventLoopPort` is called: the HTML 8.1.7.3 processing model's wait, with no busy loop (decision 16). |
| `wakeEventLoopPort` | `(port) void` | ANY | Ends a wait (kit/curl: `curl_multi_wakeup`, callable from any thread). `runtime.TaskSink` calls it on every post. |
| `startTransfer` | `(port, allocator, request: *const HttpRequest, client: TransferClient) HttpError!*Transfer` | agent | `client.head(*const HttpResponseHead)`, `client.data(Bytes)` (BORROWED), `client.end(HttpError!void)` last - all inside `pollEventLoopPort`. The request is copied before return. Retries without a connection and the HTTP/2-only refusal (`require_http2`, step 8.3) are the platform's. |
| `cancelTransfer` | `(port, transfer) void` | agent | Nothing more is heard. |
| `pauseTransfer`, `resumeTransfer` | `(port, transfer) void` | agent | Receive backpressure. |
| `hostRequestBlocking` | `(allocator, request: *const HostRequest) HostRequestError!u16` | any | The host's own requests, not a web fetch: no Browser, no cookies, no CORS, no cache, no redirects followed. Blocks the calling thread until the response's status (its body is dropped), within `connect_timeout_ms` and `total_timeout_ms`, through the platform's libcurl and its system trust store (kit/curl host_request.zig). Today the CLI's opt-in crash reports (GitHub #129); the fetch port (`startTransfer`, recipe step 2) may absorb it. The testing platform reaches loopback hosts only. |
| `openWebSocket` | `(allocator, request: *const WebSocketRequest) HttpError!*WebSocket` | agent | Copies the URL, headers (Origin, cookies, protocols) and Browser network options; begins an owned transport, whose one callback is `network.may_reach`: it asks, on the agent's thread inside a poll, whether the handshake may go to the address that the connection has (Local Network Access 3.3). The Browser's CONNECTING gate stays above the platform. |
| `pollWebSocketHandshake` | `(socket) HttpError!?WebSocketHandshake` | agent | Null while pending; completed real HTTP version/status/headers plus transport verification. Headers are borrowed until release. Failed-handshake cookies are still processed above the platform. |
| `webSocketHandshakeText` | `(socket) WebSocketHandshakeText` | agent | Of a socket opened with `keeps_text`: `request`, the request's head as it went out (empty until then), and `response`, the answer's as it came - over HTTP/2 their fields alone; and why no connection was made. Borrowed until release. For CDP's Network.webSocket* events (GitHub #1300). |
| `sendWebSocketFrame` | `(socket, kind, bytes: Bytes) WebSocketError!usize` | agent | Partial writes: returns accepted payload bytes; WouldBlock accepted nothing. The existing API queue accounts for bufferedAmount. |
| `receiveWebSocketFrame` | `(socket, buffer: []u8) WebSocketError!WebSocketChunk` | agent | Borrowed bytes in caller's buffer, frame kind, bytes left and fragmentation. WouldBlock/ConnectionLost are distinct. |
| `webSocketWaits` | `(socket, reads: bool, into: []WebSocketWait) ?WebSocketWaits` | agent | What the socket waits for, once a step of it said that there is nothing more: handles of the platform's own, whether something is to arrive or may be sent there, and a time at most. For a thread that sleeps on many sockets at once, as the browser's process does on those of all pages (GitHub #691). Null: the platform cannot say, and whoever waits looks again after a time. |
| `closeWebSocket`, `releaseWebSocket` | `(socket, code, reason: Str) void`, `(socket) void` | agent | |
| `systemTrustAnchors` [system_trust_store] | `(allocator, browser: ?*BrowserPlatform, sink: TrustAnchorSink) void` | ANY | Every certificate the platform's TLS trust store trusts as a root for server authentication (`TrustAnchorKind.trusted`) and every one it denies (`.denied`), DER, BORROWED for the `sink.add` call, all before return. `browser` null: the host's own requests. kit/curl's trust store reads it through the Browser's network context (`fetch.network.platformTrustSource`) once per Browser, at the Browser's first TLS handshake, and builds the Browser's chain: the trusted, then `extra_trust_anchors_pem`, less every denied one; a denied certificate anywhere on a server's chain fails it. darwin: the user, admin and system trust settings domains (Security.framework); linux: the distribution's bundle; Windows (a future platform): the ROOT and Disallowed stores. Unsupported: nothing handed. |
| `readTrustAnchorsAhead` [system_trust_store] | `() ?Thread` | ANY | Read ahead what takes long to read of that store, on a thread of its own: `systemTrustAnchors` then finds it, or waits for the rest of it. The thread, OWNED until `joinThread`, for the first who asks; null for every other. darwin: the system trust settings domain, 75 to 125 ms and the same for every Browser, which it keeps for the process (kit/curl/system_trust.zig `SystemRoots`); linux: null, its bundle is read in a millisecond. Unsupported: null. Asked by `fetch.network.trust_ahead` for a transfer to an https server, and a program started for an https page. |

WebSockets use the existing owned-timer pump, independently of the not-yet-migrated fetch/event-loop port. Releasing the transport cancels synchronously and cannot deliver a late callback. HTTP/1.1 uses curl's GET/101 handshake and RFC6455 frames. RFC8441 is not implemented yet: browser-equivalent selection needs access to fetch's existing HTTP/2 sessions and their CONNECT settings, which curl's public WebSocket API does not expose. A future HTTP/2 transport returns its real 2xx status, never a synthetic 101.

`HttpRequest`: URL, method, headers in order, body (bytes or a pull callback), HTTP version
preference, timeouts, `require_http2`. `HttpResponseHead`: status, status message, version, headers in
order (1xx blocks apart), header byte count, remote address, connection reused, and the Resource Timing
marks (DNS, connect, TLS, request start, first byte). `HttpError` keeps the native cause an allowlisted
retry needs (docs/lessons/spec-compliance-a-network-error-may-need-a-native-cause.md). TLS verification
is kit/curl's against the platform's trust anchors (`systemTrustAnchors`) plus
`extra_trust_anchors_pem`, less what the platform denies - Chrome's shape: its own verifier over a
platform trust store beside its root store, whose distrust wins (net/cert/internal/trust_store_mac.cc,
system_trust_store.cc). Since queue 276 the TLS library is BoringSSL, Chrome's, at the revision Chrome
157 pins, and the verifier is Chrome's: BoringSSL's pki path builder run as
net/cert/cert_verify_proc_builtin.cc TryBuildPath runs it (kit/curl/boringssl/verify.cc), from the
handshake's custom verify callback; every connection's ClientHello is Chrome 157's by construction
(kit/curl/chrome_tls.zig: SSLClientSocketImpl::Init's settings, through Crane's curl fork's
CURLOPT_SSL_FUNCTION). WebCrypto, kit/posix's TLS server and the tests' TLS servers stay on mbedTLS. On macOS the anchors are the trust settings domains' (GitHub #132: a root a
TLS-inspecting agent, antivirus or a developer proxy installs in the Keychain is trusted; one marked
"Never Trust" is refused, even a public one), as Chrome and Firefox (EnterpriseRoots.cpp) read them.
Decision 6 named SecTrust over the chain in the TLS library's verify callback; macOS takes the anchors instead
([ruling tls1-5], 2026-12-04): SecTrustEvaluate can block on AIA and OCSP fetches inside the network
thread curl drives every transfer of the Browser from. iOS has no trust settings API, so decision 6
stays open there until iOS resumes.

#### 6.7.1 Incremental Brotli [brotli]

`createBrotliDecoder(allocator) CodecError!*BrotliDecoder` and
`createBrotliEncoder(allocator) CodecError!*BrotliEncoder` allocate independent
contexts. `decompressBrotli(decoder, input: Bytes, output: []u8)` and
`compressBrotli(encoder, input: Bytes, output: []u8, finish: bool)` return
`CodecError!CodecProgress`. Input and output are borrowed only for the call;
progress reports consumed and produced byte counts and `CodecStatus`
(`need_input`, `need_output`, `finished`). Retry with the unconsumed input when
output is full. Finish an encoder until `finished`; a decoder needing input at
end of input is truncated. A finished decoder leaves trailing bytes unconsumed.
Crane's Compression Streams layer applies the format's trailing-data policy.
`CodecError` is `OutOfMemory`, `InvalidData` or `NotSupported`.

The caller owns the context until `destroyBrotliDecoder` or
`destroyBrotliEncoder`. Calls on one context must not overlap; independent
contexts are safe on different threads. The supplied allocator owns all C
allocations too. The built-ins use `kit/brotli`, for matching semantics and no
OS-version dependency: a decoder of Crane's own, and the encoder of the
hash-pinned MIT Google Brotli v1.2.1.
`-Dplatform-without=brotli` removes it; `-Dplatform-static=brotli` is already the
default. Fetch's "br" content coding uses the same decoder
(src/fetch/content_coding/brotli.zig); libcurl decodes no content coding.
Only RFC 7932 streams are accepted (no large-window extension or dictionaries).

#### 6.7.2 Raw DEFLATE through zlib [deflate_decoding]

`createDeflateDecoder(allocator) CodecError!*DeflateDecoder`,
`decompressDeflate(decoder, input: Bytes, output: []u8) CodecError!CodecProgress` and
`destroyDeflateDecoder(decoder)`: zlib's inflate over raw RFC 1951 DEFLATE
(`inflateInit2(-15)`), with the Brotli trio's contract - borrowed buffers,
`need_input` / `need_output` / `finished`, bytes after the final block left
unconsumed, `InvalidData` for what is not DEFLATE, every C allocation through the
caller's allocator. The caller parses any gzip or zlib container itself, as
Chromium's GzipSourceStream and Firefox's nsHTTPCompressConv do; Fetch's gzip and
deflate content codings are its user (src/fetch/content_coding/flate.zig).
`kit/inflate/zlib.zig` declares zlib's entry points and `z_stream` itself (no
build-graph line names zlib); `inflateInit2_` checks `sizeof(z_stream)`, so a
layout drift is `NotSupported`. The built-ins report it only where the bundled
libcurl, and so the pinned zlib, is in the link.

### 6.8 Crypto primitives (decision 11)

WebCrypto's spec steps stay above the protocol - algorithm normalization, key objects, usages,
extractability, the key formats (SPKI, PKCS#8, JWK, raw: src/webcrypto/key_formats.zig, jwk.zig,
der.zig) and every error a page can observe. The platform supplies the primitives over raw key
material. kit/crypto (Zig std.crypto + mbedTLS, today's src/webcrypto/{hash,hmac,kdf,okp,aes,ec,rsa}.zig)
is the default and the static fallback; a platform links its system crypto where its link plan accepts
it (section 10: darwin uses CommonCrypto and Security.framework's SecKey where they cover an algorithm
and its parameters, and the kit for the rest, choosing per call; linux may link OpenSSL 3).

All are synchronous, any thread (WebCrypto runs them "in parallel": Crane calls them off the agent's
thread or in a task, src/webcrypto/tasks.zig), and return `CryptoError!` with
`CryptoError = error{ OutOfMemory, InvalidKey, OperationFailed, NotSupported }` - Crane maps these to
the spec's OperationError / DataError at its edge, identically on every platform.

| Operation | Signature | Notes |
|---|---|---|
| `digest` | `(allocator, hash, message: Bytes) CryptoError![]u8` | SHA-1, SHA-256/384/512 |
| `hmacSign`, `hmacVerify` | `(allocator, hash, key, message) ![]u8`, `(hash, key, signature, message) bool` | |
| `hkdf`, `pbkdf2` | `(allocator, hash, key, salt, info, bits) ![]u8`, `(allocator, hash, password, salt, iterations, bits) ![]u8` | |
| `aesEncrypt`, `aesDecrypt` | `(allocator, mode: AesMode{ cbc(iv), ctr(counter, length), gcm(iv, aad, tag_bits), kw }, key, input) CryptoError![]u8` | |
| `ecGenerate` | `(allocator, curve) ![]u8` | private scalar; entropy from `fillRandom` |
| `ecPublicKey`, `ecValidatePublic` | `(allocator, curve, private) ![]u8`, `(allocator, curve, point) ![]u8` | |
| `ecdsaSign`, `ecdsaVerify` | `(allocator, curve, hash, private, message) ![]u8`, `(curve, hash, public, signature, message) !bool` | IEEE P1363 signatures |
| `ecdhDerive` | `(allocator, curve, private, peer_public, bits: ?u32) ![]u8` | |
| `okpPublicKey`, `ed25519Sign`, `ed25519Verify`, `x25519Derive` | as above over 32-byte keys | |
| `rsaGenerate` | `(allocator, bits, exponent: Bytes) ![]u8` | PKCS#1 private key DER |
| `rsaPublicKey` | `(allocator, private_der) ![]u8` | |
| `rsaSign`, `rsaVerify` | `(allocator, padding: .pkcs1v15 / pss(salt), hash, private_der, message) ![]u8`, `(padding, hash, public_der, signature, message) !bool` | |
| `rsaEncrypt`, `rsaDecrypt` | `(allocator, hash, label, key_der, input) ![]u8` | RSA-OAEP |

**Identical behaviour is checked, not assumed:** a platform's crypto passes kit/crypto's known-answer
vectors (src/webcrypto/rsa_vectors.zig and its siblings move with the kit) and WebCryptoAPI/ (78
worklist files) on that platform before its constant can say `.native`.

### 6.9 Layout (decision 14) [layout]

Crane does not lay out (the deliberate exclusion stands). A rendering host plugs in here; the
headless answer is no layout box anywhere. Nodes are named by `LayoutNode`, a per-Browser node id Crane
assigns (no Instance pointer crosses): the node's slot in the Browser's heap and its slab generation,
packed, so an id kept past its node's end names nothing - never a node a reissued slot holds
(src/dom/layout_source.zig; GitHub #511). A pseudo-element's box has an id of its own.

**How a layout reads Crane** (section 13 item 5's question, answered by GitHub #511 and
tmp/plans/geo-design.md 2.1): `LayoutSource`, a pull interface Crane hands the platform once per
Browser (`setLayoutSource`), valid on the agent thread during any 6.9 call. Its reads - the flat tree's
children with the pseudo-elements' boxes, a node's kind, text, name and attributes, CSS's computed
values typed (`LayoutStyle`, versioned and sized so it can grow), a replaced element's natural size,
the document's viewport and quirks mode, a node's flat-tree parent, and a per-document input revision
in two parts (`LayoutRevision`: `tree`, the DOM tree version, and `document`, every input no node
reports - style sheets and media, style changes the style engine cannot narrow to elements, the
viewport, the host's emulated media and screen (GitHub #696)) - run no script and change nothing. While a document is laid out, Crane reports each change
as it happens (`invalidateLayout`: every DOM tree version move with the node whose children, data or
attributes moved it - an insertion or a removal names the parent and the child, as Blink's
ContainerNode::ChildrenChanged and Gecko's ContentInserted / ContentRemoved do (GitHub #584); every
element the style invalidation reaches; every resolution whose inherited values moved, of an element
that has a child a layout keeps the style of; dynamic states,
slot assignments, shadow attachment - src/dom/layout_source.zig `changed` and `childChanged`, GitHub
#547), so a renderer lays out what the reports since its last layout reach, and the whole document
only when `document` moved or `tree` moved with nothing reported. Reports are read lazily, at the next
layout: Crane never keeps a reported node alive for its report, so by the read a removed child may be
freed and its id name nothing (the id's generation: never a node a reused slot holds). A renderer that
keeps boxes finds a removed node's boxes by the id it kept for them, never through the source, and
when it cannot tell what a removed child made (freed, with no box of its own) it reads the report as
`.tree` on the parent.

**What a renderer reads again anyway it is not told again** (GitHub #1125). `invalidateLayout` answers,
for a change of a child list or of a Text's data, whether the renderer reads that list or that text
from the source again before it answers anything from it, however often it changes until then. Crane
then marks the node and tells nobody of its next changes, and ends the mark where the source reads the
list or the text (`LayoutSource.children`, `text`): nothing has to be walked to end it, and a node that
the renderer does not read - it is not displayed, or its slot has other nodes - has no boxes made from
its list either. The HTML headless renderer answers so from a list's second change on, which it reads
whole, and for a text at once. One change of a marked node is told all the same: the removal of a
subtree with an element that was scrolled in it (`setScrollPosition`), whose position ends when it leaves.
An attribute is told where the renderer has read what an attribute
decides of an element of the same name in the document. Blink returns at the bits of a parent that is
marked (LayoutObject::SetChildNeedsLayout), as Gecko and WebKit do; each marks up to the root and walks
down the marks, where here the source's read ends them; the `text` of a select, its labels, reads
everything in it. In Debug builds the HTML headless renderer asks after each incremental layout, through
the optional `heldBack`, that no node whose boxes it keeps is marked still.

**Where a line ends in a script without spaces** (GitHub #2239). Thai, Lao, Khmer and Burmese have none between their words,
and a line ends between two words all the same. The rules of UAX #14 are the renderer's own; the words are not: it asks the
optional `LayoutSource.wordsIn` for each run of letters of one such script, and Crane asks its engine, which has the
dictionaries for script. The answer hangs on the text alone. Where nobody knows the words, a line ends between any two letters.

**What a text shows** (GitHub #1512). `text-transform` changes the letters that a page shows, and so how wide a text is
and where its lines end, while the DOM, a Range and the caret speak of the text as it is in the document. The optional
`LayoutSource.shownText` answers for a node whose style has a `text_transform` both, the text and what is shown for it:
Unicode's full mappings, those of the text's language (Turkish, Azeri, Lithuanian, Greek, Dutch), and for `capitalize`
the words that the texts around it make with it. `innerText` and the accessibility tree take their letters from the same
function (src/infra/letter_case.zig), so all three agree. One letter may show two or three, or none: "ß" shows "SS", and
`starts` then says for each byte of the text where what it shows begins. It is null where every letter has its place in
both, as nearly always.

A host's own renderer lays out `shown`, and gives and takes offsets of `text`: `textPlace` and `textRects` are asked and
answered in them. From a letter to what it shows it reads `starts`; the way back is the last letter that begins at an
offset or before it. It need not ask at all: one that calls `text` alone has the text as it stands in the document, and may
map the letters by itself, with `LayoutStyle.text_transform` (whose `other` says that the letters are others in a way that
it has no name for: `full-width`, `full-size-kana`). A text may show its letters under more than one transformation; the
answer is one text all the same. What `shownText` answers is the source's memory. It stands
until the next read of the source, whichever that is, so a renderer that goes on reading copies it first; nothing of it is
freed by the renderer. In Blink a LayoutText keeps the transformed text and an OffsetMapping back to the DOM, in WebKit a
RenderText keeps both texts (`originalText`), and Gecko's nsTransformedTextRun maps while the text is shaped.

**Formulas** (GitHub #2435). The `display` of MathML's elements has an inner type of its own (MathML Core 4.1): `math` for one
that puts its children where its name says, and `math_text` for a token, whose contents are laid out as those of any block and
which is as high as its letters. What an element says beside its style - which one it is, what its attributes `lspace`,
`minsize`, `linethickness` and their like ask for, in px already - is the answer of the optional `LayoutSource.math`, a typed
record (`LayoutMath`): asked when the element's box is made, and again when its style or an attribute of it is reported. False
means that the element says nothing, and a source that has no such function says nothing of any: the element is an `mrow` then,
whose children stand in a row. `LayoutStyle.math_compact` and `math_cramped` are `math-style` and `math-shift`, and `FontMetrics`
has how much smaller a script is in a font (`script_scale`, `script_script_scale`), which the cascade asks. A renderer that knows
nothing of formulas takes both inner types for `flow_root`.

**How letters are shown** (GitHub #717, #1431). Three fields of a style say what no letter of a text is changed by. `letters`
has how they stand on lines that go down (`text-orientation`): along these, or upright, each or those of the scripts that are
written so; what is on such a line is aligned by its middle. `combines` says that a text is one upright letter there
(`text-combine-upright`). `capitals` says which letters are small capitals (`font-variant-caps`): a face of the page's own
that has them says so (`LayoutFace.has_small_capitals`), its advances are of them, and for any other font a renderer takes the
capital of the letter in a smaller size, where `font-synthesis-small-caps` lets it, which is why the source leaves the field at
`as_written` where that is `none`. `without_kerning` is `font-kerning: none` for the installed fonts, whose pairs the renderer
has itself. A renderer that reads none of them shows upright and small letters as any others, which are as wide as they are.

**Emoji** (GitHub #2087). An emoji of several characters - a family, a flag, a hand with its colour - is one letter where a font
has one for all of them, and as wide as that; else it is as few letters as the font has for its parts, from the left. One that
is a picture by default (UTS #51, `Emoji_Presentation`) is in the machine's font of emoji (`FallbackRequest.in_colours`) before
any built-in one, and in a font of the page's own before that. A selector says how it is to look, U+FE0E as text and U+FE0F in
colours: then it is in the first font of the page's own that has it so (`LayoutFace.has_colours`: `CBDT`, `sbix` or `COLR`),
wherever that is in the list, as in Chrome and Firefox. `LayoutStyle.emojis` (`font-variant-emoji`) is as if the text had such a
selector behind each of them that has none.

**A page's own fonts** (GitHub #514). `LayoutStyle.fonts` has the faces that the page loaded (`@font-face`, `FontFace`) and that
the style's list of families names, in the order in which a character looks for one that has it. Crane does CSS's part: which
rule's face a style gets by its weight, width and slant (CSS Fonts 4 5.2), that a family of the page's hides an installed one
of its name, `size-adjust` and the overrides of a line's metrics. Null: the page has none for the style, or none is there yet,
and a text is measured in the installed fonts of the list, as it is shown until its font has come.

A renderer sets a character in the first face whose `ranges` have it and whose `advances` do, and in an installed font of
`font_family` where a face stands behind it (`behind` counts the names before it). `FontAdvances` gives a character's advance
and what stands between two of them (the feature `kern`, or the table), at the place where the style puts the axes of a
variable font. The pairs are one list for all places of the axes, with what each place adds beside it, so they are read by
`FontPairs.between`, or a row at a time by `of` and `Row.unitsAt`. Its `ligatures` are what the font shows as one glyph where nobody says otherwise (`rlig`, `liga`, `clig`): two
letters, by how much wider the glyph is than both, and whole words, which is how a font of symbols has an arrow for
"arrow_forward", each of whose letters is as wide as the arrow. Where `LayoutFace.ligatures` is false - the style has a
letter-spacing, or says no - only those count that are required (`are_required`). What a text field counts as one character is there as well, and how wide the widest letter is (`average`,
`widest`). `made` is for what the renderer makes of the faces, once for all styles that have them: the HTML headless
renderer keeps one table of all fonts of the list there, with the letters of ASCII together and the others by pages that are
filled when they are met. A renderer that does not read the field lays out as before.

*Whose it is.* The source's. A renderer that keeps a style calls `retain` on its fonts and `release` when it drops the style;
as long as somebody holds them, the faces, their advances and their ranges stand, whatever the page does to its fonts. It is the
same record, by its address, for every style with the same fonts, until one of them comes or goes. The elements that have
other fonts for it are told as changed styles, and no other, so two styles with two addresses are two styles.

*A renderer that shapes text itself* needs the font's file, which none of this gives. That function, `fontData`, comes with
Crane 0.4, and is asked with `LayoutFace.font`, which stands as long as the fonts do. In Blink a FontFallbackList has CSSSegmentedFontFaces, in
Gecko a gfxFontGroup has gfxUserFontFamilies, in WebKit FontCascadeFonts asks the CSSFontSelector.

The page picks how deep it is, so a renderer that goes one call deeper for each
level of boxes makes none past a depth of its own - html_layout's is 1,024 (GitHub #830) - and an
element past it answers as one with no box.

A layout pass is one extent of reads (GitHub #586): the source's optional
`beginPass(document)` and `endPass(document)` bracket it - a renderer calls them only when it lays out
(never for a read its kept layout answers), before the pass's first read and after its last, once per
pass, nested only by another document's pass; a source sets both or neither, and a renderer calls
neither when they are null. Nothing runs script or changes the tree inside a pass, so Crane serves the
pass's computed styles from one style reader prepared once (each read starting at its parent's entry,
not validating its lineage from the root), as Blink and Gecko lay out from the styles their last style
recalc left. A renderer that keeps boxes asks the source's optional `styleChanged(node)` before
reading a reported node again in full (GitHub #637): whether any value it reads of the node - what
`style` answers for it, which pseudo-element boxes `children` lists for it, what `style` and `text`
answer for those - may differ from what the source last answered for it. Crane's style engine decides
it when it resolves a style, comparing the values the layout reads (dom.layout_source
`layout_longhands`, the one table its reads of a computed style go through) of the old and the new
style group by group - Blink decides the same at its style recalc (LayoutObject::SetStyle,
ComputedStyle::VisualInvalidationDiff), Gecko (ComputedStyle::CalcStyleDifference) and WebKit
(RenderElement::setStyle, Style::difference) - so a change resolved to values no box reads (a colour)
costs the layout one question and no read; anything the source cannot tell answers true, and a renderer
reads in full when it is null. What `style` answers is large, and most elements of a page look like
another one, so the source's optional `styleNumber(node)` answers a number of the open pass for it
(GitHub #847): two nodes with one number have the same values, and a renderer that kept the first one's
neither reads nor compares the second's. Crane gives two elements one number when the groups of values
a layout reads are the same objects in both computed styles - what its matched-properties cache makes
of two elements that the same declarations match - and HTML's state beside them is equal; Blink's and
Gecko's boxes hold their element's ComputedStyle itself, and WebKit's a RenderStyle whose groups are
shared, which a renderer behind this protocol cannot. The optional `boxesMade(document)` tells the
source that the pass has made its boxes and goes on to place them: what came before is the style
recalculation Crane counts for the script that waits, one a pass, and what comes after, to `endPass`,
the layout (Long Animation Frames 3.2.3; GitHub #857).
**A renderer may keep a document's layout current between reads**
(GitHub #585): the source's optional `pulledInputs(document)` is one number over the inputs of
`document` that no report names - the style engine's generation, its sheets' and slots' versions, whether a
change made every style of the document stale (which may be one that nothing reports, GitHub #1125), the
viewport's size, the host's emulated media and screen - and its move moves `document` too, or says that
`revision` has reports to make first (`invalidateLayout`): of the boxes that an animation moved. A layout
with no report since its last pass or revision compare answers a read while that number is unmoved,
computing no revision, as Blink's NeedsLayout, WebKit's needsLayout and Gecko's mNeedLayoutFlush are
bits the writers set and the reads test. Every other input reaches it as a report, except the CSS
environment, which the platform owns and tells its own layout of (below). The HTML headless renderer
keeps the bit (kit/html_layout `DocumentLayout.clean`), clears it on every report, on a pass of any
other document of the Browser (a child navigable's viewport is its container's box) and on an
environment change, and in Debug builds compares the revision on every clean read, panicking when it
moved unreported; a renderer compares the revision on every read when the member is null. Platforms that lay nothing out (headless) read no source and call neither. Crane's side
(src/dom/layout_source.zig) answers what the DOM holds and CSS computed, never a size or a position: a
SwiftUI or Compose renderer reads the same. `discardLayout` ends a document's layout at the document's
end. The HTML headless renderer's approximate layout (src/platform/kit/html_layout, imported only by
the adapters; `check-impls-boundary` rejects any other import) implements every read, and every
built-in platform aliases it (the user, 2026-12-15: on in every build; `-Dplatform-without=layout` compiles
its consumers out).

**Containers and their items** (CSS Flexbox 1; GitHub #512). What a flex container says of its axes, its gaps and how it
places what it holds is in its `LayoutStyle`, and has the initial values on any other box. What an item says to its
container (`align_self`, `flex_grow`, `flex_shrink`, `flex_basis`, `order`) is in every style: an element's style does
not know what the element is in, and a renderer reads these where it lays the box out as an item. So `min_width` and
`min_height` may be `auto`: 0, but for an item, which has its automatic minimum (4.5).

**Tables** (CSS Tables 3; GitHub #512). Which box is what part of a table its `display` says, and what a table says for
all that is in it is in its own `LayoutStyle`: `table_layout_fixed`, `border_collapse` and `border_spacing`. The parts say
`caption_bottom` and `border_hidden`. Over how many columns and rows a cell is, and how many columns a `col` or a
`colgroup` is for, are attributes (`colspan`, `rowspan`, `span`; `nowrap` in quirks mode), which a renderer reads of the
HTML elements of these names; it hears of a change as an `.attribute` report. The box of a table's element is that of its
wrapper, around the table and its captions (CSS 2 17.4): `layoutBox`, `boxSize` and `clientRects` answer with that, whose
client box is all of it, since it has no border, and `usedBox` and `contentBox` with the table's own content box. Of a cell
whose table's borders collapse the border is half of what stands on each side.

**Fieldsets** (HTML 15.3.12; GitHub #1432). A renderer knows a `fieldset` and a `legend` by their names. The first
`legend` in the box of a fieldset that neither floats nor is absolutely positioned is the rendered legend: it stands on the
border, takes no part in the layout of the contents, and is not scrolled or clipped with them. The `align` attribute, which
the renderer reads of the legend, says on which side it is; a change comes as an `.attribute` report. The room that it takes
below the border is a part of the height that `usedBox` and `contentBox` answer, as `height: 100px` has it in it, and of no
padding; the client box of a fieldset that scrolls begins below it.

**Grids** (CSS Grid 2; GitHub #512). What a grid container says of its tracks, the names of their lines, its areas and the
way that its items go is in `LayoutStyle.grid`, null for one that says nothing and for any other box; where a box is to
be in a grid is in `LayoutStyle.placement`, null for one that says nothing, and in the style of any box, as what an item
says to a flex container is. Both are the source's until it is asked for the next style, as the steps of its
calculations are: a renderer that keeps the style copies them. A name of a line is a number there, a hash that two equal
names have; `[<name>-start]` and `[<name>-end]`, which a placement asks for first (8.3), are said beside it. A
`repeat()` with a number is written out, and `repeat(auto-fill)` is in the list once, with its place: how often it
repeats is for who knows how large the box is. `subgrid` is said, and its line names; no renderer here follows it yet.

**Columns** (CSS Multi-column Layout 1, CSS Fragmentation 3; GitHub #1372). How many columns a box has what is in it in,
and how wide each is at the least, is in `LayoutStyle.column_count` and `column_width`: of any box whose style says so,
for whether it is a block container that has them the renderer knows. What a box says of a break between two columns
before it, after it and in it, how many of its lines are to stay together at one, and whether it stands across them all
is in the style of every box (`break_before`, `break_after`, `avoids_break`, `orphans`, `widows`, `column_span`). A box
that is in several columns has a rectangle in each (`clientRects`); its offset box is the smallest one around them, and
its content box and its client box are as high as its pieces are together.

**The edges of text** (CSS Inline 3 6; GitHub #1495). Whether the first line of a box begins with its letters and its last
one ends with them (`text_box_trim_start`, `text_box_trim_end`), and at which edges of its font (`text_box_over`,
`text_box_under`; `auto` is said as `text`), is in the style of every box. Which lines those are the renderer finds: they may be
a child's, whose own edges they go by then. An inline box that is trimmed reaches from the one edge to the other, and the line
that it is on stays as it is. How high the letters of a font are the renderer asks its fonts.

**What a scrolled place is held by** (CSS Scroll Anchoring 1; GitHub #2249). A renderer that lays out keeps what one looks at in a
page, and in a box that is scrolled, where it is when something above it comes, goes or has another size: it moves the scroll
position with the anchor, before it answers the next read, and tells of that as of any position that a layout moved
(`LayoutSource.scrolled`, which says where that was: a page hears nothing of a box that is back there in the next frame). The styles say which boxes are never an anchor (`overflow_anchor_none`), and the optional
`anchorHints(node, port)` answers, for a scroll container that is scrolled away from its beginning, its `scroll-padding`, and the
element that is edited in the document, which goes before all others. A renderer without the member has no padding and prefers nothing.
What a pass takes away holds nothing: the optional `anchorGone(container, anchor)` says, in the pass and before anything else is read
in it, which node of the anchor and those around it has no box any more or left the tree, and the renderer chooses again without it.
A page in a frame that is not displayed has no boxes and a viewport of 0 by 0: it keeps the place that it is scrolled to until the
frame is displayed again.

**The top layer** (CSS Position 4 3; GitHub #1048). A popover that shows, a modal dialog and a fullscreen element have
their box where the element is in the tree, with `LayoutStyle.top_layer`, and so does their `::backdrop`, a node of its
own (`LayoutNodeKind.backdrop`) that `children` lists first. Such a box is in the viewport or the initial containing
block whatever is around it, nothing around it clips or moves it, and it is painted after the page. In which order,
the source's optional `topLayer(document)` says: a change of that moves no box and is reported by nobody, so a
renderer asks each time that it needs the order.

While a view transition is shown (CSS View Transitions 1), the document element has one child more behind its others, `::view-transition`, with the boxes of the transition in it: a group for each captured
element, in that an image pair, and in that the old and the new image, which are replaced boxes with the size that the source notes of the element. They are element nodes (`LayoutNodeKind.element`) whose
ids name the document element and which of the boxes it is. The first is in the top layer, above all others. `captured(document)` says which elements are seen in those images and nowhere else: a renderer
asks as it asks for the order of the top layer, lays nothing out for it, hits none of them, and paints each where the source asks for its picture (`elementList`).

**Boxes that are placed by others** (CSS Anchor Positioning 1; GitHub #1749, #643). `LayoutStyle.anchors`, null for most boxes, has
the names that a box has as an anchor (`anchor-name`) and those that it keeps to what is in it (`anchor-scope`), each with the
number of the tree of nodes that says it; and what an absolutely positioned box is placed by: its default anchor, as a name or as
the node that shows it (`implicit`), its `position-area`, and what is tried where it has no room (`position-try-fallbacks`). What an
`@position-try` rule makes of the box is a whole style (`Option.style`; GitHub #2406), of which its insets, margins, sizes,
self-alignment and anchors are read: the source of the document cascades it, the renderer takes it or not. An
`anchor()` or `anchor-size()` is a step of the calculation of its length (`LayoutStep.Kind.question`, whose `px` is a number in
`questions`): what the anchor is and where it is only the renderer knows, so it answers the step where the box is placed, and goes
on with the rest. A question that has no answer has the fallback that is said, or the length has its initial value. The renderer
lays an anchor out before the box that asks for it, and a box with a default anchor again when something around that is scrolled:
nothing else is laid out for a scroll. `usedBox` says what became of the lengths (`limits`). What is in a drop-down select's popover is in a node of
its own (`LayoutNodeKind.picker`), which `topLayer` names, and whose anchor is the select.

**What a select that the page draws is made of** (`appearance: base-select`; HTML 15.5.16, CSS Forms 1 4; GitHub #2447).
`children` of the select has a `LayoutNodeKind.label` where the page gives it no button: the text of the option that is taken, a
text as any other and in the select's own style. Behind `::after` stands a `picker_icon`, and first in an option its `checkmark`:
boxes that are written by their `content`, as `::before` is (`LayoutNodeKind.isWritten`). When another option is taken the select is
told of as `tree`.

**Size containers** (CSS Conditional 5 5.1; GitHub #1046). `@container (width > 400px)` and `10cqw` are answered by the
content box of a container, which is laid out by the styles around it and decides those in it. Nothing in the container
makes its box another one (`size_containment` holds the axes that can be asked for), so there is an order, and a
renderer keeps it within one pass. The box of an element with `LayoutStyle.size_container` is laid out as if it were
empty, or with the boxes that it had; the renderer tells the source how large its content box is
(`containerSized(document, node, has_box, width, height)`), when it is new, when it is another size, and when there is
none any more; and only then it reads what is in the element: its children, their styles and text, its
pseudo-elements. The source reports what another size makes different (`invalidateLayout`) before that call returns, and the
pass goes on with that, a container in a container after the one around it, until nothing is left. So each style is
computed once in an update, with the size that it is for, and a transition starts from what the page had. A node whose
style the source cannot answer yet has none until then. Asked when nothing is left (`passEnds(document)`), the source says
that nothing is, or that it reported what still waits, because the container that it waits for has no box; or that the
whole document is to be read again: once in a document, when a style asks for a container's size for the first time.
Until then no box is said to be a container, so that a page without such a style pays nothing. A source that sets no
`size_container` leaves both null; a renderer calls both where they are set. Crane's side:
src/dom/style/container_sizes.zig.

**Lines whose letters run both ways** (CSS Writing Modes 4 2.4, UAX #9; GitHub #1324). Every text and every list of children
is in the order that it is read in, and a renderer is told what it needs to find the one that it is seen in:
`LayoutStyle.direction`, `LayoutStyle.unicode_bidi` and the text's own characters. So the source answers nothing for it, and
nothing that Crane asks says it: rectangles, places in a text and what is at a point are where things are seen. An inline box
or a text of which something else stands in the middle on a line has a rectangle for each part, in the order of the text; in a
run of letters that goes to the left the first one is at its right end; and a caret between two runs is at the edge of the
one that its offset ends (`upstream`) or begins.

**Transforms** (CSS Transforms 1 and 2; GitHub #513). A transform moves what is seen of a box, with all that is in it,
and nothing that is laid out. So a layout is told of one what changes a layout, as flags of `LayoutStyle`: the box holds
the absolutely and the fixed positioned ones in it (`holds`, by a filter or a perspective too, and by
`will-change`) and makes a stacking context, as one with an opacity, a blend mode, a clip path or a mask does (`stacks`), and it,
or what is in it, is seen somewhere else than it is laid out (`transformed`; `preserves_3d` and `hides_back` say how). Where
that is, the source's optional `transform(node, box, out)` answers for a box as large as `box` says: two matrices about the
corner of its border box, its own and the one that the boxes in it are seen through (`perspective`). A renderer asks when it
is asked where something is, never to lay out, and keeps the answer until the box is laid out again or a report names the
node with `.transform`. That report comes where the style engine finds the matrix of an element's style another and every
value of a layout the same: nothing is laid out for it, but `currentLayout` has another number then, by which an
IntersectionObserver looks again, and the box may reach out of what is around it as it did not. So an animated transform
costs a frame one matrix and what asks where the box is. Blink keeps the same apart as paint properties
(PaintPropertyTreeBuilder), Gecko and WebKit on the frame's and the renderer's own list of transforms. The answers are where
things are seen: `clientRects`, `textRects`, `textPlace`, `clipAround` and `hitTest` with every transform, 3D ones too, as
the smallest rectangle around the corners; `layoutBox`'s offsets are the layout's (CSSOM View 7), and its scroll size has a
transformed box where it is seen (CSS Overflow 3 3.3). `mapRect` takes a point or a rectangle through them. Crane's side:
src/dom/layout_source.zig (`Effects`, `boxTransforms`) and src/css/used_transform.zig.

**Round corners** (CSS Borders 4 3; GitHub #1199). No layout reads a corner, but a point outside of its curve is not on the
box, nor on what the box clips. So `hitTest` asks the source's optional `corners(node, width, height, out)` for the boxes
that are at the point and for those that clip them: the used `border-radius`, in px of a border box of that size, and the
curve of `corner-shape`. Nothing reports a change of them, for a renderer that keeps none reads them as they are; one that
draws asks for each frame. A source that leaves it null has right angles alone. Crane's side: src/dom/layout_source.zig
(`boxCorners`) and src/css/used_corners.zig.

**Clip paths** (CSS Masking 1 5; GitHub #1339). `LayoutStyle.clip_path` says that a box has one. No layout reads it, but
what it cuts off of the box and of all that is in the box, whatever that is placed in, is not there for a pointer. So
`hitTest` asks the source's optional `clipPathAt(node, boxes, x, y)` for each box with a path that is at the point or
around one that is: once, with the boxes of the element that the path may be about, from the corner of the border box. The
answer is that the path leaves the point, or cuts it off, or that it is one of those boxes with its round corners, which the
renderer has from `corners`. Nothing reports that a path is another. A source that leaves it null clips nothing. Crane's
side: src/dom/layout_source.zig (`clipPathAt`), src/dom/clip_shapes.zig and, for a clipPath element,
src/dom/svg_geometry.zig (`clipPathHas`).

**What is in a drawing** (SVG 2 12.1; GitHub #1117). An svg element is one box, as an image is, and where its shapes are is
SVG's arithmetic, which is Crane's (src/dom/svg_geometry.zig). The content of a foreignObject is laid out all the same: the
source's optional `foreignObjects(svg, size, out, capacity)` lists those that a drawing with a content box of that size
shows, each with its width and its height, in the units of the drawing, and the matrix that takes a point from its corner to
the content box of the svg element. A renderer gives each a block container of that size in the box of the svg element,
whatever elements of the drawing are around it, with what `children` lists in it, and sees that through the matrix as it
sees a box through its `transform`. The elements between the two have no box, so that no report names one when what they say
of a size or a place changes: the renderer asks for the list again at the end of each pass, of a document that says that it
may have any. `hitTest` lists what is in one above the svg element, as far as the foreignObject's box shows it; what the
drawing has over it and under it at the point Crane puts between (src/html/layout_reads.zig, `Drawings`). A source that
leaves it null has no box for what is in one. Crane's side: src/dom/layout_source.zig (`foreignObjects`, `asForeign`).

**A pass that ran out of memory is not kept** (GitHub #635, [ruling lazy635-20]). A read Crane cannot make
for lack of memory answers as if its node had nothing: a style read answers "no style" (so no box), the
generated text answers empty, the pseudo-elements answer none. The source's optional
`passRanOutOfMemory(document)` says whether a read of the innermost open pass did; a renderer asks it
before the pass's `endPass` and keeps none of a pass that ran out - the document reads as having no
boxes, and its next read lays it out again whole. Kept, such a pass answered every later read with
boxes missing until the input moved, since nothing it read had changed. The HTML headless renderer also
skips its Debug verification of an incremental pass when the verification's own whole layout ran out.
A source that sets the read sets `beginPass` and `endPass` too; a renderer reads null as "never". Crane
marks the pass in src/dom/layout_source.zig (`noteOutOfMemory`).

**Crane never computes a box itself** (D3, the user 2026-11-09 22:21 UTC): geometry is a READ on
whatever rendering engine the compiled-in platform plugs in - layoutBox, clientRects, hitTest,
isRendered, forceLayout, invalidateLayout - and with none, every element has CSSOM View's no-box
answers. Decision 19b's stopgap, which sized an img's box from facts Crane handed the platform
(`replacedElementBox`), is gone; how a renderer reads the DOM stays OQ4's open question.

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `layoutBox` | `(browser, document: LayoutNode, node: LayoutNode) ?BoxMetrics` | agent, sync | offset{Top,Left,Width,Height}, offsetParent, client{Top,Left,Width,Height}, scroll{Width,Height}, flags (scroll container, fixed, transformed, non-replaced inline box) and the scroll range; null: no layout box (CSSOM View: offsetWidth 0, offsetParent null, ...). |
| `boxSize` | `(browser, document: LayoutNode, node: LayoutNode) ?BoxSize` | agent, sync | The box's border box size and client rect: `layoutBox`'s offset width and height and `client`, the same answer, without the position, offsetParent or scroll extent a size read needs none of (GitHub #585; Blink's offsetWidthForBinding reads only LayoutBoxModelObject::OffsetWidth, WebKit's Element::offsetWidth only its renderer's offsetWidth()). offsetWidth, offsetHeight, clientTop, clientLeft, clientWidth and clientHeight read it. The HTML headless renderer compares it with `layoutBox`'s answer on every Debug read. |
| `currentLayout` | `(browser, document: LayoutNode) u32` | agent, sync | Which layout of the document a geometry read made now would answer from: a number that no earlier one of its layouts had (a count, which skips 0 where it wraps), but that one with the same boxes in the same places may keep, as when the layout was told of a color alone; or 0 when the read would lay the document out first (GitHub #59). It lays nothing out itself and reads no style. Crane keeps the number of the layout that the observers of a document's boxes (a ResizeObserver, an IntersectionObserver, a lazy load) were asked by, and asks again at the end of a task that changed the document: another number, or 0, brings an update of the rendering. A yes or no would not do: script that changes a box and reads it in one task leaves a layout that is current, and that no observer was asked by. A renderer that cannot tell answers 0, which costs an update and never misses one; so does one for a document that was never laid out. |
| `noteFallbacks` | `(browser, document: LayoutNode) void` | agent, sync | A frame of the document is where its ResizeObservers are told: each box that has fallbacks (`LayoutStyle.anchors`) keeps the one that it is placed by now for its last successful one (CSS Anchor Positioning 1 6.5.1.1; GitHub #2410), which its next layouts try first. It lays nothing out. A renderer without fallbacks does nothing. |
| `contentBox` | `(browser, document: LayoutNode, node: LayoutNode) ?ContentBox` | agent, sync | The box's content box, placed in its padding box by the used left and top padding, a percentage resolved, beside its border box's size: an img's width and height and a ResizeObserver read it (GitHub #875). The element's own for the root and the body too. A non-replaced inline box has none, and says so (`inline_box`). Not a part of `boxSize`: a loop of offsetWidth reads, which many pages have, paid 60 of its 1,270 instructions a turn for it. |
| `usedBox` | `(browser, document: LayoutNode, node: LayoutNode) ?UsedBox` | agent, sync | The box's content size and its used margins, borders, paddings and insets, four sides each, in px: what getComputedStyle() answers for the properties whose resolved value is the used value (CSSOM 9; GitHub #710). A percentage and `auto` are resolved; an over-constrained margin stays what was asked for, as in Chrome and Safari. Null: no layout box, and the computed value stands. A pseudo-element's box has its own. |
| `gridTracks` | `(browser, document: LayoutNode, node: LayoutNode, axis: GridAxis, allocator) Error!?GridTracks` | agent, sync | The tracks of the grid container that the box is, columns or rows: how large each is in px, implicit ones too, how many of them are before the explicit grid, and how often the template's `repeat(auto-fill)` or `repeat(auto-fit)` is there. getComputedStyle() answers for `grid-template-columns` and `-rows` with them (CSS Grid 2 7.2.6; GitHub #512), and the names of the lines, which the style has. The sizes are the caller's. Null: no layout box, or none of a grid container, and the computed value stands. |
| `textRects` | `(browser, document, node, first, last, allocator) Error![]Rect` | agent | Where some letters of a Text node are: a rectangle for each of their lines, one of no width where `first` is `last`; a Range's rectangles. Empty with no box. |
| `textBoxes` | `(browser, document, node, allocator) Error![]TextBox` | agent | The pieces of a Text node on the lines, or of the text that a pseudo-element generates: where the letters of each are, in viewport coordinates, and which they are, in bytes of what `LayoutSource.text` answers for the node. A line's end ends one, and so do spaces that collapse; a line break that is kept is one of no width; the hyphen that a line ends with is in none. A DevTools client's snapshot is made of them (GitHub #1191). Empty with no box, and for a text on no line. |
| `lineEnds` | `(browser, document, node) LineEnds` | agent | What the lines of a node end with that is in no text of the page (GitHub #2370). Of an element: whether one of its own lines is longer than its room, in a box that shows nothing beside itself (`cut`), and whether the last line that it shows has others behind it (`last`, `max-lines`). Of a Text node: whether a line ends within one of its words (`hyphen`). The fonts of the strings that stand there then, of `text-overflow`, `block-ellipsis` and `hyphenate-character`, are asked for by it. None with no box. |
| `textMetrics` | `(browser, family: Str, generic: LayoutGenericFamily, request: FontRequest) ?FontMetrics` | agent, sync | The metrics of the font that the renderer measures the text of a family with: of `family`, a name in any case, or, where it is empty, of `generic` (`none`: what it takes where a list has no family that it knows). Null for a family that it has no font of, and from a renderer that measures no text. A length in `ex`, `cap` or `ch` (CSS Values 4 6.1.1) and font-size-adjust's `from-font` are made of it, unless the page has loaded the font itself, whose own `decodeFont` metrics they take; with null they take the specification's fallback, half an em (GitHub #1207). So the text and a box as wide as so many of its letters come from one source on every system, where `installedFontFace` would read the machine's own files. Lays nothing out; a page without such a length asks for nothing. |
| `displayList` | `(browser, document: LayoutNode, canvas: Rect, to: *display_list.Builder) Error!bool` | agent, sync | What there is to be seen of the document as it is now, as a list of commands (src/picture/display_list), which a raster makes pixels of and a PDF writer a file (GitHub #717). Laid out first where that is to do; in the viewport's coordinates, what is scrolled away above and to the left of 0. `canvas` is what the page's background fills: the viewport for the window alone, all of the page for a picture of that. Nothing beyond it is seen, and what reaches nowhere into it may be left out: how far something reaches that a box throws, the source says (`BoxToPaint.Part.reach`). The renderer walks the order in which CSS paints (CSS 2 Appendix E, with the stacking contexts of the later modules), and writes where its boxes, its clips, its transforms and its letters are. What is *seen* of a box it does not know: it asks the source, `LayoutSource.paint`, once for each part of it (`BoxToPaint.Part`: the canvas, the box, its contents, its outline, a group and its end, a marker, an edge of a collapsed table, a line between columns, the button of a file's control), which writes that into the same list. So neither side learns the other's rules, and a renderer that draws by itself can ask the same questions. The source says as well how letters look (`textLook`), what a control says (`controlLabel`), which marker is beside an item (`markerOf`) and what file a page's own font is (`fontFile`, made by `openTypeFont`); all of them are optional, and without one that part is not drawn. False: nothing is written, for a renderer that has no layout. Nothing of the list is kept. |
| `elementList` | `(browser, document: LayoutNode, element: LayoutNode, to: *display_list.Builder) Error!bool` | agent, sync | The picture of one element that the source says is captured (`LayoutSource.captured`, CSS View Transitions 1 7.7), written as `displayList` writes the page: all that is in it but for what is captured itself, with its own effects, without its own transform and with nothing of what is around it. Its border box begins at 0, 0; the document element's picture is the window, with the canvas of the page. Where `element` is `document` it is the whole page as `displayList` has it, for who shows that while the page is held for a transition. It may be asked in the middle of a picture of the same document, by the source that paints the box which shows it. False: the element has no box. |
| `boxPieces` | `(browser, document: LayoutNode, node: LayoutNode) BoxPieces` | agent, sync | Whether the node has no box, one in one piece, or one in several, in more than one column (CSS Fragmentation 4 2.1). An inline box on several lines is in one. An element in several pieces takes no part in a view transition (CSS View Transitions 1 7.3.1). |
| `paintPlaces` | `(browser, document: LayoutNode, nodes: []const LayoutNode, places: []u32) bool` | agent, sync | Where each of the nodes stands in the order in which the document is painted, the lowest first, for who has to put some of them in that order (CSS View Transitions 1 7.3.1). 0: it has no box. False: nobody paints the document. |
| `clientRects` | `(browser, document, node, allocator) Error![]Rect` | agent | getClientRects / getBoundingClientRect (union), where the transforms have them; empty with no box. |
| `mapRect` | `(browser, document, node, rect: Rect, way: BoxWay) ?Rect` | agent, sync | A part of the viewport from the corner of the node's border box where the layout has it (`.into`), or a part of that box in the viewport (`.out_of`), with every transform undone or done; a rectangle of no size is a point. MouseEvent's offsetX, a pointer over a frame that is scaled, and the way of a rectangle out of one ask it (GitHub #513). Null: no layout box, or one that no point is on. |
| `stickyBoxes` | `(browser, document, node, scroller: LayoutNode, allocator) Error![]StickyBox` | agent, sync | The boxes with `position: sticky` that the node's box is, or is in, and that stick in the box of `scroller` (the document's node: the viewport), the outermost first, as they are with nothing scrolled and nothing stuck: the box, what it stays in, what the scroll container shows, its margins and its insets. Where such a box is at another scroll position than the present one can be told from them: a view progress timeline begins and ends at such positions (Scroll-driven Animations 1 3.1). Empty with no box, and for one that nothing holds in view. |
| `clipAround` | `(browser, document, node, within: LayoutNode) ?Clip` | agent, sync | The nearest box around the node's, in its containing block chain and before `within`'s (`.none`: the viewport), that does not show all of what is in it: its node, what it shows, in viewport coordinates, and whether it is a scroll container. IntersectionObserver and lazy loading clip a target to it; scrollIntoView(), a turn of the wheel and a key go through the scroll containers (GitHub #640). Null: there is none, or the node has no box. |
| `textPlace` | `(browser, document, node, at: TextAt) ?TextPlace` | agent, sync | A place in the text that the node shows, between two characters: `at` names it by an offset - in bytes of what `LayoutSource.text` answers for the node, and where a line wraps the end of the one (`upstream`) or the start of the other - or by the point that it is nearest to, or as the nearest one to a column on the line under that of an offset or over it (`.below`, `.above`; in a vertical text the next line is beside it, and the column is how far down it the place is), or as the end or the start of its line (`.line_start`, `.line_end`), in what an element holds (`within`). The answer is the offset, the rectangle of a caret there, the line's rectangle and the bytes that are on it, all in viewport coordinates, as the node is scrolled. The caret of a text area and of a field is brought into view by it, a press puts it there, and a key takes it a line on (GitHub #1067). Of an element, a Text node and what stands beside one the same: a press on the page and `caretPositionFromPoint()` (GitHub #1143), the arrows, Home and End in an editing host and `Selection.modify()` by lines (GitHub #1151). `node` in the answer says which text it is in, or which image, control or line break it is beside. A control's text is asked of the source when a scroll size, a scroll position or a place in it is (`LayoutSource.text` of the control: its value, or its placeholder while it is empty), never by a layout pass. Null: no layout box, or no text of its own. |
| `textInk` | `(browser, style: *const LayoutStyle, text) ?TextInk` | agent, sync | How far a text goes in a style, on one line with nothing beside it, and the rectangle around what its letters cover, from where the text begins on the baseline; and of the style's font the ascent, the descent, how much of the em is over the baseline (CSS Inline 3 A.1), and where its hanging and its ideographic baseline are (A.2: what the font's BASE says, else 0.6em and the descent). A canvas's `measureText()` answers from it, in a page and in a worker (HTML 4.12.5.1.12; GitHub #1442): the text is as wide as in a box of that style, to the last digit. Of the style the font and the two spacings count; the text is as it is to be shown. It is of no document, lays nothing out and may be asked from the thread of any agent. Null: the renderer measures no text, and every figure is 0. |
| `textGlyphs` | `(browser, font_file, style: *const LayoutStyle, text, paint: display_list.Paint, outline: f32, to: *display_list.Builder) Error!bool` | agent, sync | The letters of a text on one line, written into a list as `GlyphRun`s from 0, 0 on the alphabetic baseline, each where `textInk` counts it: what a canvas's `fillText()` and `strokeText()` draw (HTML 4.12.5.1.12; GitHub #717), in a page and in a worker. `outline` is how wide the line around them is, 0 for the letters filled; `font_file` has the files of the fonts that a page loaded (`LayoutSource.fontFile`). False: the renderer draws no letters, and nothing is written. |
| `withLetterWriter` | `(browser, font_file, to: *display_list.Builder, context, draw: *const fn (context, writer: *const LetterWriter) bool) bool` | agent, sync | Calls `draw` with a writer of letters for the list, for as long as that takes: the writer that a box gets with `LayoutSource.paint`, for whoever writes a drawing outside of any page, an SVG picture that a canvas draws (GitHub #1798). False where `draw` says so, and where the renderer draws no letters. |
| `measureText` | `(browser, style: *const LayoutStyle, text, advances: []f64) ?TextMeasure` | agent, sync | How far each letter of a text goes in a style, on one line with nothing beside it: at the first byte of a letter - a character with the marks that stand on it - how far the next one is, the style's `letter-spacing` and `word-spacing` with it, and NaN at every other byte; and of the style's font the ascent, the descent and the height of a small letter. The text of a drawing is set from it (SVG 2 11.5; src/dom/svg_text.zig; GitHub #1167), as large as it is drawn, for a renderer that rounds a font's height, and with the letters that `text-transform` shows (GitHub #1512). It is of no document and lays nothing out. Null: the renderer measures no text, and a drawing's has no box then. |
| `scrollPosition`, `setScrollPosition` | `(browser, document, node) Point`, `(browser, document, node, point, behavior) void` | agent | scrollTop/Left, scrollTo; the viewport when node is the document. The renderer keeps the position (as Blink, Gecko and WebKit keep it on the rendering side), clamps a set to the scrolling area (CSSOM View "scroll an element" steps 2-3), keeps it across layouts and clamps it again to each, and gives client rects in viewport coordinates. Window's scrollX/scrollY and scroll()/scrollTo()/scrollBy() read and write the viewport's through it, Element's scrollTop/scrollLeft and scroll methods an element's own (GitHub #640): the origin for one whose box is no scroll container. It keeps an element's position while the element is in the document, over boxes that come and go, and tells Crane of one that a layout moved (`LayoutSource.scrolled`), which fires the events. A read of a position that is not the origin is a read of the layout: what grew above it has moved it ("What a scrolled place is held by"). |
| `scrollRange` | `(browser, document, node: LayoutNode) ScrollRange` | agent, sync | From where to where `setScrollPosition` can have the box, or the viewport: what scroll snapping asks of each container after a layout. Nothing moves for the question, and what is placed by an anchor is not laid out for it (GitHub #2736). Below 0 where a box begins at its right side or at its bottom. A renderer in which nothing scrolls answers from 0 to 0 (`kit/headless`), and then nothing snaps; one that has no such function does not compile, and the error names it. |
| `lastScrollPosition` | `(browser, document) Point` | agent | Where the viewport was scrolled to as the document was laid out last, or was scrolled to since; the origin for one that was never laid out. It lays nothing out: a session history entry that is left writes the place down, to scroll there again (GitHub #2260). |
| `hitTest` | `(browser, document, point, targets: HitTargets, allocator) Error![]LayoutNode` | agent | elementFromPoint / elementsFromPoint (CSSOM View), and a pointer: `targets` `.pointer`. `.all` finds what a pointer passes through as well (`pointer-events: none`), which CDP's DOM.getNodeForLocation may ask for (GitHub #719). `.topmost`: as `.pointer`, but no more than the first is wanted, so that a layout need not judge the others; it may answer with all of them (GitHub #2278). The id of a Text node may come before that of the element whose box the text is in: the text may be the child of an element that has no box (`display: contents`), which Crane finds from the text. An svg element whose box is at the point is among them whatever its `pointer-events` and its `visibility` are: a shape in it may take the pointer where it does not, and what is in a drawing Crane knows (GitHub #1096). Empty with no layout. |
| `isRendered` | `(browser, document, node) bool` | agent | "being rendered" (HTML), innerText's rendered-text steps; false with no layout. |
| `renderedText` | `(browser, document, node, allocator) Error!?[]u8` | agent | innerText's rendered text; null: Crane uses the spec's not-rendered steps (textContent). |
| `viewport` | `(browser, tab) Viewport` | agent | width, height, devicePixelRatio, visual viewport - CSSOM View, media queries. Default: today's constants. |
| `invalidateLayout` | `(browser, document, node, reason: .tree / .style / .attribute / .text / .inherited / .inserted / .removed / .adopted / .transform, child: LayoutNode) bool` | agent | Crane reports each change of a laid-out document as it happens: `.inserted` / `.removed` the node `child` was inserted into or removed from (`child` `.none` when it makes no box: neither an element nor a Text node; a renderer may read either as `.tree` on `node`), `.tree` the node's flat-tree children otherwise (a move, a slot's assignment, a shadow root), `.style` the element's (and its pseudo-elements') computed style may have changed - every element the style invalidation reaches, and every element inserted or moved under a connected parent that a style was read of before, whose new place may restyle it (one without has no box; the elements under it get no report of their own), `.attribute` an attribute or what is read of it besides its style (a natural size), of an element whose attributes the renderer reads, `.text` a Text node's data, `.inherited` the values its children inherit moved (read each child's style again), `.adopted` the element went to another document (told of each element of what went, from the top): what changes there is not told, so what is kept of it is of no use, wherever it is by the time of the read, `.transform` the element, or a pseudo-element of it, is seen somewhere else and no box is another one (Transforms, above). `child` is `.none` for every reason but `.inserted` and `.removed`. The answer: whether the node's child list, or the Text's data, is read from the source again anyway, so that no other change of it need be told until it is (GitHub #1125; false is always right). The implementation lays out what the reports reach, lazily (the HTML headless renderer: kit/html_layout incremental.zig, which attaches or detaches the one child's boxes and generates the parent's level again only when the anonymous blocks around it change). |
| `forceLayout` | `(browser, document) void` | agent | Before a layout-dependent query that must be current. |
| `setLayoutSource` | `(browser, source: LayoutSource) void` | agent | Once, as the Browser starts, before any other 6.9 call; the source's context outlives every 6.9 call. |
| `discardLayout` | `(browser, document) void` | agent | The document is gone (its unloading cleanup): the implementation frees what it keeps for it. |
| `releaseLayouts` | `(browser, now: Instant, rest_ns) ?u64` | agent | The implementation gives back the boxes and lines of each document that nobody has asked about for `rest_ns` - of all of them for 0, when memory is short - and keeps how far each is scrolled. The next read lays the document out again, and answers as before. The answer: how long until the next one's rest is over, null where no layout is kept. |

CSS environment values are host facts available **without** the `layout` capability. They do not
require boxes or a renderer. The pure CSS layer validates names and index counts; the DOM provider
asks the realm's BrowserPlatform and serializes the finite number into CSS tokens.

| Operation | Signature | Thread | Notes |
|---|---|---|---|
| `cssEnvironmentVariable` | `(browser, tab, variable: CssEnvironmentVariable, x: u32, y: u32) ?f64` | agent, sync | Allocation-free. CSS pixels, except the unitless `preferred_text_scale`. `null` means undefined: `env()` uses its fallback. A defined zero remains a value. `x` and `y` are the horizontal and vertical segment indices; ignored for scalars. |
| `cssEnvironmentRevision` | `(browser, tab) u64` | agent, sync | Allocation-free revision advanced whenever any environment value changes. The style engine checks it on reads and invalidates cached styles when it moves. Immutable defaults return 0. A platform whose revision moves also tells its own layout, which may keep a layout current without reading the revision (6.9, `pulledInputs`; GitHub #585): the testing adapter's setter marks every layout to compare its revision. |

`CssEnvironmentVariable` names every standard variable, with underscores in place of CSS hyphens.
The defaults below follow CSS Env 1, VirtualKeyboard and Window Controls Overlay, checked in Chrome
155, Firefox 158 and Safari 27 on 2026-10-25. A browser without a newer variable does not count as
disagreement with the browser that ships it.

| CSS names | Type / indices | Headless, darwin, linux and initial testing value |
|---|---|---|
| `safe-area-inset-{top,right,bottom,left}` | length / none | `0px` (all three browsers) |
| `safe-area-max-inset-{top,right,bottom,left}` | length / none | `0px` (Chrome ships the newer definition) |
| `keyboard-inset-{top,right,bottom,left,width,height}` | length / none | `0px` (Chrome ships the newer definition) |
| `preferred-text-scale` | number / none | `1` (Chrome ships the newer definition) |
| `titlebar-area-{x,y,width,height}` | length / none | undefined without a window controls overlay |
| `viewport-segment-{width,height,top,right,bottom,left}` | length / exactly two | undefined without a segmented viewport; `(0, 0)` is not an implicit segment |

The host supplies finite values and updates its revision after publishing a change. Segment right
and bottom values are coordinates relative to the viewport origin, not distances from its far edge.
The testing adapter exposes `setCssEnvironmentVariable(browser, tab, variable, x, y, value)` with
`error{OutOfMemory}!void`: overrides are sparse, `null` makes an entry undefined, equal values do not
advance the revision, and allocation failure preserves both the value and revision. Each Browser
owns its overrides. No state is shared between Browsers.

**Current scope:** values are per Browser. The built-in adapters ignore `tab`, and the DOM provider
passes 0. Per-tab values wait for platform recipes step 7's document-to-TabId mapping and event bridge.
The current change signal is the revision queried during style reads; no platform event is needed.

### 6.10 Capabilities offered to pages

Every operation below is per Browser, called on the agent's thread (section 4), and gated on its
capability. "Unsupported path" is what Crane does with the capability `.unsupported`; kit/headless
answers the same if called.

**Native, never Crane's own UI.** Crane draws no prompt, dialog or picker. A platform uses the OS's own
permission requests and native system UI - darwin presents system alerts and the system pickers over
the app's key window - so a page in Crane looks like any other app's request. With no window (headless
or background use) the operation drops its Reply and Crane takes the spec's unsupported path.

#### 6.10.1 Permissions [os_permissions] (section 8)

| Operation | Signature | Notes |
|---|---|---|
| `platformPermissionState` | `(browser, requester, descriptor) PlatformPermission{ governed: bool, state: PermissionState }` | sync. Whether the OS governs the descriptor and, if so, its state - darwin: AVCaptureDevice authorization status for camera and microphone, CLLocationManager's for geolocation, UNUserNotificationCenter's for notifications (not determined = prompt, denied or restricted = denied, authorized = granted); a status the OS answers only asynchronously is cached and refreshed through `permission_changed`. Ungoverned: the platform's default state (Permissions 5.1 step 8; headless: prompt). |
| `requestPermission` | `(browser, requester, descriptors: []const PermissionDescriptor, reply: Reply(PermissionDecisions)) void` | Permissions 5.2 step 3. A governed descriptor: the OS access request (AVCaptureDevice requestAccess, CLLocationManager authorization, UNUserNotificationCenter requestAuthorization); the OS presents whatever it presents, remembers the answer and returns granted or denied - Crane asks nothing of its own. An ungoverned descriptor in the prompt state: the platform's policy (headless and linux: denied; testing: decision 9). Unsupported: every descriptor denied. |
| `cancelRequest` | `(browser, id: RequestId) void` | Any pending request (section 4). |

#### 6.10.2 Dialogs, printing and windows

| Operation | Capability | Signature | Unsupported path |
|---|---|---|---|
| `runSimpleDialog` | simple_dialogs | `(browser, requester, request: *const DialogRequest{ kind: alert/confirm/prompt/beforeunload, message, default }, reply: Reply(DialogResult))` - asked only when HTML 8.9.1's WebDriver BiDi user prompt handler is "none"; Crane pauses (section 4) | "cannot show simple dialogs": alert returns, confirm false, prompt null |
| `printDocument` | printing | `(browser, requester, reply: Reply(void))` - HTML 8.9.2 | the printing steps end without output |
| `createTopLevelTraversable` | windows | `(browser, requester, request: *const TraversableRequest{ url, features, noopener }) TraversableDecision{ allow, block }` - HTML 7.2.2.1 window open steps, "the rules for choosing a navigable" (popup blocking) | allow |
| `traversableChanged` | windows | `(browser, tab, change: created(opener) / closed / activated) void` | ignored |
| `windowRect`, `requestWindowRect` | windows | `(browser, tab) Rect`, `(browser, tab, rect) void` - outerWidth, screenX; moveTo/resizeTo (CSSOM View) | the viewport's rect; requests ignored |
| `printConsoleMessage` | (required) | `(browser, source: ConsoleSource{ tab or worker }, level, text: Str) void` - Console Standard 2.3 Printer | kit default: stderr |

#### 6.10.3 File pickers [file_picker]

| Operation | Signature | Notes |
|---|---|---|
| `showFilePicker` | `(browser, requester, options: *const FilePickerOptions{ mode: open/open_multiple/save/directory, accept, capture, suggested_name }, reply: Reply(PickedFiles))` | HTML 4.10.5.1.17 File Upload state and "show the picker, if applicable"; showPicker(); File System Access's pickers. Unsupported: none chosen - `cancel` (input), AbortError (File System Access). |
| `readPickedFile` | `(browser, file: FileToken, offset: u64, length: u32, mode: PickedFileReadMode, reply: Reply(PickedFileRead))` | Reading a picked File's bytes (FileReader, Blob.stream, uploads) - files stay where the OS keeps them (a document provider on iOS). `PickedFileRead` carries `status: ok | not_found | not_readable` and `bytes`, so callers map missing files to `NotFoundError` and modified/unreadable files to `NotReadableError`. `mode`: `.snapshot` reads the file only while it is the one that was chosen (its size and modification time as they were: File API 7.1, a changed snapshot state is `.not_readable`); `.unchecked` reads it as it now is - for the consumers that upload or store a changed file's new bytes (form submission, fetch, XMLHttpRequest, sendBeacon, IndexedDB: the user's ruling blobsrc2-9, the browser majority; Crane's one switch is dom.blob_bytes.readModeFor). A file that is gone is `.not_found` either way. |
| `releasePickedFile` | `(browser, file: FileToken) void` | A token never released is let go at the Browser's end. |
| `userFile` | `(browser, path: Str, reply: Reply(PickedFile))` | A file the HOST chose by its path, with no picker: a remote end's DOM.setFileInputFiles (Blink's FileInputType::SetFilesFromPaths), an automation's "set input files". The same PickedFile a picker answers, its token read by `readPickedFile`. Dropped when the path names no regular file. kit/posix/user_files keeps the path and the size and modification time it had; a read of a file gone answers `.not_found` and one changed since answers `.not_readable`. |
| `userDirectory` | `(browser, path: Str, reply: Reply(PickedFiles))` | The regular files under a directory the host chose (an input with webkitdirectory: Blink's SetFilesFromDirectory), each with its token and `relative_path` - the directory's name, then the path under it, '/'-separated (File's webkitRelativePath) -, and each empty directory under it (`is_empty_directory`, with no token), for a page that goes through a directory which was dropped on it. kit/posix sorts them by relative path; Chrome lists them in file-system order. |

darwin, linux and the testing platform declare file_picker `.emulated` (kit/posix/user_files, a token table per
Browser): `userFile` and `userDirectory` answer, `showFilePicker` answers none chosen (no picker UI - an input's
picker is dismissed with `cancel`). kit/headless, and so a platform built without it, is `.unsupported`.

#### 6.10.4 Screen and system state (required; defaults allowed)

| Operation | Signature | Notes |
|---|---|---|
| `primaryScreen` | `() ScreenInfo` | sync, any thread: the screen that a window stands on unless somebody has put it elsewhere, asked beside all Browsers (CDP's Emulation.getScreenInfos; GitHub #2377). Default: as `screenInfo`. |
| `screenInfo` | `(browser) ScreenInfo` | sync, the platform's current snapshot: width, height, availWidth/Height, colorDepth, pixelDepth, devicePixelRatio, orientation type and angle (CSSOM View 2.3 and 4.3; Screen Orientation). Darwin reads UIScreen/NSScreen on the main queue and caches; changes arrive as events (section 7). Default: 1920x1080 (src/webidl/impls/Screen.zig:42-46). |
| `isOnline` | `(browser) bool` | HTML 8.10.1.3. Default true. |
| `userPreferences` | `(browser) UserPreferences` | prefers-color-scheme, -reduced-motion, -contrast, -reduced-transparency, forced-colors (Media Queries 5 section 12). The built-in platforms answer the Browser's `BrowserOptions.preferences` (3.1, kit/browser_state): the embedder's, never the OS appearance. Default: light, no-preference, no forced colors. |
| `systemVisibility` | `(browser, tab) Visibility` | HTML's system visibility state. Default visible (docs/instances.md). |
| `displayRefreshInterval` | `(browser, tab) u64` | Any thread. The refresh interval (ns) of the display the tab is on - HTML's rendering opportunities account for "hardware refresh rate constraints". Crane's frame clock (src/browser/rendering.zig) puts the tab's rendering opportunities, and its dedicated workers' animation frames, on a grid of this interval, on demand. Default 60 Hz (16,666,667 ns); the testing platform answers 60 Hz, so WPT's frames are deterministic intervals. PLANNED, not declared: a `display_link` capability for a host that drives frames itself (darwin CADisplayLink, a host compositor) - Crane asks it to start and stop frames and it posts a frame event per vsync (the shape of WebKit's DisplayRefreshMonitor and Blink's BeginFrame source); this emulated grid stays its fallback. It lands with its first real implementation. |
| `screenDetails` [screen_details] | `(browser, requester, reply: Reply(ScreenList))` | Window Management. Unsupported: a single screen from `screenInfo`. |

#### 6.10.5 Media

| Operation | Capability | Signature | Unsupported path |
|---|---|---|---|
| `mediaCanPlayType` | media_decoding | `(browser, mime: Str) MediaSupport{ unsupported, maybe, probably }` - HTML canPlayType | "" |
| `openMediaDecoder` | media_decoding | `(browser, mime: Str) Error!*MediaDecoder` | NotSupported |
| `pushMediaData` | media_decoding | `(decoder, bytes: Bytes, end_of_stream: bool, metadata: *MediaMetadata) MediaResult{ need_more, unsupported, decode_error, metadata, current_data }` - synchronous; writes `metadata` on `metadata` and `current_data`: the duration, the frame's size, and how many audio and video tracks it has found so far, which are the element's `audioTracks` and `videoTracks` | - |
| `mediaVideoSize` | media_decoding | `(decoder, seconds: f64, size: *VideoSize) bool` - the intrinsic size at a position, so the element follows a size change during playback (added in step 0: the contract omitted it) | false |
| `closeMediaDecoder` | media_decoding | `(decoder) void` | - |
| `imageMimeTypeSupported` | image_decoding | `(essence: Str) bool` - whether the adapter decodes this parsed, lowercase MIME essence. Pure, no allocation, I/O, state or cache; synchronous on any thread. HTML uses it to select a picture source before fetching. The query and decoder must agree; kit/image_decoding uses one table for both. | false |
| `decodeImage` | image_decoding | `(allocator, mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!DecodedImage` - one complete resource to `DecodedImage{ width, height, pixels, status, empty, space, converted }`: RGBA8, straight alpha, rows top down, in the colours that the file says its numbers are (an ICC profile of three primaries and a curve for each, or of a table, also for a JPEG in four inks, or a PNG's or an AVIF's H.273 numbers; one that says nothing, or something else, is sRGB's), as sRGB's numbers, where `limits.colors` is `srgb_or_p3` and the picture has colours that sRGB has none for as Display P3's, which `space` says, and where it is `as_in_file` as they stand there (GitHub #2011), an animated image's default image; `pixels` OWNED. Once a decoder knows the dimensions, data that ends early or goes bad is not an error but a PARTIAL image (lane imgpart, as every browser treats it: load fires, the decoded part is drawn): the pixels decoded before that point, the rest transparent black, `status` `ImageDecodeStatus{ complete, truncated, corrupt }`, and `empty` true when the decode reached no pixel data at all (false when the platform cannot tell). Where the dimensions become known is the format's, as the browsers place it (kit/image_decoding's decoders: PNG at its first IDAT chunk, GIF at its first image descriptor, BMP after its headers, masks and colour table, WebP at the header of its picture, or of an animation once its first frame is whole, AVIF once the boxes that describe its picture are). Of a WebP or an AVIF whose picture ends early or goes bad the decoded part is nothing, as in Chrome, and for a WebP in Firefox: `empty`, with its size. `mime` is the type Crane determined (MIME Sniffing's image rules run above); the platform does not sniff. Stateless, synchronous, any thread, no BrowserPlatform (HTML decodes in parallel). `ImageLimits{ max_dimension, max_pixels }` are Crane's (decision 19): a larger header is `TooLarge` before any pixel memory. `ImageError = error{ OutOfMemory, NotSupported, UnsupportedFormat, Corrupt, TooLarge }` - `Corrupt` only when the dimensions cannot be obtained (HTML's "corrupted in some fatal way such that the image dimensions cannot be obtained") | every image broken |
| `decodeImage` | image_decoding | `(allocator, mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!DecodedImage` - one complete resource to `DecodedImage{ width, height, pixels, status, empty, space, converted }`: RGBA8, straight alpha, rows top down, in the colours that the file says its numbers are (an ICC profile of three primaries and a curve for each, or of a table, also for a JPEG in four inks, or a PNG's or an AVIF's H.273 numbers; one that says nothing, or something else, is sRGB's), as sRGB's numbers, where `limits.colors` is `srgb_or_p3` and the picture has colours that sRGB has none for as Display P3's, which `space` says, and where it is `as_in_file` as they stand there (GitHub #2011), an animated image's default image; `pixels` OWNED. Once a decoder knows the dimensions, data that ends early or goes bad is not an error but a PARTIAL image (lane imgpart, as every browser treats it: load fires, the decoded part is drawn): the pixels decoded before that point, the rest transparent black, `status` `ImageDecodeStatus{ complete, truncated, corrupt }`, and `empty` true when the decode reached no pixel data at all (false when the platform cannot tell). Where the dimensions become known is the format's, as the browsers place it (kit/image_decoding's decoders: PNG at its first IDAT chunk, GIF at its first image descriptor, BMP after its headers, masks and colour table). `mime` is the type Crane determined (MIME Sniffing's image rules run above); the platform does not sniff. Stateless, synchronous, any thread, no BrowserPlatform (HTML decodes in parallel). `ImageLimits{ max_dimension, max_pixels }` are Crane's (decision 19): a larger header is `TooLarge` before any pixel memory. `ImageError = error{ OutOfMemory, NotSupported, UnsupportedFormat, Corrupt, TooLarge }` - `Corrupt` only when the dimensions cannot be obtained (HTML's "corrupted in some fatal way such that the image dimensions cannot be obtained") | every image broken |
| `decodeImageMetadata` | image_decoding | `(mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!ImageMetadata` - the header only: `ImageMetadata{ width, height, sizeless, ratio }`, the size `decodeImage` gives (after EXIF orientation; an animated image's canvas), with no pixel memory allocated. `sizeless`: the file gives no size (an SVG with neither `width` nor `height`), the two are the default 300 by 150, and `ratio` is its `viewBox`'s, or 0 (GitHub #1277). The contract that makes the two interchangeable: it fails exactly when `decodeImage` on the same arguments would, with the same error (OutOfMemory aside), and otherwise its size is `decodeImage`'s; kit/image_decoding runs each decoder's own header walk (tests/platform/imgdecode1_metadata_test.zig pins it at every cut of every fixture). HTML's image steps read it at fetch end (load or error, natural size) and decode the pixels later, only for a canvas or img.decode() - Gecko's metadata decode (RasterImage::DecodeMetadata), Blink's metadata decoder (DeferredImageDecoder::SetDataInternal) [ruling imgdecode1-1]. `bytes` BORROWED; stateless, synchronous, any thread | every image broken |
| `decodeImage` | image_decoding | `(allocator, mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!DecodedImage` - one complete resource to `DecodedImage{ width, height, pixels, status, empty, space, converted }`: RGBA8, straight alpha, rows top down, in the colours that the file says its numbers are (an ICC profile of three primaries and a curve for each, or of a table, also for a JPEG in four inks, or a PNG's or an AVIF's H.273 numbers; one that says nothing, or something else, is sRGB's), as sRGB's numbers, where `limits.colors` is `srgb_or_p3` and the picture has colours that sRGB has none for as Display P3's, which `space` says, and where it is `as_in_file` as they stand there (GitHub #2011), an animated image's default image; `pixels` OWNED. Once a decoder knows the dimensions, data that ends early or goes bad is not an error but a PARTIAL image (lane imgpart, as every browser treats it: load fires, the decoded part is drawn): the pixels decoded before that point, the rest transparent black, `status` `ImageDecodeStatus{ complete, truncated, corrupt }`, and `empty` true when the decode reached no pixel data at all (false when the platform cannot tell). Where the dimensions become known is the format's, as the browsers place it (kit/image_decoding's decoders: PNG at its first IDAT chunk, GIF at its first image descriptor, BMP after its headers, masks and colour table, WebP at the header of its picture, or of an animation once its first frame is whole). Of a WebP whose picture ends early or goes bad the decoded part is nothing, as in Chrome and Firefox: `empty`, with its size. `mime` is the type Crane determined (MIME Sniffing's image rules run above); the platform does not sniff. Stateless, synchronous, any thread, no BrowserPlatform (HTML decodes in parallel). `ImageLimits{ max_dimension, max_pixels }` are Crane's (decision 19): a larger header is `TooLarge` before any pixel memory. `ImageError = error{ OutOfMemory, NotSupported, UnsupportedFormat, Corrupt, TooLarge }` - `Corrupt` only when the dimensions cannot be obtained (HTML's "corrupted in some fatal way such that the image dimensions cannot be obtained") | every image broken |
| `decodeImageMetadata` | image_decoding | `(mime: Str, bytes: Bytes, limits: ImageLimits) ImageError!ImageMetadata` - the header only: `ImageMetadata{ width, height }`, the size `decodeImage` gives (after EXIF orientation; an animated image's canvas), with no pixel memory allocated. The contract that makes the two interchangeable: it fails exactly when `decodeImage` on the same arguments would, with the same error (OutOfMemory aside), and otherwise its size is `decodeImage`'s; kit/image_decoding runs each decoder's own header walk (tests/platform/imgdecode1_metadata_test.zig pins it at every cut of every fixture). HTML's image steps read it at fetch end (load or error, natural size) and decode the pixels later, only for a canvas or img.decode() - Gecko's metadata decode (RasterImage::DecodeMetadata), Blink's metadata decoder (DeferredImageDecoder::SetDataInternal) [ruling imgdecode1-1]. `bytes` BORROWED; stateless, synchronous, any thread | every image broken |
| `imageEncodingMimeTypeSupported` | image_encoding | `(essence: Str) bool` - whether the adapter encodes this lowercase MIME essence (HTML 4.12.5.5 asks before falling back to PNG; Crane lowercases the requested type and compares it whole, unparsed, as Blink and WebKit do). Pure, no allocation, I/O, state or cache; synchronous on any thread. The query and the encoder must agree; kit/image_encoding uses one table for both. | false |
| `encodeImage` | image_encoding | `(allocator, mime: Str, source: EncodeSource, quality: f64) ImageEncodeError!Bytes` - one bitmap, `EncodeSource{ width, height, pixels, rows, space }` (RGBA8, straight alpha, rows top down, sRGB, or in a PNG Display P3, which the file then says; `pixels` BORROWED, width * height * 4 bytes - Crane unpremultiplies a 2D context's bitmap above the protocol; or `rows`, a `RowSource{ context, rowsFrom, is_opaque }` that is asked for them in order, some at a time, so that the picture of a long page is never there whole: PNG needs none of the pixels again, JPEG none above 16 million, WebP all of them), to one file of type `mime`, OWNED by `allocator`. `quality` is HTML's 0.0-1.0 quality level for a format that has one, negative for the platform's default. A format that records resolution or a colour space records 96 dpi and sRGB (HTML 4.12.5.5; kit/image_encoding's PNG: pHYs 3780 px/m and an sRGB chunk). Stateless, synchronous, any thread (HTML serializes "in parallel"). `ImageEncodeError = error{ OutOfMemory, NotSupported, UnsupportedFormat, TooLarge }` - `UnsupportedFormat` for a type the adapter does not encode or pixels of the wrong length, `TooLarge` for dimensions the format cannot hold (PNG: zero or above 2^31 - 1), refused before anything is allocated | NotSupported: the serialization is null |
| `decodeFont` | font_decoding | `(allocator, bytes: Bytes, postscript_name: Str, limits: FontLimits) FontError!DecodedFont` - one complete web font resource (sfnt, collection, WOFF, WOFF2), validated as the browsers' sanitizers do (kit/sfnt on every built-in platform: OTS's checks of the container and of the tables a face needs; Google woff2's decoder) and described: `DecodedFont{ family, style_name, full_name, postscript_name, weight, style, stretch, metrics, matched_name, strings, letters }`, the names the font's own (the name table's US English record, CSS Fonts 4 4.3.3.1), `strings` OWNED (`deinit`). `letters`, a `FontLetters`, OWNED too (`takeLetters` hands it on), is what a text in the font is measured with: `at(FontAxes{ weight, width, slant, italic, size, settings })` gives the `FontAdvances` of one place of a variable font's axes, the advances of its characters by pages of 256, the pairs that its kerning has and its ligatures, in 1/2048 em (`size` null: the font's own optical size). It is read with the font, once, and has an end in bytes for each face, whatever the file says: 256 KiB of pages at one place, 128 KiB of pairs - a font with more has those of its European letters, or its advances alone -, 8,192 words and 1,024 pairs of ligatures. Null from a platform that does not read it: such a text is measured in the next installed font. `FontMetrics{ units_per_em, ascent, descent, line_gap, x_height, cap_height, zero_advance, zero_vertical_advance, ideographic_advance, ideographic_vertical_advance, hanging_baseline, ideographic_baseline }` in font units; each of the last eight a `FontUnits{ value, present }` - absent when the font lacks the table or glyph, and the caller applies CSS's fallback (never a guess). A collection's face is the one whose PostScript name is `postscript_name` (the src URL's fragment, CSS Fonts 4 4.3.2), else the first, `matched_name` saying which - WebKit's behaviour, decided mechanism by mechanism. No partial result: data that ends early is `Corrupt`. `FontLimits{ max_bytes, max_sfnt_bytes }` are Crane's (`TooLarge` before anything is decompressed). `FontError = error{ OutOfMemory, NotSupported, UnsupportedFormat, Corrupt, TooLarge }`. Stateless, synchronous, any thread | the load fails |
| `openTypeFont` | font_decoding | `(allocator, bytes: Bytes, postscript_name: Str, limits: FontLimits) FontError!Bytes` - the face that `decodeFont` gives of the same bytes, as an OpenType file of its own, OWNED: what the letters of a page's picture are drawn from, and what a PDF takes a font from (GitHub #717). A WOFF or WOFF2 file is unpacked, a collection's face stands alone, and it has been through the same checks. Stateless, synchronous, any thread | the letters of that font are not drawn |
| `genericFontFace` | font_decoding | `(allocator, generic: GenericFontFamily, request: FontRequest) FontError!?DecodedFont` - the face the platform maps a CSS generic family to (CSS Fonts 4 2.1.5), null when none (the ui-* families on platforms without them). `FontRequest{ weight, style, oblique_angle, stretch, language }`; `oblique_angle` in degrees, positive clockwise, meaningful for an oblique style (14 for a plain `oblique`) - the built-in platforms match by style class | no metrics: CSS's fallbacks |
| `installedFontFace` | font_decoding | `(allocator, family: Str, request: FontRequest) FontError!?DecodedFont` - an installed family's face nearest the request (CSS Fonts 4 5.1: names compared caselessly), null when the family is not installed | no installed family |
| `localFontFace` | font_decoding | `(allocator, face_name: Str) FontError!?DecodedFont` - the installed face an @font-face src's local() names: its full name or PostScript name (CSS Fonts 4 4.3.3.1), null when none | local() matches nothing |
| `localFontFile` | font_decoding | `(allocator, face_name: Str) FontError!?Bytes` - the file of the font that a rule's `local()` names, by its full name or its PostScript name, in small letters or in capitals (CSS Fonts 4 4.3.3.1), OWNED; null when none is called so. Of the fonts that a `font-family` finds by the name of their family: on the built-in platforms Crane's own, and no font of the machine (docs/deviations.md; GitHub #1725). Stateless, synchronous, any thread | local() matches nothing |
| `systemFont` | font_decoding | `(allocator, keyword: SystemFontKeyword, language: Str) FontError!SystemFont` - a system font keyword's values (CSS Fonts 4 2.7): `SystemFont{ family, system_ui, size, style, oblique_angle, weight, stretch, strings }`; an empty family (initial) and a zero size (medium) where the platform has no preference; `system_ui` when the family is the face system-ui maps to | 2.7's initial values |
| `fallbackFont` | font_fallback | `(request: *const FallbackRequest, out: *FallbackFont) bool` - the font of the machine for one character that neither the page's own fonts nor the renderer's have (CSS Fonts 4 5.2 step 7), by the language, the weight, the feet and the slope of its text, and whether that is in one width: an OpenType file with outlines, mapped and not read, how far the character takes the line on, and how high the lines of the font are. For an emoji that is to be a picture (`in_colours`) it is one whose letters have colours (`CBDT`, `sbix`, `COLR`), and for any other character such a font comes behind all others. False where the machine has none, and where `PlatformOptions.without_font_fallback` said so. The answer to one question stands for as long as the process runs (GitHub #2048) | an empty frame |
| `mediaDecodingInfo` | media_capabilities | `(browser, config) DecodingInfo` | supported false |
| `openCodec`, `codecInput`, `codecFlush`, `closeCodec` | webcodecs | `(browser, config: *const CodecConfig, output: CodecSink) Error!*Codec`, `(codec, chunk, reply: Reply(void))`, `(codec, reply)`, `(codec)` | isConfigSupported false; configure NotSupportedError |
| `requestKeySystemAccess`, `createKeySession`, `keySessionGenerateRequest`, `keySessionUpdate`, `closeKeySession` | encrypted_media | each with a Reply; messages as events | requestMediaKeySystemAccess NotSupportedError |
| `enumerateMediaDevices` | camera or microphone | `(browser, requester, reply: Reply(MediaDeviceList))` - raw ids and labels; Crane salts and hashes ids per origin and applies "device information exposure" (Media Capture and Streams) | an empty list |
| `openCaptureSource` | camera / microphone | `(browser, requester, request: *const CaptureRequest{ kind, device_id, constraints }, reply: Reply(CaptureOpened))` | NotFoundError |
| `captureSettings`, `captureCapabilities`, `applyCaptureConstraints` | camera / microphone | `(source) TrackSettings`, `(source) TrackCapabilities`, `(source, constraints, reply: Reply(ConstraintResult))` | - |
| `setCaptureSink`, `closeCaptureSource` | camera / microphone | `(source, sink: FrameSink) void` (frames to Crane, any thread), `(source) void` | - |
| `chooseDisplaySurface` | screen_capture | `(browser, requester, options, reply: Reply(CaptureOpened))` - getDisplayMedia | NotAllowedError |
| `openAudioOutput`, `writeAudio`, `audioOutputLatency`, `closeAudioOutput` | audio_output | `(browser, requester, format, device_id: ?Str) Error!*AudioOutput`, `(output, frames: Bytes) usize`, `(output) f64`, `(output) void` | no output device: media plays silently, AudioContext renders to no sink |
| `selectAudioOutput` | audio_output | `(browser, requester, reply: Reply(?MediaDeviceInfo))` - Audio Output Devices | NotAllowedError |
| `speechVoices`, `speak`, `pauseSpeech`, `resumeSpeech`, `cancelSpeech` | speech_synthesis | `(browser, allocator) ![]Voice`, `(browser, utterance, reply: Reply(SpeechEnd))`, ... | no voices; `error` "synthesis-unavailable" |
| `startRecognition`, `stopRecognition` | speech_recognition | results as events | `error` "service-not-allowed" |
| `setMediaSession` | media_session | `(browser, tab, metadata, playback_state, actions) void` | ignored |
| `enterPictureInPicture`, `exitPictureInPicture` | picture_in_picture | Reply-based | NotSupportedError |
| `startPresentation`, `watchRemotePlaybackAvailability` | presentation / remote_playback | Reply-based | NotFoundError / NotSupportedError |

#### 6.10.6 Clipboard [clipboard] (decision 8)

| Operation | Signature | Notes |
|---|---|---|
| `readClipboard` | `(browser, requester, types: []const Str, reply: Reply(ClipboardItems))` | Clipboard API read()/readText() and a paste; darwin reads NSPasteboard / UIPasteboard on the main queue, where iOS shows its own paste prompt. The Async Clipboard API's permission rules (clipboard-read, user activation) are Crane's, above. |
| `writeClipboard` | `(browser, requester, items: *const ClipboardItems, reply: Reply(void))` | write()/writeText() and execCommand copy/cut (which do not wait for the reply). |

A read's `ClipboardItems` also carries the contents' provenance (lane clip1, the integrator's ruling
clip1-1, 2026-12-05): `origin`, the serialized origin of the document whose write put them there - the
writer's `Requester.origin` - or empty when they came from outside the Browser; and `change_count`, the
Clipboard API's "clipboard change count" (section 4), which every write moves (NSPasteboard.changeCount,
GetClipboardSequenceNumber). Crane reads another origin's data only behind the paste confirmation
Firefox and Safari show (none headless: refused) and same-origin data without one, as Gecko's data
principal check (widget/nsBaseClipboard.cpp GetDataSnapshot) and WebKit's pasteboard origin check
(UIProcess/mac/WebViewImpl.mm requestDOMPasteAccess) do; a ClipboardItem from read() fetches its data
at getType() and rejects once the count moved (7.2.3). Both are ignored on a write.

Unsupported: read and write reject with NotAllowedError. Every built-in platform - darwin, linux (D2,
the user 2026-11-09) and testing - uses kit/memory_clipboard per Browser, as headless Chrome keeps an
in-memory clipboard (components/headless/clipboard/headless_clipboard.cc, a ui::ClipboardNonBacked that
headless/lib/browser/headless_browser_main_parts.cc installs); so does a third-party platform with no
system clipboard (a display-less server). Deviation, the `.emulated` constant's: nothing leaves the
Browser and nothing another application copies arrives.

#### 6.10.7 Notifications, push and background work

| Operation | Capability | Signature | Unsupported path |
|---|---|---|---|
| `showNotification`, `closeNotification`, `maxNotificationActions` | notifications | `(browser, requester, notification, reply: Reply(bool))`, `(browser, id) void`, `(browser) u32` - Notifications 2.6; clicks and closes as events | not shown (permission denied through the model) |
| `pushSubscribe`, `pushUnsubscribe`, `pushSubscription` | push | Reply-based; messages as events | the Push API's no-push-service rejection |
| `registerBackgroundSync`, `startBackgroundFetch` | background_sync / background_fetch | Reply-based | the registration rejects |
| `setAppBadge` | badging | `(browser, requester, value: ?u64) void` | nothing shown |
| `registerProtocolHandler` | protocol_handlers | `(browser, requester, scheme, url) void` - HTML 8.10.1.4 | ignored, as the spec permits |

#### 6.10.8 Location, sensors and device state

| Operation | Capability | Signature | Unsupported path |
|---|---|---|---|
| `currentPosition`, `watchPosition`, `clearWatch` | geolocation | `(browser, requester, options, reply: Reply(PositionResult))`, `(browser, requester, options) Error!WatchId` (positions as events), `(browser, id) void` | POSITION_UNAVAILABLE |
| `startSensor`, `stopSensor` | sensors (per `SensorType`: accelerometer, gyroscope, magnetometer, ambient light, orientation, proximity, geolocation sensor) | `(browser, requester, type, frequency) Error!*SensorHandle` (readings as events), `(sensor) void` | `error` with NotReadableError |
| `startDeviceOrientation`, `stopDeviceOrientation` | device_orientation | readings as events | no events |
| `batteryStatus` | battery | `(browser) BatteryStatus` (changes as events) | the Battery Status default (charging, level 1.0) |
| `vibrate` | vibration | `(browser, pattern: []const u32) bool` | the "no vibration mechanism" path |
| `connectionInfo` | network_information | `(browser) ConnectionInfo` | type "unknown" |
| `startPressureObserver`, `stopPressureObserver` | compute_pressure | readings as events | NotSupportedError |
| `devicePosture` | device_posture | `(browser) Posture` | "continuous" |
| `startIdleDetection`, `stopIdleDetection` | idle_detection | states as events | NotAllowedError |

#### 6.10.9 Devices [usb, hid, serial, bluetooth, nfc, midi, gamepad]

One channel shape for every device kind, with a request union per kind:

| Operation | Signature | Notes |
|---|---|---|
| `chooseDevice` | `(browser, requester, kind, filters: *const DeviceFilters, reply: Reply(?DeviceInfo))` | the chooser: requestDevice / requestPort / Bluetooth requestDevice. Unsupported: none chosen (NotFoundError). |
| `grantedDevices` | `(browser, requester, kind, reply: Reply(DeviceList))` | getDevices() / getPorts(). Unsupported: empty. |
| `openDevice`, `closeDevice` | `(browser, device: DeviceId, reply: Reply(*DeviceHandle))`, `(handle) void` | |
| `deviceRequest` | `(handle, request: *const DeviceRequest, reply: Reply(DeviceResponse))` | `DeviceRequest` = USB control/bulk/interrupt/isochronous transfers and configuration; HID reports and feature reports; serial read/write/signals; Bluetooth GATT discovery, read, write, notifications; NFC read/write; MIDI send. Input (HID reports, GATT notifications, NFC readings, MIDI messages, disconnects) arrives as events. |
| `gamepads` | `(browser, out: []GamepadState) usize` | The gamepads that are connected, as they stand now, in the Gamepad specification's terms; how many there are. A new answer is told as `gamepads_changed`. Any thread. Unsupported: none. |
| `supplyGamepads` | `(browser, pads: []const GamepadState) Error!void` | The embedder's gamepads, all of them (`Browser.setGamepads`, `crane_browser_set_gamepads`): what `gamepads` answers from here on. Any thread. Unsupported: NotSupported. |
| `playGamepadEffect`, `stopGamepadEffect` | `(browser, device, effect: *const GamepadEffect) bool`, `(browser, device) void` | A page's vibration, in place of the one that the pad plays, and its stop. Crane counts the time itself. |
| `hearGamepadEffects` | `(browser, listener: ?*const GamepadEffectListener) void` | Who moves the motors of the embedder's gamepads: the Browser, which tells its host (`host_events` `gamepad_effect`, `CRANE_EVENT_GAMEPAD_EFFECT`). |

#### 6.10.10 Payments, credentials, sharing, input and UI

| Operation | Capability | Signature | Unsupported path |
|---|---|---|---|
| `canMakePayment`, `showPayment`, `completePayment`, `abortPayment` | payment | Reply-based (Payment Request) | show() NotSupportedError |
| `createCredential`, `getCredential`, `platformAuthenticatorAvailable` | webauthn | Reply-based (WebAuthn, Credential Management) | NotAllowedError; availability false |
| `requestIdentityCredential` | identity_credentials | Reply-based (FedCM, Digital Credentials) | NetworkError / NotAllowedError as each spec says |
| `canShare`, `share` | share | `(browser, data) bool`, `(browser, requester, data, reply: Reply(bool))` (Web Share) | canShare false; share rejects |
| `contactProperties`, `selectContacts` | contacts | Reply-based (Contact Picker) | empty properties; select rejects |
| `requestFullscreen`, `exitFullscreen` | fullscreen | `(browser, requester, tab, reply: Reply(bool))`, `(browser, tab) void` (specs/whatwg/fullscreen.md) | the fullscreen error path (rejects with TypeError) |
| `requestPointerLock`, `exitPointerLock` | pointer_lock | Reply-based | `pointerlockerror` |
| `lockKeys`, `unlockKeys` | keyboard_lock | Reply-based | rejects |
| `keyboardLayoutMap` | keyboard_map | `(browser, reply: Reply(KeyboardMap))` | an empty map |
| `requestWakeLock`, `releaseWakeLock` | wake_lock | Reply-based (Screen Wake Lock) | NotAllowedError |
| `openEyeDropper` | eyedropper | Reply-based | AbortError |
| `queryLocalFonts` | local_fonts | Reply-based (Local Font Access) | an empty list |
| `showVirtualKeyboard`, `hideVirtualKeyboard` | virtual_keyboard | geometry as events | no-op |

### 6.11 Address space [address_space]

Reserved address space, committed and decommitted in place: what each Browser's heap is made of
(runtime.BrowserScope.Heap; tmp/redesign/node-memory-architecture.md 6.6 as amended by
node-memory-plan-v2.md). PartitionAlloc's page allocator is the model (page_allocator.h,
page_allocator_internals_posix.h at Chromium 145), as V8 takes its pages from the embedder's
`v8::PageAllocator`. Offsets and lengths are multiples of `pageSize()`, a run-time value (4 to 64 KiB
on aarch64-linux). Any thread; a range is its owner's.

| Operation | Signature | Notes |
|---|---|---|
| `pageSize` | `() usize` | The unit of every offset and length here (std.heap.pageSize). |
| `reserveAddressSpace` | `(size, alignment, alignment_offset, label: AddressLabel) Error!AddressRange` | Inaccessible and uncommitted; `base` is `alignment_offset` above a multiple of `alignment`. Random exact-size aligned hints first (consecutive reservations do not reuse the released address: oss review R12, appendix P4), then over-reserve and trim (PartitionAlloc's AllocPagesWithAlignOffset); no hints under ThreadSanitizer. OutOfMemory when the address space or RLIMIT_AS has no room. OWNED until released. |
| `labelAddressSpace` | `(range, offset, length, label) void` | Renames an uncommitted part, once, at reservation: darwin maps it again in place with the label's tag; Linux names the VMA (PR_SET_VMA_ANON_NAME, Linux 5.17+, else absent) and applies the label's huge-page advice. Best effort. |
| `commitPages` | `(range, offset, length) Error!void` | Readable and writable, memory accounted: mprotect, never MAP_FIXED over a live range (oss R24); darwin then MADV_FREE_REUSE, or a recycled page stays out of the footprint (oss R3; appendix P1 measured 64 of 64 MiB missing). |
| `decommitPages` | `(range, offset, length) Error!void` | The memory goes back, the pages stay accessible: darwin MADV_FREE_REUSABLE with an MADV_DONTNEED fallback (it "sometimes fails"), Linux MADV_DONTNEED. The part must be committed and writable throughout - REUSABLE fails with EPERM on an inaccessible page or a range with one - so decommit BEFORE protecting, and never across an uncommitted super page. An error when the OS refused both. A decommitted page reads zero on Linux and zero or its old bytes on darwin. |
| `protectPages` | `(range, offset, length, access: PageAccess) Error!void` | none / read / read_write; contents kept. |
| `releaseAddressSpace` | `(range) void` | Once, at the owner's end. |

| `AddressLabel` | darwin VM tag (vmmap, footprint) | Linux `/proc/<pid>/maps` | Linux THP |
|---|---|---|---|
| `node_cage` | 240 ("App-Specific Tag 1") | `[anon:crane-node-cage]` | MADV_NOHUGEPAGE (oss R4, appendix P3: 512 kB live cost 64 MiB under `always`) |
| `objects` | 241 | `[anon:crane-objects]` | the system's |
| `bytes` | 242 | `[anon:crane-bytes]` | the system's |
| `heap_metadata` | 243 | `[anon:crane-heap]` | the system's |

kit/posix implements the group for darwin and Linux, by the target it is built for; darwin, linux and testing
alias it. kit/headless answers NotSupported, and a Browser on such a platform fails `Browser.init` cleanly.

### 6.12 Remote debugging and MCP transport [devtools_transport]

TCP listeners, accepted streams, inherited pipes (`--remote-debugging-pipe` / `--mcp` stdio) and server-side
TLS 1.2/1.3 for CDP and Streamable HTTP MCP (src/devtools; tmp/plans/mcp1-design.md section 3). Blocking calls
made from the remote end's own threads; waits take a `DevtoolsWake` so shutdown wakes them without polling.

| Operation | Signature | Notes |
|---|---|---|
| `devtoolsWakeNew` / `devtoolsWake` / `devtoolsWakeClose` | `() Error!DevtoolsWake`, `(wake) void`, `(wake) void` | Cross-thread wake pipe ending `devtoolsAccept`, `devtoolsReadOrWake`, `devtoolsWriteOrWake`, `devtoolsTlsAccept` and `devtoolsTlsRead`. |
| `devtoolsListen` | `(port: u16) Error!DevtoolsListener` | Binds `127.0.0.1:port` (0: any free port). CDP's loopback-only listener. |
| `devtoolsListenAddress` | `(host: Str, port: u16) Error!DevtoolsListener` | Binds loopback (`""`, `"localhost"`, `"127.0.0.1"`, `"::1"`) or an explicit IPv4/IPv6 literal (`"0.0.0.0"`, `"::"`, interface IP); refuses non-IP hostnames (`AccessDenied`, no DNS). Non-loopback callers MUST wrap accepted streams in TLS. |
| `devtoolsAccept` / `devtoolsCloseListener` | `(listener, wake) Error!?DevtoolsStream`, `(listener) void` | Wakeable accept (`null` when woken) and close. |
| `devtoolsRead` / `devtoolsReadOrWake` / `devtoolsWrite` / `devtoolsWriteOrWake` / `devtoolsShutdown` / `devtoolsClose` | plain stream I/O | Blocking socket/pipe I/O with wakeable read and write (a pipe's; a write answers false when woken) and cross-thread `SHUT_RDWR` (a socket's). |
| `devtoolsOpenInheritedPipe` | `(read_fd: i32, write_fd: i32) Error!DevtoolsPipe` | Inherited pipe pair (`--remote-debugging-pipe` fds 3/4; `--mcp` fds 0/1). |
| `devtoolsTlsServerNew` / `devtoolsTlsServerClose` | `(allocator, options: *const DevtoolsTlsOptions) Error!DevtoolsTlsServerInfo`, `(server) void` | TLS 1.2/1.3 server config (kit/posix over the kit's bundled mbedTLS): loads host-supplied PEM cert/key or generates an ephemeral self-signed ECDSA P-256 X.509 v3 cert with SANs (`localhost`, `127.0.0.1`, `::1`, requested IP) and returns the leaf cert's 32-byte SHA-256 DER fingerprint. |
| `devtoolsTlsAccept` / `devtoolsTlsRead` / `devtoolsTlsWrite` / `devtoolsTlsClose` | `(allocator, server, stream, wake) Error!?*DevtoolsTlsStream`, `(stream, buf, wake) Error!?usize`, `(stream, bytes) Error!void`, `(stream) void` | Wakeable TLS server handshake and encrypted record I/O; caller owns the underlying `DevtoolsStream`. |

kit/posix implements the group for macOS and Linux; iOS and `-Dcdp=false` alias kit/headless (`NotSupported`).

### 6.13 Processes for pages [page_processes, page_process_copies]

A page in a process of its own (GitHub #691, [the design](research/a-process-for-each-page.md)): started, spoken to over one
stream of bytes in both directions, and ended. What stands in the stream is `src/ipc`'s, never the platform's. The
system closes a process's end when the process ends, however it ends, so the other side always hears of it.
Blocking calls, from threads that a channel has of its own.

| Operation | Signature | Notes |
|---|---|---|
| `startPageProcess` | `(options: *const PageProcessOptions) Error!PageProcess` | `program` (empty: this very program) with `arguments` behind its name, on the end of `channel` or of a new pair. Nothing of this process is open in it but its end of the channel and stderr. The process and the channel are owned apart. With `is_copied` it gives copies and has no page. |
| `startDrivenBrowser` | `(options: *const DrivenBrowserOptions) Error!DrivenBrowser` | Another program, a browser that this one drives: it reads descriptor 3 and writes descriptor 4 (`--remote-debugging-pipe`), and what it writes on stderr comes to this one. A `program` without a folder is the one beside this very program. Its end is `waitPageProcess`'s and `killPageProcess`'s. |
| `holdOwnProgram` / `letOwnProgramGo` | `() OwnProgram`, `(own) void` | This very program's file, for `PageProcessOptions.own`: a page's process is started from it for as long as this one runs, though an update replaces it or deletes it meanwhile. A system that always finds the file of a program that runs holds nothing (Linux). |
| `pageProcessRoom` | `() PageProcessRoom` | The memory that there is for them, how many there can be, and how many threads all of them can have together where the system counts those: the machine's and the user's limits, a container's where it allows less. |
| `inheritedPageChannel` | `() Error!InheritedPageChannel` | In the started process, once, before any thread: its end, and where it is asked for copies. The terminal's signals are the browser's from then on. |
| `copyPageProcess` | `(copier, channel) Error!i64` | The browser asks for a process as that one is by now, on an end of a channel of its own: its id, for `waitPageProcess`. After an error `copier` gives none any more. `Io`: nobody has said whether there is a copy, which has the other end of `channel` then. After any other there is none: `Busy` from one with a thread that it does not know of, `NotFound` where that one had gone. |
| `waitForPageCopy` / `copyThisProcess` | `(copier) Error!PageChannel`, `(copier, channel, threads: u32) Error!bool` | In the process that is copied: wait to be asked, and be there twice: true in the copy, which has one thread. `error.Busy` where there are more threads than the caller knows of: one of them might hold a lock. |
| `waitPageProcess` / `killPageProcess` | `(id: i64) PageProcessEnd`, `(id: i64) void` | How it ended (exited, signaled, a number), once for each started process; SIGKILL. |
| `newPageChannelPair` | `() Error![2]PageChannel` | Both ends in this process: for a test's two halves. |
| `pageChannelRead` | `(channel, buffer: []u8) Error!usize` | What has arrived; 0: the other end has gone. |
| `pageChannelWrite` | `(channel, head: Bytes, body: Bytes, waits: bool) Error!usize` | All of it, or without `waits` what there is room for now: the browser never waits for a page. |
| `pageChannelShutdown` / `pageChannelClose` | `(channel) void` | Ends another thread's read or write; lets go of the end. |

kit/posix implements the group for macOS and Linux (posix_spawn, a stream socket pair, descriptor 3). macOS starts a program
by its path alone: once Crane's own file was replaced, one with the same content gets a name in the user's temporary
folder, until the server ends. On Linux `/proc/self/exe` is that file, but where the system's loader was told to start
Crane (`ld.so [option]... crane`): then it is the loader's, which starts the page's process with the same words. A copy is
Linux's (`clone` with `CLONE_PARENT`, so that the browser waits for it as for a process that it started; asked for over a
socket at descriptor 4): macOS lets no process that is a copy use Apple's libraries. iOS, whose
browsers may start a web content process through BrowserEngineKit alone, aliases kit/headless (`NotSupported`), and
its pages run in the one process.

## 7. Platform events

What the platform reports unasked - a screen change, a revoked permission, a camera unplugged, a
gamepad press - goes through the `EventSink` Crane gave `createBrowserPlatform`:

```zig
pub const EventSink = extern struct {
    context: *anyopaque,
    /// Any thread. The event is BORROWED for the call; Crane copies it and queues the steps on the
    /// event loops that need it (the Browser's, each subscribed worker's). Never runs script inside.
    post: *const fn (context: *anyopaque, event: *const PlatformEvent) callconv(.c) void,
};
```

| Event | Crane's steps |
|---|---|
| `screen_changed(tab, ScreenInfo)` | DELIVERED (lane cdph, 2026-11-21): the tab's reported screen - every top-level traversable's for tab 0 - which screen.\*, devicePixelRatio and the device-width/device-height/resolution media features read (src/html/screen_info.zig; a host's emulated device, CDP Emulation.setDeviceMetricsOverride, wins while set; before any report, `screenInfo` answers). A change asks for a rendering opportunity (the media queries) and runs the screen orientation change steps: screen.orientation's `change` (src/html/screen_orientation.zig) |
| `online_changed(bool)` | `online` / `offline` at every Window and WorkerGlobalScope (HTML 8.10.1.3) |
| `languages_changed` | `languagechange` (HTML 8.10.1.2) |
| `preferences_changed(UserPreferences)` | media query re-evaluation |
| `visibility_changed(tab, Visibility)` | DELIVERED (lane life1). HTML 6.2: the tab's traversable's system visibility state becomes the new one (src/browser/platform_events.zig `systemVisibilityChanged`; tab 0: every top-level traversable), and, when that is a change, each inclusive descendant navigable's active document gets "update the visibility state" from a task on its loop (visibilitychange; a hidden document has no rendering opportunity, a shown one asks for a frame). A document a navigable makes afterwards starts with the traversable's state ("set the initial visibility state", no event). A new traversable's initial state is `systemVisibility(browser, its TabId)` |
| `memory_pressure(level)` | DELIVERED. `critical`: a task on the window's event loop - `engine.notifyMemoryPressure(.critical)` (a full collection) and then one release of the allocator's free memory at `.pressure` through the loop's gate (src/browser/memory_release.zig; only an earlier critical event's release holds it off, never an idle loop's) - and a task on every running worker's loop, the same collection in the worker's agent on its own thread. `warning` and `normal`: nothing (WebKit and Firefox collect no script memory at a warning; Chromium alone sends V8 a moderate notice). The evidence is in src/browser/platform_events.zig |
| `permission_changed(descriptor, origin, top_level_origin, state)` | an OS-governed decision changed (the user changed it in Settings), or a store entry was set; PermissionStatus `change` (Permissions 5.4) |
| `media_devices_changed` | `devicechange` |
| `capture_ended(source)`, `capture_muted(source, bool)` | MediaStreamTrack `ended` / `mute` / `unmute` |
| `notification_event(id, click / close, action)` | Notification `click` / `close` |
| `push_message(subscription, data)` | the service worker's `push` |
| `position(watch, PositionResult)`, `sensor_reading(sensor, reading)`, `orientation(reading)` | the APIs' events |
| `device_event(handle, DeviceEvent)` | HID `inputreport`, GATT `characteristicvaluechanged`, NFC `reading`, MIDI `midimessage`, disconnects |
| `gamepads_changed` | DELIVERED (GitHub #276). One task of the window's event loop reads `gamepads`, and each Window that it concerns gets a global task on the gamepad task source, which connects, updates and disconnects its Gamepads and fires `gamepadconnected` and `gamepaddisconnected` (src/html/gamepads.zig) |
| `battery_changed`, `idle_changed`, `pressure_changed`, `connection_changed`, `key_session_message`, `speech_event`, `virtual_keyboard_geometry` | the APIs' events |
| `window_rect_changed(tab, Rect)` | DELIVERED (lane life1; the integrator's ruling C, 2026-11-21: no viewport operation of its own). The rect's size, in CSS pixels, is the tab's top-level viewport - a headless window has no chrome (src/browser/viewport.zig; tab 0: every top-level traversable): innerWidth/innerHeight and the media queries read it, and a change asks for a rendering opportunity, where the resize steps fire `resize` (update the rendering step 8) and the media queries report their changes (step 10). A host's override (`viewport.setOverride`, CDP Emulation.setDeviceMetricsOverride) wins while set |

## 8. The permission model

The Permissions spec gives the user agent a permission store (3.2) and the algorithms around it. On a
platform with its own permission system, that system is the store for what it governs: **Crane creates
no prompts of its own.**

**Where the OS governs a descriptor** (darwin: camera, microphone, geolocation, notifications - the
platform says which through `platformPermissionState`):

- The decision is the OS's, per app, shared by every Browser in the process, as in mobile Safari: the
  first access triggers the OS opt-in (with the app's usage descriptions), the OS remembers the answer,
  and the user changes it in Settings.
- "Get the current permission state" (5.1) runs the spec's own checks first - a non-secure context is
  denied, a policy-controlled feature the document may not use is denied - and then answers the OS's
  state. No store entry is written.
- "Request permission to use" (5.2) calls `requestPermission`, which accesses the resource through the
  OS API; whatever the OS presents is the OS's. There is no per-site layer: Safari's per-website prompt
  is Safari's UI, not iOS's. Once the app is allowed, pages in it have access subject to the spec's own
  rules (secure context, permissions policy, user activation where required).
- A denial reaches the page as the spec's failure (getUserMedia rejects with NotAllowedError,
  permissions.query answers "denied"), and the page handles its fallback.
- A change in Settings arrives as `permission_changed`, and PermissionStatus fires `change` (5.4).

**Where no OS governs a descriptor** (every descriptor on linux and the testing platform; the rest on
darwin - persistent-storage, clipboard-read, ...), Crane owns the state, per Browser
(docs/instances.md lists permissions on the Browser):

- the permission store, entries keyed by descriptor and permission key (3.2; the key from the settings
  object's top-level origin and origin, 5.1 step 5), persisted through the storage engine when the
  Browser has a profile;
- 5.1 as written: the spec's checks, the store entry, else the platform's default state;
- 5.2: a state other than prompt is the answer; in the prompt state the platform's policy decides
  without UI (headless and linux deny - the spec's "otherwise denied"; the testing platform follows
  decision 9), and the entry is set from a task (5.2 step 7);
- PermissionStatus and its `change` events (6.3), on the permissions task source (3.4);
- automation: WebDriver Set Permission (B.1.1) and BiDi `permissions.setPermission` (B.2.1.3.1) write
  the store, scoped to a user context = a Browser; the WPT runner's testdriver `set_permission` calls
  the same Browser function. (Automation for an OS-governed descriptor is section 13's open question.)

Feature specs plug in through the same path: Notification.requestPermission (Notifications 2.2),
getUserMedia (camera, microphone), Storage's persistent-storage (Storage 5), clipboard-read /
clipboard-write, geolocation, and the rest.

## 9. The built-in platforms

**darwin** (macOS and iOS), following its link plan (10.1): libSystem's clocks, entropy and threads
(`mach_absolute_time`, `arc4random_buf`, pthreads with QoS); kit/curl with BoringSSL for the transport
(decision 5) and, for trust, macOS's trust settings domains (`systemTrustAnchors`; decision 6's SecTrust set aside on macOS, open for iOS); the system SQLite for storage on both macOS and iOS
(today's macOS LevelDB comes from Homebrew, not the system, and cannot ship); the system zlib;
CommonCrypto and SecKey where they cover an algorithm, kit/crypto for the rest; the clipboard, built in
today (kit/memory_clipboard per Browser, D2) and the system pasteboard if the adapter links out later;
image decoding, built in today (kit/image_decoding, D1) and ImageIO if the adapter links out later;
image encoding, built in today (kit/image_encoding: PNG, JPEG, WebP) and ImageIO if the adapter links out later;
media decoding, built in today (kit/media_decoding: WAV linear PCM, D4) and AVFoundation if the adapter
links out later; the OS permission system (section 8); native system alerts and pickers over the key window; screen,
reachability, memory pressure and app lifecycle observed and reported as events. Built so far of the
observers: memory pressure - one DISPATCH_SOURCE_TYPE_MEMORYPRESSURE source per Browser on the default
global queue (normal, warn and critical; the level read from the event's data, as WebKit and Firefox
read it), canceled and waited for at the Browser's end (src/platform/adapters/darwin/memory_pressure.zig).
Capabilities not built yet alias kit/headless.

**linux**, following its link plan (10.2): glibc's clocks, entropy and threads; kit/curl (static: the
distros' libcurl lacks or varies in WebSockets) with the system zlib and nghttp2; the system SQLite;
BoringSSL for TLS (kit/curl, static, as on every platform since queue 276), mbedTLS and kit/crypto for WebCrypto; the
distro CA bundle; the clipboard, built in today (kit/memory_clipboard per Browser, D2), and the system
clipboard through X11 or Wayland when a display is present (loaded at run time) if the adapter links
out later; image decoding, built in today (kit/image_decoding, D1); image encoding, built in today
(kit/image_encoding: PNG, JPEG, WebP); media decoding, built in today (kit/media_decoding: WAV linear PCM, D4);
memory pressure observed by polling, as WebKit and Firefox do on Linux (Chromium has no monitor on
desktop Linux): one thread per Browser reads MemTotal and MemAvailable from /proc/meminfo every 5 s,
every 1 s at warning or above, and posts when the level changes - warning at 90 % of memory used,
critical at 95 % (kit/posix/meminfo.zig, the rule; src/platform/adapters/linux/memory_pressure.zig,
the thread, woken and joined at the Browser's end). A process inside a cgroup with a memory limit (a
container, a systemd unit with MemoryMax= or MemoryHigh=) is judged against that limit too, WebKit's
reading (Firefox reads no cgroup): the percentage used is the larger of the machine's and the
cgroup's usage over its limit - memory.current over the smaller of memory.max and memory.high on
cgroup v2, the memory controller's usage_in_bytes over limit_in_bytes (the memsw pair first) on
cgroup v1 - for the cgroup /proc/self/cgroup names; a limit of "max" is no limit, and the machine's
figures then decide alone.

**testing** (decision 2, revised): the build machine's real OS services - darwin's or linux's, chosen by
`builtin.os.tag` - plus compiled-in test capabilities, with all their state per Browser:

| Capability | The testing platform |
|---|---|
| media_decoding | kit/media_decoding, as darwin and linux (D4): WAV linear PCM (the WPT runner's WAV decoder, moved into the platform). WebM, Ogg and MP4 answer canPlayType "" and decode nothing: the runner's header-only WebM code was not a decoder and is not claimed; real VP8/VP9/Vorbis/Opus decoding is its own item |
| font_decoding | kit/sfnt for web fonts, in Zig (decision 20), and a fixed table of installed faces (src/platform/adapters/testing/fonts.zig): Times New Roman (serif), Arial (sans-serif, system-ui, cursive, fantasy, and every system font keyword at no preferred size), Courier New (monospace), read from macOS's copies, and WPT's Ahem; one regular face each; no emoji, math, fangsong or ui-* face. No font file is in Crane. Results do not depend on the machine's fonts. |
| image_decoding | kit/image_decoding, as darwin and linux (D1): Zig decoders in src/platform/kit/image_decoding/ (decisions 19, 19a, 19c): PNG, BMP, GIF and ICO (GitHub #1502); kit/image_codecs adds pinned libjpeg-turbo 3.1.3 (including partial rows and EXIF orientation), libwebp (lossy, lossless, transparency, an animation's first frame), an AVIF reader in Zig over pinned dav1d 1.5.5 (8 to 12 bits, every form of the colour planes, opacity, grids, cut, turned and mirrored pictures, a sequence's first frame) - the memory of both libraries is the caller's too - and Expat 2.9.0 + NanoSVG for SVG. Returned pixels belong to the caller. SVG is a rasterizer, not a complete browser renderer: text, filters, masks, embedded resources and full CSS/layout remain unsupported; no scripts or external requests run. The README records exact pins, licences and coverage. Results do not depend on machine image libraries. |
| image_decoding | kit/image_decoding, as darwin and linux (D1): Zig decoders in src/platform/kit/image_decoding/ (decisions 19, 19a, 19c): PNG, BMP and GIF; kit/image_codecs adds pinned libjpeg-turbo 3.1.3 (including partial rows and EXIF orientation), libwebp (lossy, lossless, transparency, an animation's first frame), an AVIF reader in Zig over pinned dav1d 1.5.5 (8 to 12 bits, every form of the colour planes, opacity, grids, cut, turned and mirrored pictures, a sequence's first frame) - the memory of both libraries is the caller's too - and Expat + NanoSVG for SVG. Returned pixels belong to the caller. SVG is a rasterizer, not a complete browser renderer: text, filters, masks, embedded resources and full CSS/layout remain unsupported; no scripts or external requests run. The README records exact pins, licences and coverage. Results do not depend on machine image libraries. |
| image_encoding | kit/image_encoding, as darwin and linux: PNG in Zig (src/platform/kit/image_encoding/png.zig: colour type 6, or 2 where every pixel is opaque, 8 bits, a filter for the rows of a photograph and none for those of a page, deflated by deflate.zig, sRGB and pHYs 96 dpi chunks), JPEG through libjpeg-turbo (baseline, tables of its own, 96 dpi; the colours at full size from quality 0.9 on) and WebP through libwebp (lossless at quality 1). The file belongs to the caller. Any other type is UnsupportedFormat, so Crane writes PNG. |
| host names (no capability: 6.7's transport) | Names under .test (RFC 6761 reserves them for tests) are answered at once by the platform, in front of the machine's resolver: there is no such host (src/platform/adapters/testing/host_lookup.c, the test executable's getaddrinfo). A page the tests name so still fetches its default /favicon.ico, and a slow lookup held a Browser's virtual clock still (GitHub #734). Every other name is the machine's to answer. `testNameLookups` counts both. |
| camera, microphone | one fake camera "fake_video_0" (640x480, 30 fps) and one fake microphone "fake_audio_0" (48 kHz mono); precedent Chrome's FakeVideoCaptureDeviceFactory, Gecko's MediaEngineFake, WebKit's MockRealtimeMediaSourceCenter |
| os_permissions | governs no descriptor: Crane's store answers, and a request in the prompt state grants camera and microphone (the fake devices) and denies everything else (decision 9); tests script anything else with `test_driver.set_permission`, which writes the store |
| simple_dialogs | dismissed at once (alert OK, confirm false, prompt null), logged to the test's output |
| file_picker | answers from a per-Browser queue testdriver fills (`test_driver.file_upload`); canceled when empty |
| clipboard | kit/memory_clipboard per Browser, as darwin and linux (D2) |
| notifications | recorded |
| geolocation | `.emulated` (not native): a per-Browser source in `.unavailable` mode, so `getCurrentPosition` and `watchPosition` fail with POSITION_UNAVAILABLE and the permission is ungoverned (Crane's store answers), until a test scripts it: `platform.adapter.setGeolocationMode(browser, .{ .fixed = result })` answers each request at once, `.pending` holds requests for `deliverPendingGeolocation` (or `pushGeolocationWatch` for watches), and `setGeolocationPermission` governs the permission state. The counters `geolocationRequestCalls`, `pendingGeolocationRequestCount` and `activeGeolocationWatchCount` read what the page asked for. The CDP / MCP emulation override (HTML geolocation 12) is a window-side override read first in acquiring a position and never reaches the platform, so it applies on every platform, darwin and linux included |
| console | the per-Browser sink in its options (the runner's per-test log) |
| clocks (`browserClock`), opt in | `PlatformBrowserOptions.virtual_clock`: a per-Browser VIRTUAL clock (src/platform/adapters/testing/virtual_clock.zig), Chromium's MOCK_TIME - it stands still while the Browser works and moves only when its event loop is idle (no runnable task, no posted task, no deferred teardown, no fetch in flight, no running worker) and a timer or an idle period is due, to exactly that wake-up, or when a test calls `platform.adapter.advanceClock(browser, ns)`. Monotonic and wall time move together; the wall clock starts at `virtual_clock_wall_start_ms` (2026-01-01T00:00:00Z by default), the monotonic one at an arbitrary origin that is not 0. Work takes no time: a page that busy-waits on performance.now() or Date.now() never sees time pass, as under MOCK_TIME. Off by default; WPT runs keep real time, as all three browsers' do. FIRST BATCH (2026-11-02): the Browser's window event loop, its timers, frame clock and idle periods, its window realms' performance.now()/timeOrigin/Event.timeStamp, IdleDeadline, and Date in its window agent (engine `host_clock`); since GitHub #573 (2026-12-17) every Long Animation Frames moment as well - task start and end, the rendering task's start, record rendering time, mark paint timing and script timing (dom.frame_timing's State.clock, from update_the_rendering's Loop.clock), so a test makes a long animation frame by moving the clock inside it. Still on the process clock: workers' loops and realms, WebSocket and EventSource polling (their 1 ms pump timers make virtual time run ahead of their real I/O - a Blink-style virtual-time pauser is the next step), a navigation's fetch timing (so a virtual Browser's time origin stays its Window's creation, not the navigation's fetch start), and the other process-clock readers (cookie expiry, File.lastModified, XHR timeouts, IndexedDB, Reporting) |
| platform events | no OS observer: no machine's state reaches a test. A test posts an event itself with `platform.adapter.postEvent(browser, &event)`, which calls the Browser's EventSink on the calling thread, as an observer does. `platform.adapter.memoryPressureLevelOfMeminfo(text)` answers the level the linux platform's rule reads from a /proc/meminfo's text (a pure function, the same on every OS); `platform.adapter.memoryPressureLevelOfMeminfoAndCgroup(text, files)` the level for that machine and a cgroup whose memory files have the given texts, and `platform.adapter.memoryPressureCgroupPath(text)` the cgroup a /proc/self/cgroup's text names |
| randomness (`fillBrowserRandom`), opt in | `PlatformBrowserOptions.random_seed` (0, the default: none): a per-Browser SplitMix64 stream (src/platform/adapters/testing/seeded_random.zig), written out so a seed replays on every toolchain. Its first draw seeds the Browser's agent's Math.random (engine `seeded_random`); V8's process-wide --random-seed is never used, because it gives every isolate the same sequence |

Its per-Browser options (`platform.PlatformBrowserOptions` in a testing build) carry the fake devices,
the prompt policy and the console sink; its control surface for testdriver (queue a picked file,
script a position) is `platform.adapter.control`, present only in a testing build. Fresh state per
Browser is the point: WebKitTestRunner's process-global mocks need `resetStateToConsistentValues`.

**The fixed environment** is the harness's, not the platform's (WebKit's model: its harness copies only
a whitelist of environment variables to the driver and forces `TZ`): the test launcher starts every test
process with `TZ=America/Los_Angeles` (WebKit's US/Pacific under its canonical IANA name; a zone with
daylight saving and a negative offset exercises what UTC hides), `LANG=LC_ALL=en_US.UTF-8`
(navigator.language is en-US) and curl's proxy variables cleared (`BrowserConfig.proxy = .system` reads
them). V8 is built without ICU, so its Date reads libc's `TZ`. The testing platform does not set the
environment itself: WPT runs build against it and keep the host's environment, as browsers' WPT runs do.

## 10. Link plans

**The principle (the user, 2026-10-09): ship the smallest library.** For each capability - and, where it
matters, each algorithm or feature - a platform dynamically links the system library when the platform
ships one that does what Crane needs (complete and conformant for that use) and can be trusted.
Otherwise it statically compiles Crane's kit implementation. It may carry both and choose at build time
(`-Dplatform-static=<item>`), and where a system implementation covers only some parameters (an RSA-PSS
salt length, an AES-CTR counter that wraps) it chooses per call, so every platform gives the same
web-visible answer. A capability compiled out with `-Dplatform-without` links nothing. On darwin,
frameworks newer than the deployment target are weak-linked; on linux, libraries a headless server may
lack (display, audio, media) are loaded at run time (`std.DynLib`, inside the platform), never required
at load.

How this was checked: darwin against the macOS 27.0 and iOS 27.0 SDKs in Xcode (public headers and
`.tbd` stubs, 2026-10-09) and `/usr/bin/curl -V` on macOS 27.0; linux against packages.debian.org and
packages.ubuntu.com (2026-10-09). An SDK shows what the newest OS ships; whether an item is present on
the oldest OS Crane will support depends on deployment targets not yet chosen (section 13). Anything
not verified is marked UNVERIFIED.

### 10.0 The build side

**build.zig names no platform, no operating system and no platform library** (the user, 2026-11-12: no
engine or platform code in build.zig). What is one platform's in the build is declared by its adapter
and read through the build side of this protocol, as the engine's adapters are read through
src/runtime/engine_build_protocol.zig (docs/engine-protocol.md 7b). The build migration's platform half
moved it there (lane bp1, batches P1 to P4, 2026-11-23 to 2026-11-24; tmp/plans/build-protocol-design.md).
Three kinds of file hold it:

- **src/platform/platform_build_protocol.zig**, the protocol's part: the list of adapters (`adapters`; a
  new adapter is a directory, a build file and a line there, and the configure fails on a directory
  under src/platform/adapters/ the list lacks), `Platform` (the list's names, then `external`), the
  protocol's own options (`-Dplatform`, `-Dplatform-module`, `-Dplatform-without`, `-Dplatform-static`:
  `choose`), `tests_platform`, the conformance test's rows (`conformance`), `binding` - one graph's
  facade, bound implementation, kit parts and options - and the words `lint-build` looks for
  (`lint_words`, `lint_target_words`). A comptime check holds every adapter's build file to the
  interface and names the declaration it lacks or mistypes.
- **src/platform/adapters/<platform>/platform_build.zig**, an adapter's: the targets it answers for
  (`ownsTarget`), the extra kit parts it builds in with the system libraries each links (`kitParts`;
  the first is kit/sqlite, `sqlite3` from the system on darwin - the macOS and iOS SDKs - and linux,
  lane life1, 2026-11-21), and `facts`: its lint words, the cross-target checks it offers (`checks`:
  darwin's check-ios, linux's check-linux), a target it answers for (`example_target`) and its
  systems' object format with a target whose objects have it (`object_format`).
- **src/platform/kit/kit_build.zig**, with each part's build file beside the part
  (curl/curl_build.zig, brotli/brotli_build.zig, image_codecs/image_codecs_build.zig), the kit's C
  libraries: `libraries` builds one graph's set, `modules` the kit's modules over it, `cImport` a C
  header translation, `declareOptions` the kit's options (`-Dsystem-curl`, `-Dhttp2`) with
  `systemLibraryCheck`, and `TransitionalLinks` what fetch and WebCrypto still link directly, each
  naming the recipes step that retires it (2a for libcurl, 5 for mbedTLS). The protocol re-exports it
  (`platform_build.kit`): the root build reaches the kit only through the protocol.

**The OS side.** Whatever platform a graph binds - the testing platform runs on the build machine's
real OS services (9) - one adapter answers for the target's operating system: the one whose
`ownsTarget` holds, chosen once by `chooseOs`. Only it declares its `-D` options (darwin's `-Dios-sdk`:
a Linux build has no such option, and its configure refuses it as it refuses any `-D` nothing
declared), and it reads what it needs of the machine at make time, through tools/build_probe.zig
(`resolve`). It answers `forwarded` (what a cross-target sub-build takes from this build),
`prepareC` (what C for the target needs beyond what Zig finds: an SDK's paths), `linkArtifact` (what
crane's library and executable link: darwin's system frameworks on macOS), `afterTestBuild`
(darwin's dSYM bundle beside a test executable, for a race report's lines), `finished` (darwin's: the
release crane's constants with their pointers in chains, which the system writes as it first reads a page, for a Mac
with an Apple processor: `tools/pointer_chains.zig`, GitHub #1219), `layOut` (linux's: the
code of a shipped or measured program at addresses that agree with its place in the file modulo 2 MB,
so that the kernel can map it in large pages; GitHub #790), `needsStandIns` / `addStandIns` (linux's
stand-ins for the system libraries of a cross target with no sysroot here, in a compile that links
nothing) and `besidePatched` (linux's: an object for what the compiler's own linker cannot do yet, in a
test program that a compiler which stays links and patches; docs/building.md). `bind` is asked of the adapter a graph binds: what its implementation links of its own
(darwin's CoreText and CoreFoundation when font decoding is compiled in). `addOptionOwnershipChecks`,
under `lint-build` and `test`, configures the root once under every other adapter's `example_target`
with each of the OS side's options and requires the configure to refuse every one - the engine
protocol's check (7b), for the platform.

**What the root build asks, and never answers itself:** the cross-target checks are `cross_checks`
(a top-level step per `CrossCheck`, a sub-build per target); the fixtures of the tools that parse
objects are `object_format_fixtures` (ELF from linux, Mach-O from darwin, sorted by format); whether
two test executables can be joined into one is `sameSystem`.

**Held by `zig build lint-build`** (tools/lint_build_neutral.zig, part of `zig build test`): build.zig
and the neutral files it imports name no engine, no platform or operating system, no branch on the
target's OS and no platform library - in code, in a comment or in an embedded script. The words come
from the protocols' lists (the engine protocol's, `lint_words`, `lint_target_words`,
`kit.lint_words`), so a new adapter or kit part is looked for the day it is listed. The protocols'
build files and the engine adapters' are where the names live and are not counted; the platform's
are counted for engine words only. The lint was a ratchet while the migration moved a slice per
batch - 882 occurrences of platform, target and library words in 42 keys when P1 began, 211 in 25
after P3 - and is a plain rule since P4 took it to zero: any name fails, printed with its file and
line, `-- --update` is refused, and so is `tools/build_neutral_baseline.txt` if it comes back.

### 10.1 darwin

"Both" = macOS and iOS. "Dynamic" = the default; the kit is the static fallback unless "none".

| Item | System library | Available | Acceptable? | Static fallback | Default |
|---|---|---|---|---|---|
| clocks, entropy, threads, files, memory pressure, QoS | libSystem (`mach_absolute_time`, `arc4random_buf`, pthreads, `pthread_set_qos_class_self_np`, libdispatch memory-pressure sources) | both | yes - the OS itself; Apple requires libSystem dynamically | none | dynamic |
| TLS trust | Security.framework trust settings (`SecTrustSettingsCopyCertificates`, `SecTrustSettingsCopyTrustSettings`, `SecCertificateCopyData` - macOS only) | macOS | yes - the system roots and the locally installed and MDM-installed ones, and their denials (`systemTrustAnchors`; SecTrust in the verify callback, decision 6, set aside on macOS by [ruling tls1-5]; iOS open) | kit/curl's anchor-file verification (`extra_trust_anchors_pem`) | dynamic |
| TLS protocol | libboringssl.tbd (both SDKs, no public headers); Network.framework (both) | both | no for 0.1 - boringssl is private; Network.framework/URLSession do not expose what Fetch needs (raw header order, 1xx, HTTP/2-only refusal, transport timing) - decision 5 | BoringSSL at Chrome 157's revision (kit/curl; queue 276) | static |
| HTTP client | /usr/lib/libcurl.4.dylib, 8.7.1 (macOS SDK's curlver.h) | macOS only (no libcurl in the iOS SDK) | no - macOS's build has no WebSockets (`curl -V` lists no ws/wss), uses the deprecated SecureTransport/LibreSSL 3.3.6, and is pinned old | kit/curl | static |
| HTTP/2 framing | nghttp2 (inside macOS's libcurl only; no libnghttp2 in either SDK) | - | no public library | static nghttp2 (build.zig `enable_http2`) | static |
| zlib (Content-Encoding gzip/deflate, Compression Streams) | libz.tbd, zlib 1.2.12 (zlib.h in both SDKs) | both | yes - stable API; Apple's security backports to 1.2.12 UNVERIFIED | static zlib (today's) | dynamic |
| Brotli (Content-Encoding br and Compression Streams) | Compression framework `COMPRESSION_BROTLI` (compression.h: macOS 12, iOS 15; Apple's encoder is level 2 only) | both | future alternative after validating the streaming and allocator contract (6.7.1) | kit/brotli: a decoder of Crane's own, and Google Brotli v1.2.1's encoder | static |
| storage engine | libsqlite3.tbd, SQLite 3.54.0 (sqlite3.h in both SDKs) | both | yes - the ordered key-value contract (6.6) needs nothing version-specific | kit/sqlite over the system library; no LevelDB (the user's ruling 2026-11-21; the Homebrew LevelDB link went with build.zig's configureStorageBackends, lane prof1 D6 step 6) | dynamic |
| SHA-1/256/384/512 | CommonCrypto `CC_SHA*` (CommonDigest.h) | both | yes | kit/crypto | dynamic |
| HMAC | CommonCrypto `CCHmac` (SHA-1, -224, -256, -384, -512) | both | yes | kit/crypto | dynamic |
| PBKDF2 | CommonCrypto `CCKeyDerivationPBKDF` (SHA-1 to SHA-512 PRFs) | both | yes | kit/crypto | dynamic |
| HKDF | - (CommonKeyDerivation.h offers PBKDF2 only) | no | no public API | kit/crypto | static |
| AES-CBC | CommonCrypto `CCCrypt`, kCCModeCBC with PKCS#7 | both | yes | kit/crypto | dynamic |
| AES-CTR | CommonCrypto kCCModeCTR (`kCCModeOptionCTR_BE`, the whole 128-bit block counts) | both | partly - identical only while WebCrypto's `length`-bit counter does not wrap within the message; chosen per call | kit/crypto | per call |
| AES-GCM | - (CommonCryptor.h's modes: ECB, CBC, CFB, CTR, OFB, RC4, CFB8; no GCM) | no | no public API | kit/crypto | static |
| AES-KW | CommonCrypto `CCSymmetricKeyWrap` / `Unwrap`, kCCWRAPAES (RFC 3394, CommonSymmetricKeywrap.h) | both | yes - WebCrypto's AES-KW is RFC 3394 | kit/crypto | dynamic |
| RSASSA-PKCS1-v1_5 | SecKey `kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA1` ... `SHA512` | both | yes | kit/crypto | dynamic |
| RSA-PSS | SecKey `kSecKeyAlgorithmRSASignatureMessagePSSSHA1` ... `SHA512`; the salt length is fixed to the hash's output size (SecKey.h) | both | partly - only when `saltLength` equals the hash length; chosen per call | kit/crypto | per call |
| RSA-OAEP | SecKey `kSecKeyAlgorithmRSAEncryptionOAEPSHA1` ... `SHA512`; no label parameter (SecKey.h) | both | partly - only with an empty `label`; chosen per call | kit/crypto | per call |
| RSA key generation | SecKey `SecKeyCreateRandomKey`; no public-exponent attribute (SecKey.h, SecItem.h) | both | partly - only for the exponent SecKey uses (65537, UNVERIFIED); chosen per call | kit/crypto | per call |
| ECDSA P-256/384/521 | SecKey `kSecKeyAlgorithmECDSASignatureMessageX962SHA1` ... `SHA512` (DER signatures; Crane converts to IEEE P1363) | both | yes (P-521 in SecKey UNVERIFIED) | kit/crypto | dynamic |
| ECDH P-256/384/521 | SecKey `kSecKeyAlgorithmECDHKeyExchangeStandard` | both | yes (P-521 UNVERIFIED) | kit/crypto | dynamic |
| EC key generation | SecKey `SecKeyCreateRandomKey`, `kSecAttrKeyTypeECSECPrimeRandom` | both | yes | kit/crypto | dynamic |
| Ed25519, X25519 | - (no 25519 in SecKey.h; CryptoKit has them but is Swift-only, with no C or Objective-C API) | no | no callable API | kit/crypto | static |
| Intl, collation, IDNA | libicucore.tbd, ICU 78.1 - but only 23 public headers in both SDKs (uchar, uidna, uregex, ustring, utext, ...; no collation, date or number formatting) | both | no - incomplete for Intl, V8 needs its own pinned ICU, and Unicode-version-dependent answers (IDNA, case mapping) would differ by OS version, breaking identical behaviour | V8's ICU, src/intl's CLDR data, src/url's IDNA | static |
| image decoding | ImageIO (CGImageSource; the formats it covers per OS version UNVERIFIED) | both | yes (decision 19) | kit/image_decoding | static: kit/image_decoding, built in (D1, the user 2026-11-09); ImageIO is the adapter's later choice |
| image encoding | ImageIO (CGImageDestination; the formats it covers per OS version UNVERIFIED) | both | yes | kit/image_encoding | static: kit/image_encoding, built in (the integrator 2026-11-12); ImageIO is the adapter's later choice |
| fonts | CoreText (CTFontManagerCreateFontDescriptorFromData, CTFont metrics, CTFontCreateUIFontForLanguage, font descriptor matching) and CoreFoundation | both | yes (decision 20), after kit/sfnt's sanitizing, which every platform runs | kit/sfnt (web fonts; it also gives their names) | dynamic |
| media decoding | AVFoundation, AudioToolbox, VideoToolbox | both | yes for the formats Apple decodes (H.264, HEVC, AAC, MP3, ...); WebM/VP9/Opus support UNVERIFIED | kit/media_decoding (WAV linear PCM) | static: kit/media_decoding, built in (D4, the user 2026-11-09); AVFoundation is the adapter's later choice |
| camera, microphone; audio output | AVFoundation; AVFAudio, AudioToolbox | both | yes | none | dynamic |
| clipboard | AppKit NSPasteboard; UIKit UIPasteboard | macOS; iOS | yes | kit/memory_clipboard | static: kit/memory_clipboard per Browser, built in (D2, the user 2026-11-09); the pasteboard is the adapter's later choice |
| dialogs, pickers | AppKit NSAlert, NSOpenPanel, NSSavePanel; UIKit UIAlertController, UIDocumentPickerViewController, PhotosUI PHPickerViewController | macOS; iOS | yes | none (the spec's unsupported path) | dynamic |
| notifications; geolocation; sensors | UserNotifications; CoreLocation; CoreMotion | both (CoreMotion's sensors on macOS UNVERIFIED) | yes | none | dynamic |
| gamepad; Bluetooth; MIDI | GameController; CoreBluetooth; CoreMIDI | both | yes | none | dynamic |
| NFC | CoreNFC | iOS only (not in the macOS SDK) | yes | none | dynamic (iOS) |
| USB, HID, serial | IOKit | macOS only (not in the iOS SDK) | yes | none - unsupported on iOS | dynamic (macOS) |
| speech | AVFAudio (synthesis), Speech (recognition) | both | yes | none | dynamic |
| WebAuthn; payment; contacts | AuthenticationServices; PassKit; Contacts (ContactsUI on iOS) | both | yes | none | dynamic |
| online state | Network.framework path monitor; SystemConfiguration (macOS, linked today) | both | yes | constant "online" | dynamic |
| C++ runtime | libc++.dylib | both | the engine adapter's question, not the platform's: V8's prebuilt monolith may use its own libc++ (UNVERIFIED) | - | - |

darwin crypto for 0.1 follows this table (decision OQ5): CommonCrypto and SecKey for the algorithms and
parameters they cover, kit/crypto (std.crypto + mbedTLS) for HKDF, AES-GCM, Ed25519, X25519 and the
parameter cases SecKey and CommonCrypto do not take. Both paths pass the same known-answer vectors and
WebCryptoAPI/ before darwin's crypto is declared native (6.8). AES-KW is covered by CommonCrypto (an
earlier assumption that Apple lacks it was wrong); AES-GCM and HKDF are the gaps.

### 10.2 linux

Versions are Debian bookworm / trixie and Ubuntu 22.04 / 24.04 (and newer where it matters); Fedora,
RHEL and Arch are UNVERIFIED.

| Item | System library | Available | Acceptable? | Static fallback | Default |
|---|---|---|---|---|---|
| clocks, entropy, threads, files | glibc (`clock_gettime`, `getrandom`, pthreads) | every glibc distro | yes | none (a musl build is fully static: `-Dplatform-static=all`) | dynamic |
| TLS protocol and trust | OpenSSL 3: libssl3 3.0.22 (bookworm), libssl3t64 3.5.7 (trixie); 3.0.2 (22.04), 3.0.13 (24.04) | Debian, Ubuntu | no - complete and trusted, but Chrome's ClientHello and verifier need BoringSSL's API (ALPS, ECH GREASE, extension permutation, trust anchor IDs, the pki path builder), so kit/curl links BoringSSL on every platform (queue 276) | BoringSSL at Chrome 157's revision (kit/curl) | static |
| CA certificates | the distro bundle file (/etc/ssl/certs/ca-certificates.crt on Debian and Ubuntu; Fedora and RHEL paths UNVERIFIED), read by `systemTrustAnchors`. Chrome on Linux reads NSS's ~/.pki/nssdb beside its root store and never the bundle (net/cert/internal/trust_store_nss.cc); Crane reads the bundle, the system's store, which carries update-ca-certificates' local roots - NSS's database holds what was imported into Chrome or NSS applications | - | data, not a library | `extra_trust_anchors_pem` | - |
| HTTP client | libcurl4 7.88.1 (bookworm), libcurl4t64 8.14.1 (trixie); 7.81.0 (22.04), 8.5.0 (24.04), 8.18.0 (26.04) | all | no by default - WebSockets became official only in curl 8.11.0 (curl's 8.11.0 changelog), so bookworm, 22.04 and 24.04 lack it; whether trixie's and 26.04's builds enable WebSockets is UNVERIFIED. A build-time choice on distros that have it | kit/curl | static |
| HTTP/2 framing | libnghttp2-14 1.52.0 (bookworm), 1.64.0 (trixie) | Debian (Ubuntu UNVERIFIED) | yes | static nghttp2 | dynamic |
| zlib | zlib1g 1.2.13 (bookworm), 1.3.1 (trixie) | all | yes | static zlib | dynamic |
| storage engine | libsqlite3-0 3.40.1 (bookworm), 3.46.1 (trixie) | all | yes | kit/sqlite; no LevelDB (the user's ruling 2026-11-21) | dynamic SQLite |
| WebCrypto primitives | OpenSSL 3 libcrypto (above) | Debian, Ubuntu | yes - covers every algorithm, OAEP labels, any PSS salt, any RSA exponent, HKDF, AES-KW; AES-CTR's counter-wrap rule is chosen per call as on darwin | kit/crypto | dynamic once the vectors pass |
| Intl | libicu (a versioned soname per release) | all | no - the soname changes per release, V8 needs its pinned ICU, and Unicode-dependent answers would vary by distro | V8's ICU, src/intl | static |
| clipboard | libxcb / libX11 (X11), libwayland-client (Wayland), loaded at run time | desktops only | yes when a display is present | kit/memory_clipboard | static: kit/memory_clipboard per Browser, built in (D2, the user 2026-11-09); a run-time load with a display is the adapter's later choice |
| image decoding | libpng, libjpeg-turbo, libwebp, libavif (decision 19) | all (versions UNVERIFIED) | yes (decision 19); BMP, which none of them decodes, is the linux batch's question (decision 19a) | kit/image_decoding | static: kit/image_decoding, built in (D1, the user 2026-11-09); the system libraries are the adapter's later choice |
| image encoding | libpng (versions UNVERIFIED) | all | yes | kit/image_encoding | static: kit/image_encoding, built in (the integrator 2026-11-12); libpng is the adapter's later choice |
| fonts | fontconfig (libfontconfig.so.1) for finding installed faces; FreeType not used - Crane renders nothing, and the metric rules Blink and Gecko apply over FreeType's raw values are kit/sfnt's over the same tables (decision 20) | desktops; often absent from minimal server images | yes | kit/sfnt (web fonts, and reading the files fontconfig finds) | run-time load (dlopen, RTLD_NODELETE); without it, no installed faces |
| media decoding, audio output | GStreamer or FFmpeg (libavcodec); PipeWire / PulseAudio / ALSA - loaded at run time | desktops (UNVERIFIED per distro) | to be decided when the capability is built | none | - |
| notifications, geolocation, wake lock, file pickers | D-Bus services (org.freedesktop.Notifications, GeoClue2, xdg-desktop-portal), loaded at run time | desktops (UNVERIFIED per distro) | to be decided when built | none | - |

## 11. The boundary

**Crane's platform is an adapter, and the protocol is the only way to reach it.** Outside
src/platform/: no OS API (`std.c`, `std.posix`, `std.os`, `std.process`, `std.Io.Dir/File/net/Clock`,
`std.Thread.spawn`, `std.net`, `std.http.Client/Server`, `extern fn`, `getenv`, `builtin.os.tag`), no
libcurl, mbedTLS, BoringSSL, SQLite or LevelDB identifier, no OS framework call. Build-time tools, tests/, test
declarations and src/webdriver/ (while it is a separate executable, decision 18) are exempt.
Synchronisation primitives, allocators, `std.fs.path` and `std.time` constants are not OS access.

Held by `zig build lint-platform` (tools/lint_platform_boundary.zig, part of `zig build test`): per file
and per key against tools/platform_boundary_baseline.txt, a count that rises fails, a pair the baseline
lacks fails, and the baseline only goes down - built like lint-engine. The starting baseline is about
1,510 references in about 123 files (curl 687, SQLite/LevelDB 363, the clock bridge 228, mbedTLS 140,
files 50, randomness 20, threads 13, target branches 11, environment 1; tmp/plans/platform-inventory.md
has every one by file and line).

## 12. Adding an operation

A platform need that no operation meets becomes a new operation, requested from the integrator, who
owns protocol.zig. It lands in one change:

1. **The declaration**, in its area, named after the spec concept it is (or, where there is no spec,
   the OS concern). Its doc comment says who owns what it takes and returns, its thread, sync or
   async, and its unsupported path. C-representable types only (1.4). Gated on a capability unless
   every platform must provide it.
2. **kit/headless's unsupported answer**, so every platform has something to alias.
3. **Each built-in platform**: an implementation, or the alias with the capability `.unsupported`.
4. **Tests**: tests/platform for each built-in platform's implementation (bound with
   `platformProtocolBinding`), and a test of Crane's unsupported path with the capability forced off.
5. **This file**: the operation table, the capability table, the event table if it reports events,
   and each platform's link-plan row if the operation can be served by a system library.

## 13. Settled, and what is still open

**Settled** (the user, 2026-10-09; tmp/plans/platform-decisions.md, the OQ lines):

1. **Each artifact against its own platform.** build.zig builds one module graph per platform: the WPT
   runner and the test tiers against `testing`, the library, the CLI and the iOS build against the
   target's platform (section 1.1).
2. **The platform's native permission system, and no prompts of Crane's own.** darwin's permission
   capability is the OS permission system, per app: the adapter accesses the resource through the OS
   API and the OS presents whatever it presents. No per-site layer (section 8).
3. **Native system UI.** Dialogs and pickers are the platform's own, over the key window; with no window
   the spec's unsupported path applies. No app delegate or presenter is required (6.10).
4. **Per-Browser differences are options and state only**; implementations do not mix in one process,
   and OS-owned state (darwin's permissions) is shared by every Browser in the process (3.2).
5. **Layout input.** The layout operations are defined now (6.9); how a renderer reads the DOM and
   computed style is designed when the first real rendering host plugs in.
6. **Ship the smallest library** - the link-plan principle and the per-platform plans (section 10);
   darwin crypto for 0.1 is CommonCrypto and SecKey where they cover, the static kit for the rest.
7. **The storage engine contract** is the ordered, transactional key-value store with byte-ordered keys
   (6.6); IndexedDB's SQL-based persistence is rewritten over it (recipes step 4).

**Still open**

1. **Automation for an OS-governed permission.** WebDriver Set Permission (Permissions B.1.1), BiDi
   `permissions.setPermission` and testdriver's `set_permission` write the user agent's store, but on
   darwin the OS owns camera, microphone, geolocation and notifications, and Crane cannot write the
   OS's per-app decision. Options: (a) answer those descriptors with WebDriver's "unsupported
   operation" error on darwin - tests that script them run on the testing platform, where no OS
   governs anything; (b) an automation-only override in Crane's store that wins over the OS while a
   WebDriver session drives the Browser. Recommendation: (a) - (b) would make the OS's answer depend on
   who is driving.
2. **Deployment targets.** The link plans list what the current SDKs and distros ship; which system
   libraries a platform may rely on depends on the oldest macOS, iOS and distro releases Crane supports
   (Compression's Brotli needs macOS 12 / iOS 15; a WebSocket-capable distro libcurl needs curl 8.11),
   and those are not chosen. Recommendation: choose them before step 14 freezes a platform's defaults,
   and record each item's minimum version in its link-plan row.
3. **The engine's own libraries.** V8's ICU and its C++ runtime are linked by the engine adapter, not
   the platform; whether V8's prebuilt monolith could use the system libc++ on darwin
   (`use_custom_libcxx`) is UNVERIFIED and belongs to the engine protocol's work, noted here so the
   smallest-library principle reaches it.
