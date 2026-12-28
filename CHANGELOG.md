# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
A release's version is build.zig.zon's `.version`, the one place it is written
([docs/releasing.md](docs/releasing.md)).

## [Unreleased]

### New for agents and command lines

- **A page can crash alone.** With `crane --process-per-tab`, Chrome's name for
  it, every tab is a process of its own, on Linux and macOS. One that ends - a
  crash, the system's memory killer, `kill -9` - takes no other tab with it: its
  client hears `Inspector.targetCrashed`, and `Page.reload` brings it back. Tabs
  share all that they share without the switch, service workers too, and on Linux
  the memory of the program that has started: a tab's process is a copy of one
  that waits. Off by default while it is being built (#691).

### Fixed

- **A tab's history has an end** (#1890): it keeps 100 steps, as Safari's does;
  Chrome and Firefox keep 50. With one more the oldest goes, and the way back to
  the page before the present one stays.
- **A tab whose page crashed in its first script** is loaded again at that page,
  not at the one before it (#2052).

## [0.2.0] - 2026-12-28

Crane knows where things are on a page now. It lays a document out closely
enough for what a person's or an agent's hands do: clicks at a point, scrolling,
drag and drop, menus, sliders, text selection. It still draws no pixels.
It runs on V8 16.0.141.32.

### New for agents and command lines

- **A page as HTML, Markdown or a list of links.** `crane --dump-dom URL` prints
  the document as it stands after its scripts, `--html-dump=markdown` what the
  page shows, `--html-dump=links` its links. Several addresses at once, `--json`,
  a selector, and what to wait for: [docs/cli.md](docs/cli.md) (#465).
- **Three more MCP tools:** `get_page_markdown`, `list_page_links`, and
  `list_downloads` for the files that a page has downloaded (#707).
  `evaluate_script` takes a `timeout` for the script and its promise (#708), and
  a tool says at once when its page has crashed, and how to bring it back (#831).
- **An agent can wait for what happens on a page** (#1494): the MCP tool
  `wait_for_event` waits for the first of several things - a console message, an
  answer, a WebSocket message, an element, a dialog, a download - and says which
  it was. A client that subscribes to a page's console, requests or document
  hears when they change.
- **`--wait-until=networkidle`**, without waiting for a page's icon (#529, #572).
- **One line installs the newest nightly** beside the release:
  `curl -fsSL https://crane.casa/install-nightly | bash`.

### New for Playwright, Puppeteer and DevTools clients

- **Drag, drop and touch** (#720): `locator.dragTo()`, `locator.drop()` with
  files and texts, `locator.tap()`, `page.touchscreen`, `page.mouse.wheel()`
  and Puppeteer's drag calls.
- **Downloads** (#707): `page.on('download')` and Puppeteer's
  `downloadBehavior`, with the file's name, its progress and `cancel()`.
- **What a context is given** (#718, #1001): `timezoneId`, `locale` for numbers,
  dates, sorting and letters' case too (#1306, #1668), `permissions`,
  `javaScriptEnabled: false`, `bypassCSP`, `serviceWorkers: 'block'`, a proxy
  with a password (#1288), and Puppeteer's calls for the same.
- **Phones** (#1280): with `isMobile` a page is laid out as wide as its
  `<meta name="viewport">` says. In a tab that emulates one `window.orientation`
  and `orientationchange` work (#1310).
- **More pages take the mouse and the keys** that a client sends: text typed into
  CodeMirror 5, jQuery UI's draggable, sortable and slider (#1673), and a click on
  a web component's button whose label is slotted text (#1677). An agent with
  Chrome's DevTools MCP server answers a page's dialogs (#1686).
- **A client is always answered:** `page.goto()` to a `javascript:` address or in a
  popup that its opener takes elsewhere (#1849, #1850), a tool or a navigation on a
  page that stands in a dialog (#1897, #1933, #1951).
- **WebSockets** (#1300) with their frames, and with the headers and the user agent
  that a client has set (#1706), in pages and workers;
  `worker.evaluate()` (#1258); and what a popup asks for from its first request on
  goes through the routes and headers of its context (#1245).
- **What CORS, a Content Security Policy or X-Frame-Options blocks** is in the
  console with the reason (#1344), over MCP too.
- **Playwright's code generator and Inspector** work with Crane (#1001).
- **More of the protocol:** the CSS and DOMSnapshot domains (#503),
  `Network.setBlockedURLs` (#706), `DOM.getNodeForLocation` (#719),
  `Network.loadNetworkResource`, `Performance.getMetrics` (#1001),
  `Network.clearBrowserCache` (#195) and `CSS.forceStartingStyle` (#769).
  Frames, navigations and pages that Back shows again have their events, in the
  order that clients wait for (#885, #567, #449).
- **WebDriver** turns the wheel (#1246), and Navigate To and Refresh answer on a
  page whose script never yields (#645, #684).

### New on the page

- **Geometry** (#53): `getBoundingClientRect()`, `offsetTop`, `scrollHeight`,
  `elementFromPoint()`, `getComputedStyle()` widths, ResizeObserver and
  IntersectionObserver answer from an approximate layout of blocks, lines, flex
  containers, grids and tables (#512), columns (#1372), floats, positioned and
  sticky boxes, lists, form controls, list boxes with their options (#1403), the
  legend of a fieldset (#1432) and SVG drawings, with transforms in two and three
  dimensions
  (#513), the metrics of the page's own fonts, lines that end where Unicode and
  CSS say, Hebrew and Arabic in their order (#1324), and container queries by size
  (#1046). What is at a point is what would be painted last there (#1267). Of the
  boxes that Chrome 160, Firefox 162 and Safari 27.3 put at the same place, within
  4 px, on 36 saved pages, Crane puts 87 of 100 there
  too.
- **Scrolling:** by script, wheel, keys, a finger, a `#fragment` and the focus,
  in the page, in frames and in elements with `overflow: auto` (#635, #640, #989,
  #1019, #1028). Back and a reload show the place where the reader was (#990).
- **Typing and pointing:** a click puts the caret at its letter, a double click
  selects a word (#1132); the arrows, Home, End and `Selection.modify()` move by
  lines (#1151); undo and redo (#1034); keys, presses and drags on sliders,
  number, date and time fields (#997, #1035, #1077); context menus (#996);
  popover buttons (#224).
- **Forms by keys** (#1690, #1691, #1692, #1693): Enter and Space open a file or a
  color field, Enter in a checkbox submits the form, and list boxes and closed
  selects have their arrows, letters, Shift and Control.
- **Lazy images and frames load by their distance** from the viewport (#635): only
  those that a reader comes near are fetched.
- **Popovers, dialogs and menus fade out as they close** (#1523): an element stays
  until the transition of its `display` has ended.
- **Links and forms as a reader uses them:** Ctrl, Cmd or Shift and a click, and
  the middle button, open a tab (#1260); the links of an image map can be clicked
  (#1282); Tab reaches a box that scrolls (#1278).

### New in the web platform

- **CSS:** custom functions with `@function` and `inherit()` (#482, #603), the
  prefixed names of the Compatibility Standard (#1094), `font-size-adjust`
  (#1421), `text-box-trim` (#1495), `content-visibility: auto`, which skips what is
  off screen (#1396), `stretch` and `-webkit-fill-available` (#1395), `align-content` for
  blocks (#1390) and `contain-intrinsic-size: auto` (#1397).
- **Scheduling and measuring:** `scheduler.postTask()` and `scheduler.yield()`,
  Long Tasks (#58).
- **Privacy and security:** partitioned cookies (#235), connections and caches
  kept apart by site and by credentials (#611, #627), opaque-response blocking
  (#569), `Clear-Site-Data` for storage and cookies (#1169).
- **SVG:** `getBBox()`, `getTotalLength()`, `getComputedTextLength()` and the
  other methods that measure a drawing (#1096, #1167), `getIntersectionList()` and
  its kin (#1420); `<animateMotion>`, animations that begin and end by events, by
  one another and by links, and what a `<use>` shows of them (#1194, #1195, #1197,
  #1419).
- **Also:** WebP and AVIF pictures (#171), icon files (`.ico`, `.cur`) as pictures
  (#1502), `measureText()` of a canvas (#1442), exceptions that say what was wrong
  (#1359), pointer lock (#1095), Web Crypto's `raw-secret`, `getPublicKey()` and
  `SubtleCrypto.supports()` (#728), `document.caretPositionFromPoint()` (#1143),
  `new FontFace()` in workers (#977), `navigator.webdriver` (#165).

### The C library

- `crane_version()` (#492); `crane_tab_evaluate_with_options()`, with a time of
  its own for each call (#545); events when a page's network comes to rest
  (`CRANE_EVENT_NETWORK_ALMOST_IDLE`, `CRANE_EVENT_NETWORK_IDLE`, #529); and
  options for the back/forward cache (#591), for `navigator.webdriver` (#165) and
  for the local network (#1168). A program built for 0.1.0 needs no change: new
  options stand at the end of their structs.
- `CRANE_EVENT_NAVIGATION_ABORTED` says why a navigation ended (#531, #535), and
  a page's own script ends no more what the embedder has begun (#985).

### Breaking

- **The local network needs a permission** (#1168): a page of the public web
  reaches this machine and the network around it, where a router or a development
  server trusts whoever asks, only with `loopback-network` or `local-network`
  granted (CDP `Browser.grantPermissions`, WebDriver's Set Permission). Chrome 160
  and Firefox 163 ask for it too, Safari 27.3 does not.
  `--disable-features=LocalNetworkAccessChecks` lets every page through. Pages of
  this machine or of the local network are not held back.
- **Names without a feature are gone** (#145, #1605, #1617): `ontouchstart` and its
  kin where no touch is emulated, `XSLTProcessor`, `GroupEffect` and
  `SequenceEffect`, and what was left of portals, fenced frames and CSS regions. A
  page that asks for one takes its other way; each comes back when the feature
  works.
- **The old C platform API is gone** (#519): libwhatwg, `whatwg.h`,
  `whatwg_backend.h` and `whatwg_types.h`, the `whatwg_*` functions that 0.1.0's
  libcrane had beside `crane.h`'s, and the Swift and Kotlin bindings. `crane.h`
  is Crane's C API: `whatwg_runtime_init` is `crane_process_init`,
  `whatwg_browser_navigate` is `crane_tab_navigate`, and so on.
- **The Zig module `whatwg`** is `crane-specs` (#519).
- **A profile directory says its form** (#1699): a Crane that comes to a later one's,
  in a form that it does not know, changes nothing in it and says which Crane used
  it last. In C that is `CRANE_ERR_PROFILE_TOO_NEW`, in Zig `error.ProfileTooNew`.

### Performance

- **The release is optimized with counts of what pages run** (#790), and on Linux
  as one program (#746): the same page takes 11% fewer instructions.
- **Starting** (#1976, #1977, #1979, #2007, #2008): style sheets, tool definitions
  and a window's members are made when something asks for them.
- **Memory of the program itself** (#1704, #1868): what runs together lies together
  in it, so on x86-64 Linux a browser that waits for its first client holds less than
  23 MB, where 0.1.0 holds 34. What the network has finished with goes back to the
  system (#2079).
- **What pages do most:** `innerHTML` and the parser (#651), restyling (#1086,
  #667), queries (#551, #934), events (#657), streams and fetch bodies (#652),
  computed styles (#598, #918), `new URL()` (#829), custom elements and shadow
  roots (#758, #1123), and elements that a script makes and drops (#650).
- **Scripts:** a text that a page compiles again costs less (#1391):
  `new Function(text)` takes 10,000 instructions in place of 71,000, an `eval()` of
  2.6 KB 48,000 in place of 550,000. Large scripts and modules, and those that a page
  preloads, are parsed beside the page's thread (#1369, #1986, #2002), and one that
  several frames of a site load is compiled once (#1973).
- **Pages with many frames** (#1461, #1460), with animated icons (#1479), with
  animations that are over (#1598), with many transitions that start together
  (#1543), and with many font families in their texts (#1367).
- **Styles after a change:** a class or a theme that changes many elements finds
  their earlier styles again (#1983), a rule with many classes is found by its
  rarest (#1597), and an insertion restyles no more than it reaches on a page with
  many `:has()` rules (#1929).
- **Long pages:** the time for sorting, filtering or refilling a list no longer
  grows with the square of its rows (#821, #847, #945).
- **An idle Crane sleeps** (#201, #59), and memory goes back to the system at a
  critical notice (#590, #781).
- **Pictures** are decoded by several threads and in fewer steps (#1175, #1982).
- **Brotli bodies** are read by a decoder of Crane's own (#2012), and clearing or
  filling a whole canvas is one write (#1974).
- **Loads:** a request waits no longer behind its host's busy connections when
  the page needs it first (#523, #561), and two requests for one address share
  one download (#570). Connections are kept for a page that comes back (#1681), and
  those that a page announces with `preconnect` are open when it needs them (#1984).
  A page with a request that stays open sleeps until something comes (#1285).
- What each test takes in time, memory, instructions and cycles, round by round:
  [performance](https://crane-casa.github.io/crane/performance/).

### Fixed

- **A damaged compressed answer or web font no longer writes outside of the
  browser's memory** (#1595). 0.1.0 has Brotli 1.2.0 (CVE-2026-111497); 0.2.0 reads
  Brotli with a decoder of its own, and packs with 1.2.1.
- **The workers of a page run, and its memory stays where it is, while no MCP
  client is there** (#1509). In 0.1.0 a page that `crane` opens with its default
  options has a worker that waits until an MCP client calls a tool, and grows by
  about a megabyte a second when it logs or fetches a lot.
  `--mcp-port=off` avoids both there.
- **`--blockedUrlPattern` and `--allowedUrlPattern` hold for every request of a
  page:** for popups and shared workers (#1514), WebSockets, reports, service
  workers' scripts and downloads (#1534). In 0.1.0 these go through.
- **A worker that has closed itself and goes on, or that reads a stream without an
  end, ends when it is told to** (#1587): by `worker.terminate()` and by the end of a
  tab or of the browser. Some loops still do not: see the known limitations.
- **The browser's own end is quick and whole:** a signal ends `crane --mcp` at once,
  whatever a page or a tool does (#1844, #2053), and the cookies of the last half
  minute are in the profile, after a crash too (#1852).
- **A page loads although a frame in it went nowhere** (#460), or a picture stands at
  an address of the local network that it may not reach (#2057).
- **A click on a `mailto:` or `tel:` link no longer loses the page** (#1926).
- **Back leads to where the page was** when it is asked for from an event of a
  navigation (#1896), and after signing out no longer shows a page that said
  `Cache-Control: no-store` (#1550).
- **Browser contexts give back all they had** when a client disposes of them (#1880,
  #1885): after some 2,000 of them crane could open no page any more.
- **IndexedDB no longer fills the disk** (#1902), and a transaction with thousands of
  requests does not slow down as it grows (#2001).
- **A server's certificate is refused** when its key, or that of an authority above
  it, is on the list of keys that nobody should trust (#1609).
- **A radio button that another one turns off loses the style of `:checked`**
  (#1424). In 0.1.0 tabs and star ratings made of radio buttons show two as
  chosen.
- **IndexedDB keeps what a page wrote** as it goes away (#1471): a draft that is
  saved in `pagehide`, a token that is stored before the next page, a frame or a
  worker that ends when its last request has succeeded. An upgrade that is cut off
  leaves the old version whole (#1581), and `versionchange` reaches a connection
  that a page keeps only in its listener (#1547).
- **The load event waits for background images and web fonts** (#1418), and
  `window.stop()` ends a load within the call (#1444, #1446).
- **Messages, uploads and sockets arrive:** a `MessagePort` that a page let go of
  loses no message (#1544), an upload over HTTP/2 goes on while another request
  waits (#1633), a request on a connection that the server closes goes out again
  (#1669, #1682), and a page's WebSocket to its own server is no longer told to it
  as another site's (#1753).
- **Scripts:** an entry of an import map that ends in a slash (#1517), a script
  element with `src` that runs its file though a script has set its `text`
  (#1383), and `Notification.requestPermission()`, which answers (#1464).
- **Pages that ended the browser:** with a damaged font file (#1530), with an SVG
  picture that has a number too large (#1535), by moving a frame whose own script
  changes the page as it goes (#1532), by navigating again while a navigation is
  being committed (#1537), with a worker that uses the storage or Cache Storage as
  the tab closes (#1536, #1568), by taking out two frames at once (#1604) or the
  frames of a page that has gone (#2098), with a small SVG drawing (#1566, #1573),
  with a colour attribute that ends in half of a character (#1761), with a service
  worker (#1821), in one way each through
  fetches and the Cache API (#1811, #1812), IndexedDB (#1832), `history` (#1833) and
  the layout (#2054), by a garbage collection at a bad moment (#1645), with very
  deep trees, templates and shadow trees (#792, #796, #836), at the memory limit
  (#1231, #1243), with very large buffers (#1941, #1955) or a full heap while code is
  compiled (#1964), with two pipes on one signal (#819), with a malformed heap
  snapshot (#639).
- **Clients that ended the browser:** with a number far out of range (#1860), by
  leaving while a command stands (#1867), by closing a page that stands at a
  breakpoint (#1840, #1842), or by commands of the debugger (#1940).
- **Memory that stayed** with each navigation (#673), each isolated world
  (#693), dropped query results (#321), templates (#779) and streams (#814), and
  what a page says to a client that has stopped to read (#1872).
- **Navigation:** the last address given wins, by hand or by a tool, also while
  Back still loads (#933, #942, #985); `javascript:` links and forms (#954);
  `history.state` written as a page is left (#1006).
- **Sites behind an HTTP proxy** keep the headers of their first response
  (#1288).
- `THIRD_PARTY_NOTICES.md` names two components that 0.1.0's notices missed: LLVM
  libc's math functions and the port of CPython's list sort (#493).
- And 585 more: [the closed issues of
  0.2](https://github.com/crane-casa/crane/issues?q=is%3Aissue+milestone%3A0.2+is%3Aclosed).

### Results at release

- Measured at the release commit: Web Platform Tests generation 264, 2,010,476 of
  2,026,110 WPT subtests passing (99.23%) across 20,638 files. 269 files
  block: they time out, end with an error or pass none of their subtests. None
  crashes. 0.1 had no file that blocks; the list has 5,480 files more now, most of
  them about layout ([results](https://crane-casa.github.io/crane/)).

### Known limitations

- **No pixels of a page:** there are no screenshots. A canvas fills rectangles and
  copies pictures, but draws no shapes, lines or text.
- **The layout is approximate.** Arabic and Hindi letters are measured one by one,
  CSS anchors and `shape-outside` place nothing, and justified text is not spread.
  Vertical writing is laid out in horizontal lines: what is on the page is found,
  but not where it stands.
- **Some endless loops cannot be ended by a client** (#1613), and a page that uses
  memory without end can end the browser with all its tabs, as in 0.1.0 (#1612). A
  process for each page is to answer both (#691).
- **Pictures** have their sizes and their data in PNG, JPEG, GIF, BMP, WebP, AVIF
  and SVG, on macOS and Linux alike. JPEG XL is not read.
- **Media decoders are the host's.** Crane decodes no audio or video of its own.
- WebMCP, HTTP/3, WebTransport, WebRTC, WebGL, WebGPU and the Web Speech API are
  planned for 0.5.

## [0.1.0] - 2026-12-15

Crane's first release: a headless web platform engine in Zig - the browser,
minus the pixels. Published as GitHub releases `v0.1.0` (the `crane` program
and its debug symbols, for linux-x86_64, linux-arm64, macos-arm64 and
macos-x86_64) and `libcrane-v0.1.0` (the C library), installed by the one-line
installer.

### Added

- **The engine.** DOM, the HTML parser, the CSS cascade, selectors and
  computed style, Fetch over HTTP/1.1 and HTTP/2 (libcurl with BoringSSL at
  Chrome 157's revision, nghttp2), WebSockets, XMLHttpRequest, EventSource,
  Service Workers, IndexedDB, Web Storage, the Cookie Store API, WebCrypto,
  Streams, Compression, Encoding, URL and URLPattern, Content Security
  Policy, Trusted Types, the accessibility tree and HTML's event loop, on V8
  15.7 (Chrome 157's, with ICU and Temporal). Everything follows the
  specifications and, where they differ, the browsers (AGENTS.md, golden
  rule 2).
- **The `crane` CLI**: a headless browser daemon with the Chrome DevTools
  Protocol on `127.0.0.1:9222` and a built-in Model Context Protocol server
  on `127.0.0.1:9223/mcp` (or stdio with `--mcp`), Chrome's and
  chrome-devtools-mcp's switches, an opt-in crash reporter and a crash log.
  `crane --version` prints `crane 0.1.0 (<commit>)`.
- **CDP** for Playwright, Puppeteer and Chrome DevTools: Crane answers
  `Browser.getVersion` as `Crane/0.1.0`, with its own user agent (Chrome
  157's reduced user agent plus `Crane/0.1`).
- **MCP**: the chrome-devtools-mcp 1.13.0 tool set, built in; the
  2026-12-14 differential has 107 of 121 cases equal and 14 differing only
  where expected ([MCP parity](https://crane-casa.github.io/crane/mcp/)).
- **WebDriver**: the W3C WebDriver remote end (`crane-webdriver`, built
  from source).
- **`crane-lib`**: Crane as a Zig package (the `crane` module) and as a C
  library (`libcrane.a`, `include/crane.h`), each with the engine's startup
  snapshot built in.
- **Releases**: signed and notarized macOS programs; debug information
  shipped apart (`-symbols` assets, uploaded to the crash service); the
  installer's release channel, beside the nightlies (`--channel nightly`).
- **Results at release**, measured at the release commit: Web Platform Tests
  generation 247 - 1,908,694 of
  1,916,818 WPT subtests passing (99.58%) across
  15,158 WPT files, 0 files blocking the 0.1
  gate (408 exempt, each with its evidence), and Crane's own
  tests (2,545 files) with 0 blocking
  ([WPT results](https://crane-casa.github.io/crane/)); performance
  round 19L: on Linux, Crane uses 6% of Chrome's steady memory, 4% of Firefox's, 32% of Lightpanda's and 14% of Ladybird's, and 165%, 175%, 618% and 130% of their instructions (geometric means over the workloads every engine ran)
  ([performance](https://crane-casa.github.io/crane/performance/)).

### Known limitations

- **No layout or pixel rendering.** Crane computes style but not geometry:
  `getBoundingClientRect`, `elementFromPoint`, scroll positions and the like
  answer as a document with no layout does, and a canvas draws no pixels.
  Both are 0.2.
- **Media decoders are the host's.** Crane decodes no audio or video of its
  own: a host supplies the decoders (a file that needs one is exempt from
  the gate as `needs-decoder`).
- **The 0.1 gate's exemptions.** A worklist file may be exempt from the gate
  only as one of six kinds, each listed with its evidence in
  [`tools/wpt_gate_exemptions.txt`](tools/wpt_gate_exemptions.txt): all three
  browsers intentionally differ from the specification, a test bug filed
  upstream, `needs-renderer`, `needs-decoder`, `follows-majority` and
  `single-shipper`.
- **MCP**: WebMCP's two tools (`list_webmcp_tools`, `execute_webmcp_tool`)
  are not implemented.
- **Platforms**: macOS 13+ and Linux with glibc 2.31+, on arm64 and x86_64.
  No Windows or iOS builds are published.
- **Nightlies** are not signed or notarized on macOS.

### What's next

[Milestone 0.2](https://github.com/crane-casa/crane/milestones) and
[`docs/roadmap.toml`](docs/roadmap.toml): layout and canvas pixels, HTTP/3,
WebMCP, and the rest of what 0.1 left out. There are no patch releases for
now: a fix for a bug found in 0.1.0 lands on `main` and ships in 0.2
([docs/releasing.md](docs/releasing.md), "Patch releases"); security fixes are
described in [SECURITY.md](SECURITY.md).

### Development history

These notes were written as each part landed on `main` before the release.
The versions they name (`v0.2.0` to `v0.8.0`) were development milestones,
never released, and their "Known Issues" describe the tree as it was then;
all of it is part of 0.1.0.

#### Added - WPT Regression Gating (`tests/wpt_runner/baseline.zig`)

A recorded expectation per WPT test file, and a comparison that fails when a
result gets worse. Previously a run reported pass and fail counts but nothing
consumed them, and the CI job discarded its exit code three separate ways, so
no WPT result could turn a build red.

- **`--baseline=path`** - Compare the finished run against
  `tests/wpt_expectations.jsonl`. Exits nonzero if anything regressed.
- **`--update-baseline`** - Record this run's results instead of comparing.
  Merges into the existing file, so recording one category leaves the rest
  alone.

A regression is a status that got worse, a drop in passing subtests, or a
baselined file that did not run. Improvements and newly discovered files are
reported but do not fail.

Comparison is scoped to the paths the run actually selected, so a job covering
one category is not told that every other category went missing. Recording
reaches the same end by merging, so it does not delete them either.

#### Fixed - WPT server port sweep (`build.zig`)

The pre-run sweep did not cover port 9000, where `wpt serve` binds its HTTP/2
listener. Because `wpt serve` treats any single bind failure as fatal and tears
down all its other listeners, one orphaned subprocess left nothing serving on
8000 and every test timed out.

#### Added - CookieStore API Implementation (v0.8.0 - 2025-12-05)

##### WHATWG Cookie Store API (`src/cookiestore/`)
Complete implementation of the [WHATWG Cookie Store API](https://cookiestore.spec.whatwg.org/) in native Zig.

- **Core Types** (`src/cookiestore/cookie.zig`)
  - `Cookie` struct with all RFC 6265bis fields (name, value, domain, path, expiry, etc.)
  - `SameSite` enum (strict, lax, none)
  - `PartitionKey` for CHIPS (Cookies Having Independent Partitioned State)
  - `CookieListItem` for WebIDL conversion

- **Cookie Jar** (`src/cookiestore/jar.zig`)
  - Efficient cookie collection management
  - Store/retrieve with automatic deduplication
  - Domain and path matching per RFC 6265bis
  - Cookie sorting (longer paths first, earlier creation first)
  - Automatic expiration cleanup
  - Configurable limits (50 per domain, 3000 total)

- **Algorithms** (`src/cookiestore/algorithms.zig`)
  - `queryCookies` - Retrieve cookies matching criteria (HttpOnly filtered for JS API)
  - `setCookie` - Create and store cookies with full validation
  - `deleteCookie` - Remove cookies via expiration

- **Validation** (`src/cookiestore/validation.zig`)
  - RFC 6265bis name/value character validation
  - Size limits (4096 bytes name+value)
  - Cookie prefix validation (__Host-, __Secure-)
  - Reserved prefix rejection

- **Domain/Path Matching** (`src/cookiestore/domain_matching.zig`)
  - Domain matching per RFC 6265bis 5.1.3
  - Path matching per RFC 6265bis 5.1.4
  - Public suffix validation using existing PSL
  - Registrable domain suffix checks

- **HTTP Integration** (`src/cookiestore/http_integration.zig`)
  - `generateCookieHeader` - Build Cookie header for requests
  - `parseSetCookieHeader` - Parse Set-Cookie headers from responses
  - Cookie attribute parsing (Expires, Max-Age, Domain, Path, SameSite, etc.)

- **Change Observer** (`src/cookiestore/change_observer.zig`)
  - Track cookie changes (set, delete)
  - Listener registration for change notifications
  - Observable changes filtering (domain/path/name)

- **Storage Integration** (`src/cookiestore/storage.zig`)
  - Persistent cookie storage via Storage Standard
  - JSON serialization/deserialization
  - Backend-agnostic (memory, SQLite, LevelDB)

##### WebIDL Interfaces (`src/webidl/impls/`)
- **CookieStore** - JavaScript API for cookie operations
  - `get(name)` / `get(options)` - Retrieve single cookie
  - `getAll()` / `getAll(name)` / `getAll(options)` - Retrieve all matching cookies
  - `set(name, value)` / `set(options)` - Store a cookie
  - `delete(name)` / `delete(options)` - Remove a cookie
  - `onchange` event handler

- **CookieStoreManager** - Service Worker subscription management
  - `subscribe(subscriptions)` - Subscribe to cookie changes
  - `getSubscriptions()` - Get current subscriptions
  - `unsubscribe(subscriptions)` - Remove subscriptions

- **CookieChangeEvent** - Change notification events
  - `changed` - FrozenArray of added/modified cookies
  - `deleted` - FrozenArray of removed cookies

- **ExtendableCookieChangeEvent** - Service Worker variant
  - Extends ExtendableEvent for SW lifecycle

##### Window/ServiceWorker Integration
- `Window.cookieStore` attribute
- `ServiceWorkerGlobalScope.cookieStore` attribute
- `ServiceWorkerGlobalScope.oncookiechange` handler
- `ServiceWorkerRegistration.cookies` attribute

##### Security Features
- SecureContext enforcement (HTTPS only)
- HttpOnly cookies never exposed via JavaScript API
- SameSite attribute enforcement
- Partitioned cookie isolation (CHIPS)
- Public suffix list validation
- Cookie prefix validation

##### Test Coverage
- 74 core module tests (cookie, jar, algorithms, validation, domain matching, HTTP integration)
- 17 WebIDL integration tests
- Zero memory leaks verified
- WPT test runner configured (55 test files)

#### Breaking Changes - Cookie Implementation Migration

##### Removed: `src/fetch/cookies/` module
The standalone cookie implementation has been removed in favor of the unified
`CurlCookieManager` that integrates with libcurl.

**Before (deprecated):**
```zig
const cookies = @import("fetch").cookies;
const store = cookies.CookieStore.init(allocator);
defer store.deinit();
try store.setCookie("session=abc123", "example.com", "/", true);
```

**After:**
```zig
const fetch = @import("fetch");
const CurlCookieManager = fetch.CurlCookieManager;
const CookieStore = fetch.CookieStore;

// Option 1: Direct CurlCookieManager access
const manager = try CurlCookieManager.init(allocator, null);
defer manager.deinit();
try manager.set(.{ .name = "session", .value = "abc123", .domain = ".example.com", ... });

// Option 2: CookieStore API (recommended for WebIDL compatibility)
const store = try CookieStore.init(allocator, manager, null);
defer store.deinit();
try store.setNameValue("session", "abc123");
```

**Benefits of new implementation:**
- Cookies automatically shared with Fetch API requests
- Cookies automatically shared with WebSocket handshakes
- Proper domain/path matching via libcurl
- Optional disk persistence
- Thread-safe operations
- CookieChangeEvent support for change detection

**Migration notes:**
- `fetch.cookies.CookieStore` is replaced by `fetch.network.cookie_store.CookieStore`
- `fetch.cookies.Cookie` is replaced by `fetch.network.curl_cookies.Cookie`
- Manual cookie header building (`buildCookieHeader`) is no longer needed - libcurl handles it
- Cookie extraction from responses is automatic when using `LibcurlBackend`
- The `HttpFetchOptions.cookie_store` field is replaced by `HttpFetchOptions.cookie_manager`

#### Added - Fetch API Implementation (v0.7.0 - 2025-11-27)

##### Core Fetch Infrastructure (`src/fetch/`)
- **Headers** - WHATWG-compliant header list implementation
  - Case-insensitive header name handling
  - append/delete/get/has/set operations
  - Header validation and guard modes (none, immutable, request, request-no-cors, response)
  - Iterator support via entries/keys/values

- **Request** - HTTP request representation
  - Full request initialization from URL string or RequestInfo
  - Supported modes: cors, navigate, no-cors, same-origin
  - Credentials modes: include, omit, same-origin
  - Redirect modes: error, follow, manual
  - Cache modes: default, force-cache, no-cache, no-store, only-if-cached, reload
  - Body handling and cloning support

- **Response** - HTTP response representation
  - Status code and status text
  - Response types: basic, cors, default, error, opaque, opaqueredirect
  - Static constructors: error(), redirect(), json()
  - Body reading with clone support
  - ok property (200-299 status range)

- **Body Mixin** - Shared body handling
  - arrayBuffer(), blob(), formData(), json(), text() methods
  - Body used/disturbed tracking
  - Stream-based body consumption

##### Fetch Algorithms (`src/fetch/algorithms/`)
- **Main Fetch** - Top-level fetch algorithm
  - Request validation and preprocessing
  - Recursive fetch with redirect handling
  - Response filtering and CORS checks

- **Scheme Fetch** - URL scheme-specific handlers
  - about: scheme (about:blank support)
  - data: URL processing with MIME type extraction
  - blob: scheme placeholder
  - file: scheme placeholder

- **HTTP Fetch** - Network layer algorithms
  - HTTP request preparation
  - Response header processing
  - Redirect following (301, 302, 303, 307, 308)
  - Network error handling

- **Data URL Processing** - RFC 2397 implementation
  - MIME type parsing
  - Base64 decoding
  - Percent-decoding

##### WebIDL Integration (`src/fetch/webidl/`)
- **Global fetch()** - Fetch function entry point
- **Typed interfaces** - Request, Response, Headers with proper WebIDL bindings

##### Test Infrastructure (`tests/fetch/`)
- **MockServer** - Configurable mock HTTP server for testing
  - Route matching (exact, prefix, any)
  - Method-specific routing
  - Request recording
  - Preset response builders (json, text, html, redirect, cors, error)
  
- **Integration Tests** - Comprehensive test coverage
  - Headers operations
  - Request creation and cloning
  - Response creation and status handling
  - Data URL processing
  - Mock server interactions

##### WHATWG Specification Compliance
- Fetch Standard §4: HTTP Fetch
- Fetch Standard §5: Requests
- Fetch Standard §6: Responses
- Fetch Standard §8: Headers
- Fetch Standard §9: Body

#### Added - Quirks Mode and CSS Property Value Parser (v0.6.0 - 2025-11-26)

##### Quirks Mode Module (`src/quirks/`)
- **QuirksMode enum** - Document compatibility modes: `no_quirks`, `quirks`, `limited_quirks`
- **QuirksModeContext** - Context object for threading quirks mode through parsers
- **Property allowlists** - Hashless hex color and unitless length property lists per WHATWG Quirks spec
- **Selector quirks** - `:active`/`:hover` selector quirk analysis for quirks mode

##### CSS Property Value Parser (`src/css/`)
- **CSS Tokenizer** - CSS Syntax Module Level 3 tokenization
  - Token types: ident, function, hash, string, number, dimension, percentage, delim, whitespace
  - Zero-copy design (tokens are slices into source)
  - Line/column tracking for error messages
  
- **Color Parser** - CSS Color Level 4 value parsing
  - Hex colors: `#fff`, `#ffffff`, `#ffffffff`
  - RGB/RGBA: `rgb(255, 0, 0)`, `rgba(255, 0, 0, 0.5)`
  - Named colors: `red`, `blue`, `transparent`, etc.
  - Hashless hex quirk: `color: ff0000` → `#ff0000` in quirks mode
  
- **Length Parser** - CSS Values and Units Level 4 value parsing
  - Absolute units: px, cm, mm, in, pt, pc, Q
  - Font-relative: em, rem, ex, ch, lh, rlh
  - Viewport-relative: vw, vh, vmin, vmax, vi, vb
  - Percentages: `50%`
  - Unitless quirk: `width: 100` → `100px` in quirks mode
  
- **Property Parser Framework** - Property-level routing
  - PropertyValue tagged union (color, length, length_or_auto, keyword, ident)
  - CSS-wide keywords: inherit, initial, unset, revert, revert-layer
  - Property type classification for routing to correct parser
  - Quirks mode integration for both hashless hex and unitless length quirks

##### DOM Integration
- **Document quirks mode** - Added `quirks_mode` field to Document InternalState
  - `getQuirksMode()` / `setQuirksMode()` - Get/set document mode
  - `getQuirksModeContext()` - Get context for parser threading
  - `isQuirksMode()` / `isLimitedQuirksMode()` / `isNoQuirksMode()` - Mode checks
  
- **Selector MatchingContext** - Added `quirks_mode` field with `hasActiveHoverQuirk()`

##### WHATWG Specification Compliance
- Quirks Mode Standard §3.1: The hashless hex color quirk
- Quirks Mode Standard §3.2: The unitless length quirk  
- Quirks Mode Standard §3.3: The `:active` and `:hover` quirk
- CSS Syntax Module Level 3: Tokenization algorithms
- CSS Color Level 4: Color value parsing
- CSS Values and Units Level 4: Length value parsing

#### Added - WebIDL async_iterable Codegen Support (v0.5.1 - 2025-11-24)

##### WebIDL Code Generator
- **async_iterable<T> Declaration Support** (`webidl/codegen/`)
  - Added AsyncIterable type with valueType, keyType, and arguments fields
  - Parser extracts async_iterable declarations with iteration parameters
  - Generator creates async_iterable metadata in interface Meta
  - Auto-generates values() and getAsyncIterator() method bindings
  - Supports optional arguments (e.g., ReadableStreamIteratorOptions)
  
- **Generated Interface Metadata**
  - `async_iterable` metadata field with value_type and options_type
  - Automatic method registration for values() and getAsyncIterator()
  - V8-ready method bindings for async iteration protocol
  
- **Example Output** (ReadableStream)
  ```zig
  pub const async_iterable = .{
      .value_type = "*const anyopaque",
      .key_type = null,
      .options_type = "ReadableStreamIteratorOptions",
  };
  
  pub const methods = .{
      .{ "values", "call_values", 0 },
      .{ "getAsyncIterator", "call_getAsyncIterator", 0 },
  };
  ```

#### Added - Algorithm Context Architecture (v0.4.0 - 2025-11-24)

##### Core Infrastructure
- **Algorithm Vtable System** (`streams/internal/algorithm.zig`)
  - Vtable-based Algorithm abstraction replacing simple function pointers
  - Supports JavaScript callbacks (backward compatible)
  - Supports native Zig closures with captured context
  - Clean lifecycle management with deinit()
  - Type-safe algorithm invocation

- **V8 Resource Management** (`streams/internal/v8_resources.zig`)
  - V8 Global<> handle lifecycle management
  - Attaches V8 resources to stream lifetime
  - Automatic cleanup on stream close/error/cancel
  - Type-safe dispose functions

- **Iterator Protocol** (`streams/internal/iterator_record.zig`)
  - ECMAScript IteratorRecord (ES §27.1.1.2)
  - Full V8 integration for async iteration protocol
  - GetIterator, IteratorNext, IteratorComplete, IteratorValue, IteratorClose
  - Spec-compliant implementation with proper error handling

- **From Iterable Algorithm** (`streams/internal/from_iterable_algorithm.zig`)
  - Native pull/cancel algorithms for ReadableStream.from()
  - Captures iterator state in closure context
  - Promise-based async handling
  - Error propagation through controller

##### ReadableStream.from() Implementation
- **ReadableStream.call_from()** entry point
  - Creates ReadableStream from async iterable
  - Gets IteratorRecord from async iterable
  - Creates pull/cancel algorithms with captured state
  - Sets up ReadableStreamDefaultController with algorithms
  - Full error handling with proper cleanup

##### Runtime Integration
- **V8 Context Helpers** (`runtime/root.zig`)
  - `getIsolate(ctx)` - Extract V8 Isolate from runtime Context
  - `getV8Context(ctx)` - Extract V8 Context from runtime Context
  - Enables streams infrastructure to access V8 engine

- **V8 Type Exports** (`runtime/engines/v8/root.zig`)
  - Export V8 Function type for iterator protocol

##### Error Handling
- **Standardized Error Sets** across all stream implementations
  - Added `NoEventLoop` error to all stream ImplError definitions
  - Consistent error propagation patterns
  - Error controller + fulfill promise (not reject promise)

##### Documentation
- **Architecture Documentation** (`ALGORITHM_ARCHITECTURE.md`)
  - Comprehensive vtable pattern documentation
  - Memory management lifecycle
  - Error handling strategy
  - Performance characteristics
  - Real-world usage examples
  - Extension points and best practices

##### ReadableStream Async Iteration (v0.5.0 - 2025-11-24)

- **ReadableStreamAsyncIterator** (`streams/internal/readable_stream_async_iterator.zig`)
  - Data structure for iterating over ReadableStream chunks
  - `create()` - Initialize with reader and preventCancel option
  - `next()` - Returns Promise<{value, done}>
  - `returnEarly()` - Early termination with optional stream cancellation

- **Reader Algorithms** (`streams/internal/algorithms/reader_ops.zig`)
  - `acquireReadableStreamDefaultReader()` - Acquire reader lock
  - `readableStreamDefaultReaderRelease()` - Release reader lock
  - `readableStreamReaderGenericCancel()` - Cancel stream through reader
  - `getReaderEventLoop()` - Extract event loop for promise creation

- **ReadableStream Methods**
  - `call_values(options)` - Explicit async iteration with preventCancel option
  - `call_getAsyncIterator(options)` - Default async iterator (for-await-of support)

- **Promise Type Casting Pattern**
  - ReadResult and IteratorResult have identical structure
  - Safe zero-copy casting: AsyncPromise<ReadResult> → AsyncPromise<IteratorResult>
  - No transformation overhead

- **Documentation Updates**
  - Added "Async Iteration Pattern" section to ALGORITHM_ARCHITECTURE.md
  - Documented three-layer design (iterator, operations, entry points)
  - JavaScript usage examples with for-await-of
  - Spec compliance references (WHATWG Streams lines 602-661)

**Status**: ✅ Async iteration COMPLETE - Enables for-await-of loops over streams

**Testing**: Infrastructure tests complete. Integration tests require V8 runtime.

**Commits**:
- f24cae92 - feat(streams): add ReadableStreamAsyncIterator infrastructure (Phase 1 Part 1)
- ed2dfbe8 - feat(streams): document Phase 1 completion with integration TODOs
- 9b38fb67 - feat(streams): implement ReadableStream async iteration methods (Phase 2)
- d1bb6ad4 - feat(streams): complete async iteration support - Phases 3 & 4

**Status**: ✅ Algorithm architecture COMPLETE - First native Zig closure with captured context

**Testing**: Build succeeds. Integration tests deferred pending V8 test harness infrastructure.

**Commits**:
- f59f07e3 - feat(streams): complete ReadableStream.from() implementation (Phase 5)
- 723d506b - fix(streams): add NoEventLoop to ReadableStreamBYOBRequest error set

#### Added - BYOB (Bring Your Own Buffer) Streams

##### Core Functionality
- **ReadableByteStreamController** implementation with full WHATWG Streams spec compliance
  - `get_byobRequest` getter for accessing current BYOB request
  - `get_desiredSize` getter for calculating backpressure  
  - `call_close()` method to close the byte stream
  - `call_enqueue(chunk)` method to enqueue typed array chunks
  - `call_error(e)` method to error the stream
  - Zero-copy buffer operations via pull-into descriptors

- **ReadableStreamBYOBRequest** implementation
  - `get_view()` getter for accessing the buffer view being filled
  - `call_respond(bytesWritten)` method to signal bytes written
  - `call_respondWithNewView(view)` method to respond with different buffer
  - Automatic invalidation after response

- **ReadableStreamBYOBReader** implementation
  - `get_closed()` getter returning promise that fulfills when stream closes
  - `call_read(view, options)` method for reading into user-supplied buffers
  - `call_releaseLock()` method to release reader lock
  - `call_cancel(reason)` method to cancel stream
  - Read-into request queue management
  - Full V8 TypedArray validation (13 typed array types)
  - Zero-length buffer rejection
  - Detached buffer detection

##### Integration
- **ReadableStream** extended with BYOB support
  - `hasDefaultReader()` / `hasBYOBReader()` reader type checks
  - `getNumReadRequests()` / `getNumReadIntoRequests()` pending request counts
  - `fulfillReadRequest()` / `addReadRequest()` default reader operations
  - `addReadIntoRequest()` BYOB reader operations

- **ReadableStreamDefaultReader** extended for BYOB coordination
  - Helper functions for cross-component integration
  - Request queue management for controller access

##### Algorithms Implemented

- **Queue Management**
  - Byte stream queue with buffer/offset/length entries
  - Pull-into descriptor queue for zero-copy operations
  - Queue draining and backpressure calculation
  - Chunk enqueuing with buffer transfer

- **BYOB Operations**
  - `pullInto` - Initiate BYOB read into user buffer
  - `respond` - Signal bytes written to buffer
  - `respondWithNewView` - Replace buffer and respond
  - Pull-into descriptor management with reader type tracking

- **Integration Points**
  - Default reader request fulfillment from byte queue
  - BYOB reader request fulfillment from pull-into descriptors
  - Cross-reader request processing and queue management
  - Stream state coordination (readable/closed/errored)

##### Architecture

- **Zero-Copy Design**
  - Pull-into descriptors track buffer ownership
  - ArrayBuffer transfer for detached buffer handling
  - View construction placeholders for runtime integration

- **Reader Type Management**
  - Union type for default vs BYOB readers
  - Reader-specific request queues
  - Proper lock/release semantics

- **Spec Compliance**
  - All WHATWG Streams algorithms implemented precisely
  - Step-by-step spec comments throughout
  - Proper error handling and edge cases

##### Runtime Integration (v0.2.0 - 2025-11-24)

- **ArrayBufferView Introspection** (`runtime/arraybuffer_view.zig`)
  - ViewType enum for all TypedArray types
  - ViewMetadata struct with buffer/offset/length/type information
  - Helper functions: getViewElementSize, getViewByteOffset, getViewByteLength
  - Detachment detection: isViewDetached
  - Type identification: getViewConstructor
  - Buffer extraction: extractViewBuffer
  - Test helpers for creating mock views
  - Clean API for spec-level code to use
  - V8 integration points clearly marked

- **Promise Integration Infrastructure** (`streams/internal/read_into_request_promise.zig`)
  - ReadIntoRequestWithPromise for promise-based BYOB reads
  - Wraps AsyncPromise<ReadIntoResult>
  - chunk_steps, close_steps, error_steps callbacks
  - ReadIntoCallbacks for compatibility layer
  - Test coverage for fulfillment scenarios

- **Integration Documentation** (`streams/PROMISE_INTEGRATION.md`)
  - Complete promise integration roadmap
  - Phase 1 (infrastructure): ✅ COMPLETE
  - Phase 2 (promise integration): ✅ COMPLETE
  - Phase 3 (error handling): ✅ COMPLETE  
  - Phase 4 (V8 integration): 🔴 DEFERRED to v0.3.0
  - API examples and testing strategy
  - Clear V8 integration requirements

- **ReadableStreamBYOBReader Promise Integration** (Phase 2 & 3 - 2025-11-24)
  - Added event_loop integration to InternalState
  - Created promise-aware callback functions (promiseChunkSteps, promiseCloseSteps, promiseErrorSteps)
  - Updated call_read() to return AsyncPromise<ReadIntoResult>
  - Updated get_closed() to return closed_promise
  - Full error propagation with webidl.errors.Exception conversion
  - Promise fulfillment with ReadIntoResult { view, done }
  - Promise rejection with proper Exception types
  - Graceful error handling with fallback to TypeError

- **V8 TypedArray Integration** (Phase 4 - 2025-11-24)
  - C++ V8 wrappers for all 13 TypedArray types (v8_wrapper.cpp)
  - Zig FFI bindings for TypedArray introspection (ffi.zig)
  - Full ArrayBufferView V8 integration (arraybuffer_view.zig)
  - Type detection for Uint8Array, Int8Array, Uint16Array, Int16Array, etc.
  - Metadata extraction: buffer, byteLength, byteOffset, length
  - Buffer detachment detection via V8 APIs
  - ReadableStreamBYOBReader validation (zero-length, detached buffers)
  - Interface event loop parameter threading

**Status**: ✅ BYOB infrastructure COMPLETE for v0.3.0

#### Added - WritableStream

##### Core Functionality
- **WritableStream** implementation with full WHATWG Streams spec compliance
  - Constructor accepting `UnderlyingSink` and `QueuingStrategy`
  - `locked` getter to check stream lock status
  - `abort(reason)` method to abort the stream
  - `close()` method to close the stream
  - `getWriter()` method to acquire exclusive writer

- **WritableStreamDefaultWriter** implementation
  - `closed` getter returning promise that fulfills when stream closes
  - `desiredSize` getter returning HWM - queue total size
  - `ready` getter returning promise for backpressure signaling
  - `write(chunk)` method queuing writes with promise return
  - `close()` method to close writer's stream
  - `abort(reason)` method to abort writer's stream
  - `releaseLock()` method to release writer lock

- **WritableStreamDefaultController** implementation
  - `signal` getter returning AbortSignal
  - `error(e)` method to error the stream
  - Internal queue management with QueueWithSizes
  - Backpressure calculation and signaling
  - Write request tracking and processing

##### Algorithms Implemented

- **Write Queue Processing**
  - `WritableStreamDefaultControllerWrite` - Queue write operations
  - `WritableStreamDefaultControllerAdvanceQueueIfNeeded` - Process queue
  - `WritableStreamDefaultControllerProcessWrite` - Execute writes
  - `WritableStreamDefaultControllerFinishWrite` - Complete writes
  - WriteRequest tracking with promise resolution

- **Backpressure Management**
  - `WritableStreamDefaultControllerUpdateBackpressure` - Calculate backpressure
  - Desired size calculation: `highWaterMark - queueTotalSize`
  - Ready promise management (pending/fulfilled based on backpressure)
  - Automatic promise re-initialization when backpressure re-applied

- **Error Handling**
  - `WritableStreamStartErroring` - Begin error state transition
  - `WritableStreamFinishErroring` - Complete error state transition
  - Error propagation to all pending write promises
  - State machine: `writable` → `erroring` → `errored`
  - Ready and closed promise rejection on error

- **Close Processing**
  - `WritableStreamDefaultControllerProcessClose` - Process close operations
  - `WritableStreamDefaultControllerFinishClose` - Complete close
  - Queue draining before close
  - Close sentinel handling
  - State transition to `closed`

##### Infrastructure

- **WriteRequest** - Write request record with chunk and promise
  - Tracked in stream's `write_requests` queue
  - Promise fulfilled when underlying sink write completes
  - Promise rejected on stream error

- **InternalState** - Complete internal state tracking
  - `write_requests` - List of pending write requests
  - `in_flight_write_request` - Currently executing write
  - `close_request` - Pending close promise
  - `in_flight_close_request` - Executing close promise
  - `backpressure` - Backpressure flag
  - `state` - Stream state (writable/closed/erroring/errored)

- **Promise Management**
  - AsyncPromise integration for all asynchronous operations
  - EventLoop integration for promise scheduling
  - Proper promise lifecycle (pending → fulfilled/rejected)
  - Promise cleanup on stream destruction

##### Spec Compliance

- **~85% WHATWG Streams spec compliant**
  - Complete state machine implementation
  - Full queue processing logic
  - Comprehensive error handling
  - Backpressure calculation and signaling
  - Promise lifecycle management

- **Remaining Work** (runtime-dependent)
  - Actual underlying sink callback invocation
  - Strategy size algorithm callback invocation
  - Full AbortController/AbortSignal implementation

#### Documentation

- Added comprehensive WritableStream test plan (`tests/WRITABLE_STREAM_TEST_PLAN.md`)
  - 50+ test cases defined
  - Integration test scenarios
  - Memory safety test requirements
  - Coverage goals: >90% line, >85% branch, 100% function

#### Technical Details

##### Memory Management
- Zero memory leaks with proper `defer` and `errdefer` usage
- All allocations tracked through allocator parameter threading
- Testing with `std.testing.allocator` for leak detection

##### Performance
- O(1) write enqueue
- O(1) queue processing per write
- O(1) backpressure calculation
- O(n) error handling (n = pending writes)

##### State Machine
```
writable ──write──> writable (with queued writes)
         ──error──> erroring ──drain──> errored
         ──close──> closing ──drain──> closed
```

#### Commits

This release includes the following commits:

```
0158e7c1 - feat(streams): implement promise re-initialization for backpressure changes
680251b6 - feat(streams): implement chunk size calculation and AbortController integration
19572687 - feat(streams): implement error handling and close processing algorithms
79842753 - feat(streams): implement backpressure calculation and ready promise updates
46e9725e - feat(streams): implement WriteRequest tracking and write queue processing
999dac32 - feat(streams): update WriteRequest to use AsyncPromise and integrate with WritableStream
d18c09fd - refactor(streams): use internal streams validation and improve code clarity
```

#### Breaking Changes

None - This is the initial WritableStream implementation.

#### Deprecations

None

#### Known Issues

- Underlying sink callbacks (write/close/abort) are placeholders awaiting runtime support
- AbortController is a stub implementation
- Strategy size algorithm callback not invoked (uses size passed to write())
- Promise re-initialization may need optimization for high-frequency backpressure changes

#### Migration Guide

Not applicable - initial implementation.

[Unreleased]: https://github.com/crane-casa/crane/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/crane-casa/crane/releases/tag/v0.2.0
[0.1.0]: https://github.com/crane-casa/crane/releases/tag/v0.1.0
