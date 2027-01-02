# Web Platform Tests (WPT) Integration

This document describes how to set up, run, and interpret Web Platform Tests in Crane.

## Overview

### What is WPT?

[Web Platform Tests (WPT)](https://web-platform-tests.org/) is the official test suite used by all major browsers to ensure interoperability. It contains over 1.7 million tests covering virtually every web platform API.

Crane integrates with WPT to:
- **Measure spec compliance** against the same tests browsers use
- **Track implementation progress** over time
- **Identify API gaps** through test failures
- **Ensure browser compatibility** for all implemented specs

### Why WPT?

Using WPT ensures that Crane's implementations behave identically to Chrome, Firefox, and Safari. When a WPT test passes, you can be confident that:
1. The implementation matches the WHATWG specification
2. The behavior is consistent with major browsers
3. Web content will work correctly

### What We Test

Crane runs WPT tests for all implemented WHATWG specifications:

| Category | Standard | Description |
|----------|----------|-------------|
| `url/` | URL Standard | URL parsing, serialization, URLSearchParams |
| `encoding/` | Encoding Standard | TextEncoder, TextDecoder, legacy encodings |
| `console/` | Console Standard | Console logging APIs |
| `mimesniff/` | MIME Sniffing | MIME type parsing and detection |
| `streams/` | Streams Standard | ReadableStream, WritableStream, TransformStream |
| `fetch/` | Fetch Standard | Request, Response, Headers, Body |
| `xhr/` | XMLHttpRequest | XMLHttpRequest API |
| `dom/` | DOM Standard | EventTarget, Node, Element, Events |
| `html/` | HTML Standard | Non-rendering HTML APIs |

## Setup

### Prerequisites

1. **V8 JavaScript Engine** - V8 16.0.141.32 (Chrome 160's) with ICU, as
   Crane's static archives in `jsengines/v8/16.0.141.32-1/`, built for this
   host (macOS arm64 or Linux x86-64) against Chromium's own libc++, with ICU's
   code and data linked in (no icudtl.dat beside the binary). A system V8
   (Homebrew's, a distribution's) is never linked.
   ```bash
   # Builds and installs the archives (~25 GB of disk while it builds)
   scripts/build-v8.sh all

   # Or copy jsengines/v8/16.0.141.32-1/ from a host of the same OS
   # and check it against its SHA256SUMS
   ```

2. **libuv** (for async operations)
   ```bash
   # macOS (Homebrew)
   brew install libuv

   # Ubuntu/Debian
   apt install libuv1-dev
   ```

3. **Zig 0.17.1**
   ```bash
   # Download from https://ziglang.org/download/
   ```

### Getting the WPT Submodule

The WPT test suite is included as a git submodule. There are two ways to get it:

**Option 1: Clone with submodules** (recommended for new clones)
```bash
git clone --recursive https://github.com/bcardarella/crane.git
cd crane
```

**Option 2: Initialize submodule in existing clone**
```bash
cd crane
git submodule update --init
```

The WPT tests will be located at `tests/wpt/`.

To move `tests/wpt` to a newer upstream WPT revision (the fork, the worklist and the pool's trees),
follow [docs/wpt-update.md](wpt-update.md).

### WPT Server Configuration

Some WPT tests use server-side template substitution (files ending in `.sub.js`, `.sub.html`, etc.). These require the Python WPT server to be running with proper port configuration.

Create `tests/wpt/config.json` with the following content:

```json
{
  "browser_host": "localhost",
  "bind_address": true,
  "alternate_hosts": {},
  "check_subdomains": false,
  "ports": {
    "http": [8000, 8001],
    "https": [8443, 8444],
    "ws": [9001],
    "wss": [9443],
    "h2": [9000]
  },
  "ssl": {
    "type": "pregenerated",
    "pregenerated": {
      "host_key_path": "tools/certs/web-platform.test.key",
      "host_cert_path": "tools/certs/web-platform.test.pem"
    }
  }
}
```

**Why these settings?**
- **WebSocket ports (`ws`, `wss`)**: Required for tests that use `{{ports[ws][0]}}` substitution
- **HTTPS ports**: Required for secure context tests (`.https.html` files)
- **SSL with pregenerated certs**: Enables HTTPS/WSS without generating certificates

**Note**: This file is gitignored in the WPT submodule by design - it's local configuration.

## Running Tests

### Basic Usage

Run all in-scope WPT tests:
```bash
zig build wpt
```

### Filtered Tests

Run tests for a specific category:
```bash
# URL tests only
zig build wpt -- url/

# Encoding tests only
zig build wpt -- encoding/

# Multiple categories
zig build wpt -- url/ encoding/ streams/
```

### Command-Line Arguments

Arguments after `--` are passed to the WPT runner:

```bash
# Run specific test file
zig build wpt -- url/url-constructor.any.js

# Run tests matching a pattern
zig build wpt -- streams/readable-streams/
```

### What One File Leaves for the Next

The runner drives the `crane` beside it, a browser for each of its processes, which has every file in one browser context, a window each: a font, a cached answer, a connection and what a page stored are there for the next file, as in the browsers' own runner. Before each file the windows, the cookies, the control of cookies and the permissions of the earlier ones go. A browser ends after a file that timed out, that erred, or that left a service worker registered.

The clipboard is not emptied. No command of the DevTools protocol does that, and nothing hangs on it: the 457 files of `clipboard-apis`, `editing`, `selection` and `html/editing` and every other one that names the clipboard, paste or `execCommand` of copy and cut had the same 143,599 results beside a runner that empties it, one after the other, in the list's order and in two shuffled ones (January 2, 2027; GitHub #2040).

### With a Collection Wherever Memory Is Asked For

V8 collects where something is allocated and no room is left: in the middle of any function of the V8 adapter, but once in millions of its calls. A function that has an object by a handle that keeps nothing, or by its address, and allocates before it reads it, works in every test and ends the browser on some page, some day (GitHub #1645). These two options build a runner that collects at one in so many of the places where the adapter allocates:

```bash
# The young generation, at one place in 12
zig build wpt-runner -j2 -Dv8-collect-young=12

# Everything, at one place in 80: slower, and it finds more in fewer files
zig build wpt-runner -j2 -Dv8-collect-full=80
```

In the bug-finding runner a test can also name the place: `TestUtils.collectAt(place, full)`, Crane's own (specs/supplementary/testutils-collect-at.idl). `crane/bst598-gc-places-*.html` go through every place of some 700 attributes and calls of a page's, and some 80 of a worker's, with it, each as the first of its kind and as the second (GitHub #1662). New attributes come by themselves. `crane/bst598-gc-places-realm-*.html` do the same to the making of a frame's realm, which waits until something asks for it and has some 300 places and more: each file takes one in 24 of them, so what is asked is all of them together (GitHub #2269). In the production runner each is done once.

The bug-finding runner takes the two options too. With `-Dv8-extra-flags='--gc-global --compact-on-every-full-gc'` beside `-Dv8-collect-full=40` every collection is a full one that moves what it can. A file that ends in a crash is one that a page can meet. So is a subtest that the plain runner passes and this one does not, unless it is about time: #1652, #1671 and #1672 were found so. The numbers of subtests and the times of such a run are nobody's otherwise.

### WebDriver's Own Tests, and the Reference Tests

Crane's runner takes the tests of pages (testharness). The tests of WebDriver itself (`tests/wpt/webdriver/tests`) are written in Python, and the reference tests compare pictures: both are run by the suite's own runner, which starts `crane-webdriver` and speaks to it as any client does. That one starts the `crane` beside it for each session, so what is tested is the browser that ships.

```bash
zig build crane-release crane-webdriver-release -j2
cd tests/wpt
./wpt --venv /tmp/wpt-venv run --yes --no-pause-after-test --no-manifest-update \
  --webdriver-binary ../../zig-out/bin/crane-webdriver \
  --log-wptreport /tmp/webdriver.json crane webdriver/tests/classic
```

- Name a folder or a file instead of `webdriver/tests/classic` for a part of it, or a folder of reference tests (`css/css-flexbox`). `--processes 4` runs four beside each other, each with a browser of its own.
- The first run makes a Python environment in the folder of `--venv`, from the network. The suite's host names have to be in the machine's hosts file: `./wpt make-hosts-file` prints them.
- `webdriver/tests/bidi` and `webdriver/tests/interop` want a WebSocket of the session, which `crane-webdriver` does not offer yet ([#297](https://github.com/crane-casa/crane/issues/297)): all but one of their tests end at their setup.
- The report has each test with the first line of what failed (`message`).

## Understanding Results

### Output Location

Test results are written to:
- **Console**: Summary statistics
- **File**: `wpt-results/wptreport.json` (wpt.fyi compatible format)

### Console Output

After running tests, you'll see a summary like:
```
================================
WPT Test Results
================================
Tests:     156
Subtests:  4832
  Passed:  4521 (93.6%)
  Failed:  287
  Timeout: 12
  NotRun:  12
================================
```

### wptreport.json Format

The JSON report follows the [wpt.fyi format](https://github.com/nicferrier/wpt-webdriver-results-schema):

```json
{
  "run_info": {
    "product": "whatwg-zig",
    "browser_version": "0.1.0",
    "os": "darwin",
    "processor": "aarch64",
    "revision": "abc123"
  },
  "time_start": 1699000000000,
  "time_end": 1699000100000,
  "results": [
    {
      "test": "/url/url-constructor.any.js",
      "status": "OK",
      "message": null,
      "duration": 1234,
      "subtests": [
        {
          "name": "URL constructor, empty string",
          "status": "PASS",
          "message": null
        }
      ]
    }
  ]
}
```

### Status Meanings

**Test-level status** (overall test file):
| Status | Meaning |
|--------|---------|
| `OK` | Test file executed successfully |
| `ERROR` | Test file failed to execute (syntax error, missing dependency) |
| `TIMEOUT` | Test file exceeded time limit |

**Subtest-level status** (individual assertions):
| Status | Meaning |
|--------|---------|
| `PASS` | Assertion passed |
| `FAIL` | Assertion failed |
| `TIMEOUT` | Subtest timed out |
| `NOTRUN` | Subtest was skipped (precondition failed) |
| `PRECONDITION_FAILED` | Test prerequisites not met |

### Timeouts

- **Normal timeout**: 10 seconds per test
- **Long timeout**: 60 seconds (for complex async tests)

Tests marked with `<meta name="timeout" content="long">` use the extended timeout.

## In-Scope Categories

These WPT directories are tested because they correspond to implemented WHATWG specs:

| Directory | Status | Notes |
|-----------|--------|-------|
| `url/` | Active | Full URL Standard coverage |
| `encoding/` | Active | TextEncoder/Decoder, legacy encodings |
| `console/` | Active | Console API |
| `mimesniff/` | Active | MIME type sniffing |
| `streams/` | Active | Streams Standard |
| `fetch/` | Active | Fetch API (Request, Response, Headers) |
| `xhr/` | Active | XMLHttpRequest |
| `dom/` | Active | DOM events, nodes, elements |
| `html/` | Partial | Non-rendering tests only |

### HTML Category Exclusions

Within `html/`, some subdirectories are excluded because they require rendering:
- `html/rendering/` - Layout and painting
- `html/canvas/` - Canvas 2D API
- `html/semantics/embedded-content/media-elements/` - Video/audio playback
- `html/webappapis/animation-frames/` - requestAnimationFrame

## Out-of-Scope Categories

These categories require rendering engines, graphics APIs, or browser-specific features that Crane doesn't implement:

| Category | Reason |
|----------|--------|
| `css/` | Requires layout engine |
| `2dcontext/` | Requires Canvas rendering |
| `webgl/`, `webgl2/` | Requires GPU/graphics |
| `webgpu/` | Requires GPU/graphics |
| `visual/` | Visual regression tests |
| `intersection-observer/` | Requires layout |
| `resize-observer/` | Requires layout |

### Additional Exclusions

These paths are excluded regardless of category:
- `*/support/` - Helper files, not tests
- `*/resources/` - Test resources
- `*-manual.html` - Manual (human) tests
- `*-ref.html` - Reference images for visual tests
- `/infrastructure/` - WPT infrastructure tests
- `/tentative/` - Experimental/unstable tests

## Troubleshooting

### V8 Linking Errors

**Problem**: `error: unable to find v8` or linker errors

**Solution**: Ensure V8 is installed and library paths are configured:
```bash
# macOS: Check Homebrew paths
ls /opt/homebrew/opt/v8/lib/

# If missing, reinstall V8
brew reinstall v8
```

### Submodule Issues

**Problem**: `tests/wpt/` is empty

**Solution**:
```bash
git submodule update --init --recursive

# If that fails, try:
git submodule deinit -f tests/wpt
git submodule update --init tests/wpt
```

### Asked Again

A comparison of two builds asks every file that changed again, on both sides, in fresh browsers (`wpt_ab`, its re-runs): what is lost each time is a loss, what is lost once is chance.

Some tests race themselves. Ten upstream files link `/fonts/ahem.css` and measure their boxes in a script at the end of the body, without waiting for the font. The first of them that a browser opens measures its own font and fails, each later one finds the font in the cache and passes: in Crane, and in Chrome 160, Firefox 162 and Safari 27.3 alike (GitHub #2256, reported upstream: #2326). In a run of everything, which of the ten comes first changes from run to run. In a re-run of a few files it is soon the same one each time, and chance looks like a loss.

So each new browser of a re-run opens one page before its files, on both sides: `--first=css/css-text/white-space/trailing-space-before-br-001.html`, a test that waits for the font. It is in no journal and no report. A runner from before the option (`--capabilities` says `first-page`) has neither side open it.

The run that is published opens no such page: what it says is what a browser gives. There the ten files go on to waver, and their lines stay in `tools/wpt_build_differences.txt` until the tests wait for their font.

### Test Timeouts

**Problem**: Many tests timing out

**Possible causes**:
1. **V8 initialization slow**: First run may be slower
2. **System load**: Close other applications
3. **Infinite loops**: Check for implementation bugs

**Solution**: Run a smaller subset first:
```bash
zig build wpt -- url/url-constructor.any.js
```

### Missing Browser Globals

**Problem**: `ReferenceError: window is not defined`

**Solution**: This indicates a WPT test requires browser globals that aren't implemented. Check if the test is in the exclusion list or if a new global needs to be added.

### Build Failures

**Problem**: Build fails before tests run

**Solution**:
```bash
# Clean and rebuild
rm -rf zig-cache zig-out
zig build wpt
```

### Interpreting Failures

When tests fail, check:

1. **Is it a known gap?** - Some features are intentionally unimplemented
2. **Is it a spec change?** - WPT may have updated for new spec versions
3. **Is it a bug?** - Create an issue with the failing test path

To investigate a failure:
```bash
# Run just the failing test
zig build wpt -- url/url-constructor.any.js

# Check the wptreport.json for details
cat wpt-results/wptreport.json | jq '.results[] | select(.test == "/url/url-constructor.any.js")'
```

## Test File Types

WPT uses different file extensions to indicate how tests should run:

| Extension | Context | Description |
|-----------|---------|-------------|
| `.html` | Document | HTML document test |
| `.any.js` | Multiple | Runs in window, worker, and service worker |
| `.window.js` | Window | Window/document context only |
| `.worker.js` | Worker | Web Worker context only |

## Further Reading

- [WPT Documentation](https://web-platform-tests.org/writing-tests/)
- [wpt.fyi Dashboard](https://wpt.fyi/) - Browser results comparison
- [testharness.js API](https://web-platform-tests.org/writing-tests/testharness-api.html)
- [WHATWG Standards](https://spec.whatwg.org/)
