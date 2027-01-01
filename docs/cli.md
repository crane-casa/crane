# The `crane` CLI

```bash
crane                         # about:blank; CDP on 127.0.0.1:9222, MCP on 127.0.0.1:9223
crane https://example.com     # and open a page
crane --help                  # every switch
```

A nightly is the same program under the name `crane-nightly`.

## What it prints

On start it prints the CDP WebSocket URL, the MCP endpoint and its bearer token (and the TLS certificate's SHA-256 fingerprint when TLS is on), then the page's activity on stderr:

- each navigation as it starts and as its document commits (`Navigating to <url>`, `Navigated to <url> (200)`, `(same-document)` for a fragment);
- what the page prints (`[console.log] ...`);
- the exceptions and promise rejections nothing handled (`[exception] Uncaught ...`, `[rejection] Uncaught (in promise) ...`, with the script's URL and line);
- each marked with where it came from when that is not the one tab's own document (`[tab 2]`, `[frame <url>]`, `[worker <url>]`).

Ctrl-C (SIGINT), SIGTERM and SIGHUP stop it, `crane --mcp` too, and what its pages kept is in the profile then: exit status 0. No page holds that end up: a script that never returns is stopped, and a tool's call that waits for one is over with an error. The same signal once more ends it at once, and so does an end that takes longer than 30 seconds, which says so. The exit status is the signal's then, and what the pages kept last may be lost.

## Switches

`crane --help` lists every switch:

- **Chrome's:** `--remote-debugging-port`, `--remote-debugging-pipe`, `--user-data-dir`, `--proxy-server`, `--headless`, `--no-startup-window`, `--disable-back-forward-cache`, `--process-per-tab`, `--enable-automation`, ...
- **chrome-devtools-mcp's:** `--slim`, `--categoryNetworkMocks`, `--memoryDebugging`, `--workspace`, `--isolated`, `--viewport`, ...
- **Crane's:** `--mcp`, `--mcp-port`, `--mcp-host`, `--mcp-tls`, `--mcp-token-file`, `--user-agent`, `--ca-bundle`, `--download-path`, `--max-downloads`, `--max-download-bytes`, `--global-privacy-control`, `--enable-test-utils`, `--check-leaks`.

`--user-data-dir=<directory>` keeps what pages store - cookies, `localStorage`, databases, caches - for the next start on the same directory. One Crane at a time has it open; a second one says so and ends. A newer Crane and an older one can use a directory by turns, as after `--rollback`, as long as both keep it in the same form. The directory's file `CRANE_VERSION` says the form, on its first line, and which Crane used it last. **A Crane that does not know the form does not start on that directory and changes nothing in it:** it would take the newer one's cookies for damaged ones. It says which Crane it was. Give the older one a directory of its own.

`--disable-back-forward-cache` keeps no page in the back/forward cache, in every Browser crane makes (each CDP or MCP browser context's too): a page left is destroyed, and going back loads it again, its `notRestoredReasons` saying `masked`, as in Chrome. Without it a Browser keeps up to 8 pages its tabs left, for 600 s, and gives them back under memory pressure (all at the OS's critical level, all but 3 at its warning). A crawler or an agent that never goes back can turn it off to save that memory; Playwright launches Chrome with it.

`--process-per-tab` runs every tab in a process of its own, with the popups that can reach it. What ends that process - a fault of Crane's, the system's memory killer, `kill -9` - ends that tab and no other: its client hears `Inspector.targetCrashed`, `Page.reload` brings it back, what the tab was downloading is saved to its end, and the other tabs and every connection go on. The switch is Chrome's, and off by default while it is being built ([the design](research/a-process-for-each-page.md)): the tabs of a browser context share what they share without it - cookies, storage, permissions, shared workers, service workers, channels between pages. The browser checks each word of a tab's process before it uses it, hears it for that tab alone, and ends a process that says anything else. What is still missing holds back a page that takes over its process: without a sandbox that process may do whatever the program's user may, and the browser takes its word for the site that it speaks for, so it can ask for what any site has stored in its browser context. A signal that asks for an end (Ctrl-C, `SIGTERM`, `SIGHUP`) is the browser's to answer, whichever processes it is sent to: a tab's leaves it alone.

`--viewport=1280x800` is the size of the browser's window in CSS pixels, 1024 by 768 without it. The first tab has it, each tab that a client makes, each page of a dump and each window that a page opens without a size of its own. A client changes it for the tabs that it makes next in a browser context by resizing one there (DevTools' `Browser.setWindowBounds` and `Browser.setContentsSize`, the MCP tool `resize_page`), or asks for a size with the tab: `Target.createTarget` with `width` and `height`. The window has no frame: its page is as large as it is.

`--enable-automation` tells every page that a program runs the browser: `navigator.webdriver` is true, where it is false by default. Puppeteer passes it to a browser that it launches. Playwright does not: it starts the browser with `--remote-debugging-pipe`, which leaves it false here, as a port does (Chrome says true for a pipe). A DevTools or MCP client does not turn it on by itself, and a WebDriver session turns it on while it lasts.

`--global-privacy-control` asks every page not to sell or share your data ([Global Privacy Control](https://w3c.github.io/gpc/)): each request says `Sec-GPC: 1`, and `navigator.globalPrivacyControl` is true, in frames and workers too. Without it nobody is asked, and the member says false. A client sets it for the pages that it opens next: DevTools with `Browser.setGlobalPrivacyControl`, WebDriver with `POST /session/{id}/privacy` and `{"gpc": true}`. A page that stands keeps what it began with until it is loaded again, so that it hears one answer by its headers and by its scripts. (The specification has it so, and Safari 27.3 by its code; in Chrome 160 and Firefox 162 a page that stands changes with the setting.)

A page of the public web asks the network around this machine, and the machine itself, for nothing without a permission ([Local Network Access](https://wicg.github.io/local-network-access/)): a router, a printer and a developer's database answer whoever is inside. Crane asks nobody, so what is not granted is refused, and the page sees a network error. A client grants the permission `local-network` or `loopback-network`, or `--disable-features=LocalNetworkAccessChecks` lets every page through, as the same switch does in Chrome. A page of the local network or of this machine is not held back, and neither is an address that a client opens. `--ip-address-space-overrides=203.0.113.0/24=local,127.0.0.1:8446=public` says what an address is where the specification's table does not: an intranet on public addresses, a test's server that plays the public web.

`--host-resolver-rules="MAP *.test 127.0.0.1, MAP shop.example:443 127.0.0.1:8443, EXCLUDE left.test, MAP gone.example ~NOTFOUND"` says which addresses hosts are connected to, so that a test's server or a recorded site plays a public one: the page's address, its origin, the `Host` header and the name that the server's certificate has to have stay the site's. A pattern (`*` any run of characters, `?` one or none) is of a host, or of a host with its port; an address without a port is asked at the URL's; the first `MAP` that fits counts, unless an `EXCLUDE` fits the host; `~NOTFOUND` is a name that is not found. A rule that crane cannot read is left out, and named on stderr. It holds for every request and for WebSockets, but not for what goes through a proxy. Chrome has the switch; Firefox and Safari have none.

`--disable-features=ThirdPartyStoragePartitioning` gives a frame of another site the storage that its site has in a tab of its own: `localStorage` and `sessionStorage`, IndexedDB, caches, broadcast channels, shared and service workers. Without it the frame has a storage of its own under each site that shows it. Playwright passes the switch to every browser that it starts, so a saved log-in is there for the frame of its site too. Cookies that asked to be apart (`Partitioned`), blob URLs and the network's cache stay divided. Chrome has the switch; Firefox and Safari have none.

`--third-party-cookies=block` keeps the cookies of a site from its frames in other sites' pages: they have none, in `document.cookie`, the Cookie Store, requests and WebSockets, and can set none, but those that asked to be apart (`Partitioned`) and until the frame was given storage access (`document.requestStorageAccess()`, which needs the permission `storage-access` from a client; nobody is asked). `allow`, as it comes, leaves them there, as an installed Chrome does; Firefox and Safari keep them apart. A CDP client sets the same with `Network.setCookieControls`, and a WebDriver client for pairs of sites with the Storage Access API's command. It is another question than `--disable-features=ThirdPartyStoragePartitioning`, which is about everything that is no cookie: a frame may have its site's `localStorage` and none of its cookies, or the other way round.

`--enable-test-utils` exposes the [TestUtils Standard](https://testutils.spec.whatwg.org/)'s `TestUtils` namespace (`TestUtils.gc()`, a full garbage collection a page can ask for) in every window and worker of every Browser crane makes. It is off by default: the Standard keeps it out of a shipping configuration, since a page that can force a collection at will reaches collection-timing bugs from the web. Turn it on to run tests that use it, such as web-platform-tests; Crane's own WPT runs pass it, as Firefox's WPT runs set `dom.testing.testutils.enabled` and Chromium's pass `--js-flags=--expose-gc`. The WebDriver server `crane-webdriver` (`zig build crane-webdriver`), which starts the `crane` beside it, or that of `--crane=<path>`, for each session, takes the same `--enable-test-utils` for every one - what a wptrunner product passes as its `webdriver_args` - and the same `--ca-bundle=<pem>`, certificates that every session trusts beside the system's.

`crane-webdriver --process-per-tab` (Linux and macOS) gives each window of a WebDriver session a process of its own, as `crane --process-per-tab` does for its tabs.

- **A page that crashes** ends its own process alone. Each command about that page answers "unknown error: tab crashed", and Navigate To brings the window back. The session's other windows and the other sessions go on. (On Linux, December 28, 2026: Chrome 160 answers "tab crashed" as well, but Navigate To does not bring the window back. With Firefox 162 the whole browser ended, and the session with it. Safari: not asked.)
- **A page that never answers**, a script in an endless loop for instance, is left by Navigate To: after half a second where the address is of another site, and after eight seconds where it is of its own. The new page is in a process of its own, and the old one goes on unseen for 30 seconds at most ([what becomes of a busy page](#a-page-that-is-busy-as-its-client-takes-the-tab-elsewhere)). The commands about windows wait a second for such a page once, and then no more until it has said something. (The same day: Navigate To answered "timeout" after 30 seconds in Chrome 160 and in Firefox 162, and the page stayed as it was. Safari: not asked.)

`--download-path=<dir>` saves what pages download in `<dir>`, unless a client gives a folder of its own (CDP `Browser.setDownloadBehavior`, which Playwright and Puppeteer send). Without it an MCP client's pages have [a new folder in the temporary directory](mcp.md#what-a-page-downloads), and over CDP nothing is saved that no client has given a folder for: the download is canceled, and its events say so. `--max-downloads=<n>` (100) and `--max-download-bytes=<n>` (1 GiB) say how much of either folder a browser context may fill.

A release and a nightly listen on the same default ports, so to run both at once give one of them others: `--remote-debugging-port=0 --mcp-port=0` takes any free ports and prints them.

A Chrome launcher's command line (`--remote-debugging-port`/`--remote-debugging-pipe` and Chrome's other switches, which Crane accepts and ignores) is served the way Chrome serves it, with no MCP listener, as Chrome has none (add an MCP switch, such as `--mcp-port=9223`, for one).

## Playwright and Puppeteer

Connect to a running daemon:

```js
import { chromium } from "playwright-core";
const browser = await chromium.connectOverCDP("http://127.0.0.1:9222");
```

```js
import puppeteer from "puppeteer-core";
const browser = await puppeteer.connect({ browserURL: "http://127.0.0.1:9222" });
```

Going back works over such a connection with the back/forward cache on: when Crane shows a page that it kept, it tells the client of the page's frames and that the page has loaded, so Playwright's `page.goBack()` and `page.goForward()` resolve at once and `page.frames()` is complete. (Over a connection to Chrome they wait until their timeout; Playwright turns the cache off in the Chrome it starts itself.)

Or launch Crane as the browser executable. `executablePath` is the binary - the installer's link, or `bin/crane` in an extracted archive:

```js
const browser = await chromium.launch({ executablePath: "/Users/<you>/.local/bin/crane" });
```

```js
const browser = await puppeteer.launch({ executablePath: "/Users/<you>/.local/bin/crane" });
```

### A page that crashes on purpose

To see what your own code does when a page has crashed, make one crash: send it to `chrome://crash`, as in Chrome, or send CDP's `Page.crash`. `chrome://kill` ends it as if the system had. The client hears `Inspector.targetCrashed` and `Target.targetCrashed` (Playwright's `page.on('crash')`, Puppeteer's `page.on('error')`), and a navigation brings the tab back. Without `--process-per-tab` tabs of one browser context may share a thread, and those that share the page's go with it. A page's own script gets to neither address.

```js
page.on("crash", () => console.log("it has crashed"));
await page.goto("chrome://crash").catch(() => {}); // the navigation itself is aborted
```

Over WebDriver, Navigate To such an address answers `unknown error: tab crashed` once the page has crashed, and so does each command that asks something of that page. The next Navigate To brings the window back.

### What closes at once, and what a client waits for

A client that closes a tab (`Target.closeTarget`, `page.close()`), disposes of a browser context or ends the browser is not held up by the page: a script that loops, a breakpoint, a dialog, a request to a server that says nothing and a worker that waits all end at once, and an endless chain of promise jobs after a second. A client that takes a tab elsewhere (`Page.navigate`, `Page.reload`, a step in its history, which it may ask for before) is not held up by a dialog either, which is answered no at once.

One thing is not ended: a single call that works inside the browser, such as a sort of many millions of numbers or a key that `crypto.subtle` derives with very many rounds. Crane asks for the script's end for three seconds, and the script ends when that call returns. Until then

- the tab is still listed, and the other tabs of its thread stand; new tabs go to another thread;
- a context that is disposed of keeps its threads and its memory, and nobody waits for it;
- the browser's own end, whoever asks for it, waits for 30 seconds in all. Then crane says so and ends without the rest: the exit status is the signal's, or 1 without one, and what the pages kept last may be lost.

A client gets all that it asks for, at its own pace: a heap snapshot of any size comes whole. One that stops reading loses its connection once more than 256 MB of events wait for it, and its breakpoints and held requests go with it. While more than 256 MB of answers wait, its next commands, a `Browser.close` too, are taken only when it reads on. SIGTERM and every other client still end the browser: a client that does not read holds the end up for one second.

#### A page that is busy as its client takes the tab elsewhere

With `--process-per-tab` a page whose script runs is left, and not stopped. To another site the tab goes on in a new process after half a second, and the old page to its end where nobody sees it: with the rest of its script, its `pagehide` and `unload` events, and what it sends and stores. Its dialogs are answered no, it opens no window, and no client hears more of it. It has 30 seconds, and until the tab leaves another page like this. To a page of its own site, for a reload and for a step in the history the page has eight seconds before that.

Where pages share a process - a page and the windows that it has opened, and every page without `--process-per-tab` - there is no other thread to go to. The page has eight seconds, and then its script is stopped. So it is where the page stays: for a fragment of its address, a step in the history within one document, and a navigation of a frame.

A client that does not want to wait sends `Runtime.terminateExecution` first, which stops the script at once.

(On a Mac, January 1, 2027, each browser driven by its own driver: Chrome 160 leaves a busy page for another site after 0.5 seconds, as Crane does, and the page ends behind it. For a page of the same site Chrome, and Firefox 162 and Safari 27.3 for any, wait for as long as the script runs, also where that has no end.)

## Dumping a page: HTML or Markdown

```bash
crane --dump-dom https://example.com                      # the HTML, as Chrome's headless --dump-dom
crane --screenshot=page.png https://example.com           # a picture of what the window shows, as Chrome's and Firefox's headless --screenshot (Safari has none)
crane --html-dump=markdown https://example.com            # the page as Markdown
crane --html-dump=markdown --html-markdown-mode=fit URL   # the main content only
crane --html-dump=markdown,links --html-markdown-mode=fit URL   # content and every link, one load
crane --html-dump=markdown --json URL1 URL2 URL3          # several pages, one JSON object each
```

With `--html-dump=<formats>` (`html`, `markdown` and/or `links`, comma-separated; `--dump-dom` is `--html-dump=html`) Crane opens no listener: it loads the page, waits for its load event, prints the document in each format, in the order given, and exits. With two formats each starts with a line `<!-- crane html-dump: <format> -->`. Several URLs each load in a tab of their own, all at once, and print in the order given, each dump under a line `<!-- crane html-dump: <format> <url> -->`; a page that fails to load is named on stderr and the others still print.

A run ends when its output is written. What the page stored is in the profile by then (`--user-data-dir`), and what it and its workers want sent whatever becomes of them has left: `navigator.sendBeacon()`, a `fetch()` with `keepalive`, a `fetchLater()`. The run waits for such a request, not for its answer, and for one second at most. Everything else is given back with the process; `--check-leaks` takes the page apart first and says what is left. A browser that serves ends the same way, by SIGTERM, SIGINT or `Browser.close`.

The exit status is 1 when any page failed to load.

`--screenshot[=<file>]` writes a picture of what the window shows, once the page is ready: a PNG, or a JPEG or a WebP where the file's name ends in `.jpg`, `.jpeg` or `.webp`; `screenshot.png` where no file is named. The window's size is `--window-size=<width>,<height>` or `--viewport=<width>x<height>`. Of several URLs the first has its picture. It goes with the dumps or alone. For a whole page, an element or a part, ask a running Crane: `Page.captureScreenshot` over DevTools, `take_screenshot` over MCP.

`--print-to-pdf[=<file>]` writes the page as it is on paper, a PDF: Letter sheets with a centimetre free on each side, backgrounds printed, the page's headings as a table of contents; `output.pdf` where no file is named. `--pdf-header-footer` prints date, title, address and number on each sheet; `--no-pdf-header-footer` is taken too, and changes nothing. Another paper, other margins, some of the sheets, headers and footers of your own: `Page.printToPDF` over DevTools. Each of them, and WebDriver's Print Page, first asks for the pictures that the page loads only where they come near the window, and waits for those, for sheets and for fonts that are on their way, two seconds at the most; what a script of the page has asked for is not waited for. The file is written as the sheets are drawn, beside where it is to stand, and is put there when it is whole: a print that fails or is interrupted leaves none, and what had the name before is still there. A page that is too much for one print has no file - `The page is too long to print`, and exit status 1: 8 million things to draw on 32 sheets, or 1 GB of memory for them, 32 GB for those of all sheets one after the other, or a file of more than 1 GB. A page goes on for 10,001 sheets at the most, and what is behind these is not in the file.

A page is drawn with its own fonts and with those that are built into Crane, which stand for Arial, Times, Courier and the others of their measures. Only a character that none of these has - Chinese, Japanese, Korean, Hindi, Thai and most other scripts - is drawn in a font of the machine: on macOS the one that the system names, on Linux one from `/usr/share/fonts`, `/usr/local/share/fonts`, `~/.fonts` and `~/.local/share/fonts` (a container has none until a package such as `fonts-noto-cjk` is installed). What no font has is an empty frame. `--no-system-fonts` asks no font of the machine, for a picture that is the same everywhere.

### When and how

| Switch | |
|---|---|
| `--wait-until=load\|domcontentloaded\|networkidle` | what each page waits for before it is dumped: its load event (default, as Chrome's `--dump-dom`), its DOMContentLoaded, or its network idleness - none of its document's fetches in flight for 500 ms, the page's icon aside, so content it fetches after its load is in the dump (Puppeteer's `networkidle0`) |
| `--wait-selector=<css>` | and until an element matches, for content scripts add after load |
| `--timeout=<ms>` | give up waiting after this long (default 30000) and dump what is there; stderr names the page |
| `--json` | one JSON object per URL, a line each: `url` (after redirects), `requested_url`, `status`, `error` (null, or a name: the network error's text such as `net::ERR_CONNECTION_REFUSED`, `net::ERR_ABORTED`, `net::ERR_INVALID_URL`), `timed_out`, the page's crawl signals (`canonical`, `robots`, `x_robots_tag`, `lang`), then `html`, `markdown` and `links` (an array of the link records) as asked, `markdown_source` (with `markdown`) and `truncated` |
| `--fail-on-http-error` | exit 1 when any page's status is 400 or above; it is still dumped |

### The Markdown

The Markdown is built directly from the live DOM after the page's scripts have run - no HTML is serialized and converted. It walks the flat tree (shadow roots, open and closed, with their slotted content), skips what computed style hides (`display: none`, `visibility: hidden`, `content-visibility: hidden`: a `hidden` element that the page's own CSS shows is there, and so is an `inert` one) and, by a rule of its own, `aria-hidden="true"` elements, which authors put on decoration and on copies of other content, keeps or collapses white space as computed `white-space` says, and leaves out scripts, styles, form controls and embeds. Links and images are absolute URLs with tracking parameters (`utm_*`, `fbclid`, `gclid`, ...) removed. Headings, lists (task lists from checkbox state), block quotes, fenced code (its language read from the markup: `data-lang`, `language-x`/`lang-x`/`highlight-source-x`/`brush: x` classes, a language caption), GFM tables (layout tables unwrapped), emphasis, strikethrough and MathML's TeX come out as CommonMark with GitHub's extensions.

| Switch | |
|---|---|
| `--html-dump-selector=<css>` | only the first element the selector matches (an error when none does) |
| `--html-dump-max-bytes=<n>` | cut each dump at about `n` bytes, at a line end, and add a `[truncated]` line |
| `--html-markdown-mode=raw\|fit` | `raw` (default): everything a reader sees; `fit`: also drops page chrome - `nav`, `footer`, `aside`, a `header` outside `article`/`main`, small search and login forms, dialogs, chrome landmark roles - keeping the page's first `h1` (or its title); if that would drop most of the text, the page is printed raw and stderr says so |
| `--html-markdown-links=inline\|references\|none` | `[text](url)`, numbered references listed at the end, or the text alone |
| `--html-markdown-images=keep\|alt\|none` | `![alt](src)`, the alt text, or nothing |
| `--html-markdown-front-matter` | a YAML header: `title`, `url`, `canonical`, `lang`, `description` |
| `--html-with-frames` | frames' documents too: inline in the Markdown under a heading naming their URL, and their links |
| `--html-markdown-alternate` | when the page links a Markdown version of itself (`<link rel="alternate" type="text/markdown">`), load it and print it as served instead of converting the page - if it comes back as `text/markdown` or `text/plain`; otherwise the page is converted and stderr says why. With `--json`, `markdown_source` says which (`alternate` or `converted`) |
| `--html-markdown-negotiate` | ask each page's navigation for Markdown first (`Accept: text/markdown, text/html;q=0.9, ...`, on that request and its redirects alone - the page's own requests keep the browser's) and print a `text/markdown` answer as served (`markdown_source` `negotiated`); an HTML answer is converted as usual. Off by default: a navigation is exactly a browser's |

`fit` mode also scores the blocks the landmarks did not name - link density, tag weight (`article` and `p` up, `div` and `span` down) and class or id words (nav, menu, sidebar, ads, cookie banners, newsletter, share bars, related lists, breadcrumbs, popups, Wikipedia's edit-section links and navboxes) - and drops the low ones, never the block that holds most of the page's text.

### Links

`links` prints JSON lines for crawlers, taken from the whole page whatever `fit` drops:

1. First the page's crawl signals: `{"kind":"page","url","status","canonical","robots","x_robots_tag","lang"}` - `robots` the meta robots directives, `x_robots_tag` the response's `X-Robots-Tag` header as it came, its values comma-joined (its directives may name a crawler, `googlebot: noindex`, so the crawler parses it).
2. Then one line per link (`a`, `area`, `link` rel next/prev/canonical/alternate/sitemap, `iframe`/`frame`): its absolute `url`, its accessible name as `text`, `tag`, `rel`, `hreflang`, `type`, its `region` (the nearest `nav`, `header`, `footer`, `aside` or `main` landmark, else `other`), `same_origin`, `same_site`, and `hidden` - a link in a collapsed menu is reported, marked hidden.
