# Embedding Crane

Crane embeds two ways: as a Zig package (`crane-lib`), or as a C library from the `libcrane-<tag>` release.

## From Zig (`crane-lib`)

Crane is a Zig package. V8 is not in it - point `-Dv8-dir` at an unpacked V8 archive (see [Getting V8](building.md#getting-v8)):

```bash
zig fetch --save git+https://github.com/crane-casa/crane#v0.1.0     # or #main for the newest
```

```zig
// build.zig
const crane = b.dependency("crane", .{
    .target = target,
    .optimize = optimize,
    .@"v8-dir" = b.option([]const u8, "v8-dir", "An unpacked V8 16.0.141.32 archive") orelse "",
});
exe.root_module.addImport("crane", crane.module("crane"));          // the Zig API
// or the C ABI: exe.root_module.addImport("crane_c", crane.module("crane-c"));
//               exe.root_module.linkLibrary(crane.artifact("crane"));
```

```zig
const crane = @import("crane");

var rt = try crane.initRuntime(.{}); // the snapshot built into Crane; .snapshot_path overrides it
defer rt.deinit();
var browser = try crane.Browser.create(allocator, .{});
defer browser.deinit();
try browser.navigate("data:text/html,<title>Hello</title>");
var result = try browser.eval("\"ran \" + (6 * 7)");
defer result.deinit();
```

[`examples/zig-consumer/`](../examples/zig-consumer/) is a complete consumer of both the Zig API and the C ABI (`zig build test -Dv8-dir=<dir>` builds and runs them; each prints `ran 42`). Every nightly builds a copy of it against Crane fetched by URL and hash - what `zig fetch` gives a dependent project, which holds only `build.zig.zon`'s `.paths` - and runs it (`crane_release package-check`).

The C ABI ([`include/crane.h`](../include/crane.h)) is thread-safe: every call blocks until the Browser's thread answers, and each options struct begins with `struct_size`.

### Every page is in your process

The library starts no process, on any system: each Browser is a thread of your program, and its pages are on it. `crane_has_page_processes()` says so to a C host that asks (Zig: `crane.has_page_processes`), as a later version may have others. On iOS an app may start none at all, and Crane is built for it without the parts that only a second process needs; `-Dplatform-without=page_processes` leaves them out anywhere else.

What that gives up: a page that ends its process ends your program, with everything that the other pages hold. A fault in Crane or in its JavaScript engine does that. What a page's script does is held back before:

- **Memory.** `.js_memory_limit` (C: `js_memory_limit`) is how many bytes the scripts of one agent may hold; without one it is the engine's own ceiling. Script that goes past it ends its Browser (`CRANE_EVENT_CRASHED`) or its worker, and not your process. Give each page a Browser of its own, on one `Profile`, where one page's end is to take no other page along. `.picture_memory_limit` is how many bytes a picture of a page, or 32 sheets of a print, may take for what is seen of it, 1 GB without one; `.print_file_limit` is how many a print may have of a disk, where it goes into a file as it is made, 1 GB too. A page that needs more is refused, with an error, and goes on.
- **Files of sites.** With a `.profile_dir` what pages write with `navigator.storage.getDirectory()` is under `files/` there. Without one it is in memory, a quarter of the machine's at most, or of the container's: `.file_memory_limit` is another number. That is for one Browser or Profile; a host with many gives all of them one bound, `.file_memory`.
- **Time.** A script that does not come to its end holds its Browser's thread, and each call that waits for that thread; no other Browser waits. An evaluation comes back after its time, 30 s unless you say another, and lets the script go on. `crane_tab_stop_script` stops it, from any thread (Zig: `browser.browserHost().abortTabScript(tab)`), and the page goes on with its next task.
- **Depth.** A script that calls itself without end gets its `RangeError`.

These limits have three holes that are known and not repaired yet: a page can still end the program that it is in ([#1612](https://github.com/crane-casa/crane/issues/1612), [#1613](https://github.com/crane-casa/crane/issues/1613), [#1945](https://github.com/crane-casa/crane/issues/1945)). A page in a process of its own takes nothing with it through any of them.

A program that needs more than that has its pages in Crane's own processes: it starts `crane --process-per-tab` beside itself and talks to it over the Chrome DevTools Protocol or MCP ([the command line](cli.md)). Each tab ends alone then, the client is told, and the same tab can be loaded again.

### A profile directory

With `.profile_dir` a Browser keeps what its pages store for the next one on that directory. Two errors say that it cannot have it:

- `error.ProfileInUse`: another live Browser has it, in this process or in another one.
- `error.ProfileTooNew`: a newer Crane used it, and keeps it in a form that this one does not know. Nothing in it was changed. `Profile.lastUsedBy(allocator, directory)` says which Crane it was, or null. The way out is another directory.

In C they are `CRANE_ERR_PROFILE_IN_USE` and `CRANE_ERR_PROFILE_TOO_NEW`; the directory's file `CRANE_VERSION` has the Crane's version on its second line.

### The back/forward cache

A Browser keeps up to 8 pages its tabs left, for 600 s, so that going back shows one again without loading it (Firefox's cap, Blink's time to live). Under memory pressure it gives them back: all of them at the OS's critical level, all but the newest 3 at its warning, and it keeps no more than that until the level drops - the level the platform reads (macOS's memory-pressure source; on Linux, `/proc/meminfo` and the process's cgroup) or a CDP client simulates (`Memory.simulatePressureNotification`). An embedder that never goes back - a crawler, a page dump - can turn the cache off, or size it:

```zig
var browser = try crane.Browser.create(allocator, .{
    .back_forward_cache_size = 0, // none kept (Chrome's --disable-back-forward-cache); default 8
    .back_forward_cache_ttl_seconds = 60, // default 600
});
```

From C, `crane_browser_options_t` has `disable_back_forward_cache`, `back_forward_cache_size` and `back_forward_cache_ttl_seconds` (0: the defaults), as Android WebView's `setBackForwardCacheEnabled` and `BackForwardCacheSettings`.

A Browser exposes the [TestUtils Standard](https://testutils.spec.whatwg.org/)'s `TestUtils` namespace (`TestUtils.gc()`) only when it is created with `.enable_test_utils = true` (C: `enable_test_utils` in `crane_browser_options_t`; crane: `--enable-test-utils`). It is off by default, as the Standard asks of a shipping configuration; an embedder that runs tests which use it, such as web-platform-tests, turns it on. Every window and worker of the Browser follows the setting.

### Closing a tab

A tab that is closed (`BrowserHost.closeTab`; from C `crane_tab_close`) goes whatever its page does, and the call returns soon after. The page has half a second for its `visibilitychange`, `pagehide` and `unload` listeners, all of them together, and then the tab closes without the rest. A script that runs in the tab, and keeps it from closing, is stopped after as long.

With `prompt_unload` the page is asked first: its `beforeunload` listeners run, and a prompt that they ask for is answered by its user, or by the embedder (`answers_dialogs`), however long that takes. The listeners have half a second of their own, the wait for the answer not counted. Answered "stay", the tab stays, with its scripts as they were.

`.close_wait_ms` is the time, in milliseconds (500 by default).

### Taking a busy tab elsewhere

Every page of a Browser shares its thread. `BrowserHost.navigate`, `reload` and `traverseHistory` go between two tasks of the page, so they wait for a script that runs now. It has eight seconds (`.busy_ms`), and then it is stopped and the navigation goes on.

### Gamepads

Crane reads no gamepad itself: the program that it is in has its own way to its devices, and gives the Browser the whole list, as its gamepads stand now, at the pace at which it reads them (`navigator.getGamepads()`, `gamepadconnected`). From any thread:

```zig
var pad: crane.GamepadState = .{ .device = 1, .mapping = .standard, .axis_count = 4, .button_count = 17, .effects = .{ .dual_rumble = true } };
pad.buttons[0] = .{ .value = 1, .pressed = true, .touched = true };
try browser.setGamepads(&.{pad}); // what is in no list any more was disconnected
```

From C it is `crane_browser_set_gamepads`. A page learns of a gamepad once somebody has pressed a button or moved a stick while the page was shown, and a frame needs the `gamepad` permissions policy. When a page wants a gamepad to vibrate, the Browser's listeners hear `gamepad_effect` (C: `CRANE_EVENT_GAMEPAD_EFFECT`) with the strength and the time, and with no effect when it is to be still at once.

## Embedding Crane from C

The `libcrane-<tag>` release has `libcrane-<tag>-<target>.tar.gz` for each target. `lib/libcrane.a` is one self-contained static library - Crane, its JavaScript engine, the engine's C++ runtime and the C libraries Crane compiles in - so a C program links nothing else of Crane's; it keeps its debug information, so it is large. It is built with the checks the release crane is built with ([what the shipped build checks](building.md#what-the-shipped-build-checks)). `lib/crane-link.txt` holds the system libraries and frameworks to link beside it (on Linux, glibc's `-lm -lpthread -ldl -lrt` too: a system `cc` links only what it is told), and `include/crane.h` the API. The engine's startup snapshot is inside `libcrane.a`: `crane_process_init` with no `snapshot_path` starts from it (a path overrides it, [`include/crane.h`](../include/crane.h)):

```bash
tag=libcrane-v0.1.0 target=linux-x86_64
tar -xzf $tag-$target.tar.gz
cc app.c -I$tag-$target/include $tag-$target/lib/libcrane.a $(cat $tag-$target/lib/crane-link.txt) -o app
```

The installer can install the library too (`--lib`), with a `pkg-config` file: `cc app.c $(pkg-config --cflags --libs crane)` ([the installer](install.md#the-installer)).

[`examples/c-consumer/main.c`](../examples/c-consumer/main.c) loads a page and prints `ran 42`; the release pipeline links and runs it against every library asset before it publishes one, with the system's own `cc` (`linux-arm64`, which the release host has no C toolchain for, with `zig cc`).
