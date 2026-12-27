# A process for each page

Design of December 27, 2026, 12:36 PM ET ([#691](https://github.com/crane-casa/crane/issues/691)). A page that ends its process - a fault of Crane's, the JavaScript engine giving up, the system's memory killer, `kill -9` - ends itself and nothing else. The first form runs since noon of this day: `crane --process-per-tab`, on Linux and macOS.

## Which process has what

**The browser's process** has the clients (CDP, MCP, WebDriver) and the list of tabs, the network with its caches, the cookies and all storage, permissions, downloads. It parses no page and runs no script.

**A page's process** has one *browsing context group*: a tab, the popups that can reach it, all its frames, its dedicated workers, its back/forward cache, its layout, and the page half of each DevTools session with the engine's inspector.

**A worker's process**: the shared and service workers of one site.

| | Chrome | Firefox | Safari | Crane |
|---|---|---|---|---|
| a page's process is for | one site's part of a group | one site's part of a group | a page; a navigation to another site gets a new one | a group; another site's navigation, then its frames, come later |
| network | process of its own | parent; HTTP/3 and WebRTC in a socket process | process of its own | browser's process |
| cookies, storage | browser's and storage service | parent | networking process | browser's process |
| shared, service workers | in a process of their site | in a process of their site | in a process of their site | in a process of their site |

Safari's cut is the first one here: it holds a crash in with no proxy for a window that is in another process. The browser's process keeps the network because its messages are the same if it moves out later.

## How they speak

One stream socket pair for each process, cut into the messages of numbered services (`src/ipc`): what a page says first is heard first, a cookie before the request that needs it. (Firefox's IPDL and WebKit's `IPC::Connection` have one stream too; Chrome's Mojo has a pipe for each interface and ties together those whose order matters.) A message is a Zig type, written and read by its own shape at compile time; both ends are one program. **A page may wait for the browser; the browser never waits for a page.**

The seam is the one that the threads have today: what the DevTools thread and the profile's owner post to a page's thread, and hear from it, becomes messages; a thread in the page's process reads them. So one process and many are the same code.

In the middle of a script:

| | what crosses |
|---|---|
| `document.cookie` | a call, and later the last answer kept, with the browser's word when it is no longer true (Firefox and Safari keep a copy in the page's process, Chrome a version number in shared memory) |
| `localStorage` | one call for the whole area at its first use, the writes together when the task ends, others' writes as messages: as in all three |
| synchronous XHR, `importScripts`, `alert()` | the page waits for the browser's messages |
| `window.open()` | a popup that can reach its opener is made in the same process |
| permissions | one call for a site at its first question, then the browser's word of each change |
| a blob URL that a page of another process made | a call for its data; of the page's own nothing but the name crosses, as they are made and as they go |
| IndexedDB, Cache Storage, Web Locks (but `query()`, a call), BroadcastChannel, ports | nothing waits: messages |

## A page's process, from start to end

**What it is given:** `--type=page` and descriptor 3; all else is the first message: the program's build id, the browser context's settings, its heap's limits, its half of the frame ids. No path of the profile, no proxy or certificate, no other descriptor, no name of another page.

**How it starts:** the program itself, by `posix_spawn`, on Linux and macOS. One process always waits ready for the next tab (Chrome's spare renderer, Firefox's preallocated processes, Safari's prewarmed one). On Linux a second form copies a started one: Chrome's zygote and Firefox's fork server do, for speed and for the memory that the copies share. It comes second because a copy has one thread, one address layout and one random state for all pages (Baumann et al., *A fork() in the road*, HotOS 2019); macOS has no safe copy of a program that used its frameworks.

**When it ends:** the channel closes, the system says how. The browser needs no last word: a page's process says each change of its tabs' history, their windows and its sessions' state ahead of whatever follows from it (as Chrome's renderer does; Firefox's parent and Safari's UI process hold the history in the same way). Clients hear `Inspector.targetCrashed` and `Target.targetCrashed` with the signal, in Chrome's words (Firefox 162 shows about:blank, Safari 27.3 ends the driver's session and with it every other page); WebDriver and MCP have their own. What the page held goes: transactions, locks, connections. A reload makes the same tab again in a new process, with its history and what its sessions had set. A process that ends before it has said a word has shown no page: another one takes its place, once.

**When it does not answer:** its script is asked to stop, then the system ends the process, and the browser waits for neither. A client that sends the tab elsewhere gets the page it asked for, with the tab's history, and hears of no crash: the script is stopped after 1 s and the process ended 1 s later. (Chrome 160 answers and the old page stays, Firefox 162 and Safari 27.3 never answer.) A tab that closes is gone at once, as in all three; its process has 500 ms for each of the two (there up to 42 s). `Runtime.terminateExecution` stops a script and never ends a process. None of it needs a change of the engine.

**Its crash report** is written by itself, as today: the same program with the same handler, its entry saying that it was a page's. Under a sandbox the handler will leave it in shared memory and the browser will send it, as Firefox does; Chrome has a process for that, Safari leaves it to the system.

**It is not trusted.** Every number, tag and length is checked as it is read, and what is none ends the process. What only the browser may know does not cross: cookies that script may not see, passwords, other sites' data. A sandbox comes later; nothing here gives a page's process a file, a socket or a name that a sandbox would take away.

## On by default: January 11

In `crane` on Linux and macOS, as soon as pages in different processes share all that pages share today: that waits for pieces 3 to 9, of which 8 is the longest. Until then Chrome's switch `--process-per-tab` turns it on; afterwards Chrome's `--single-process` turns it off. Programs that build Crane in, and iOS, keep the one process: `page_processes` is a capability of the platform, and a host that names a program gets processes too.

## What it costs

Medians of five starts, small pages, each of a site of its own, all processes of a browser together, on x86-64 Linux (shared memory counted once); Safari's engine on macOS (footprint; Crane in one process has 14 and 24 MB there).

| | Crane, one process | Crane, a process each | Chrome 160 | Firefox 162 | Safari 27.3 |
|---|---|---|---|---|---|
| one page, MB | 38 | 36 | 380 | 555 | 54 |
| ten pages, MB | 70 | 85 | 499 | 577 | 313 |
| a page more, MB | 2.4 to 3.5 | 5.4 | 10.8 | 14.9 | 25.7 |
| a new tab until its page asks for something, ms | 9.9 | 13.9 | 23 | 66 | 66 |
| reading `document.cookie`, microseconds | 0.7 | 8.3 | 1.7 | not asked | not asked |
| `fetch()` of 200 bytes from the same machine, microseconds | 127 | 422 | 1,180 | not asked | not asked |

The new tab is without the process that waits ready. `document.cookie` goes below Chrome's figure before it is the default: the page keeps the last answer.

## The pieces

Each lands alone, behind the switch, from the day after 0.2 (December 30). A to D are who works on it; pieces of different letters go on beside each other.

| | Piece | Who | Landing |
|---|---|---|---|
| 1 | Processes and the channel (`src/ipc`, platform protocol 6.13) | A | runs; December 31 |
| 2 | One page in its process: `--dump-dom`, then `Page.navigate` and `Runtime.evaluate`; killed while another works | A | runs; December 31 |
| 3 | The end of a process: what the browser holds, what clients hear, pages ended from outside, the tab made again | B | December 31 |
| 4 | Cookies, dialogs, windows, held requests, workers as targets, the network's extra events, crane's log | A | most run; December 31 |
| | **First landing: with `--process-per-tab` a page's crash is held in** | | **December 31** |
| 5 | The network in the browser's process: WebSockets, the cookies' headers, the HTTP cache, passwords, preflights | C | run; December 31 |
| 6 | Cache Storage, IndexedDB | D | December 31; January 4 |
| 7 | localStorage, permissions, Web Locks, BroadcastChannel, blob URLs, Clear-Site-Data; downloads | C; A | run but downloads; January 4 |
| 8 | Shared and service workers in processes of their own, message ports across processes | B | January 8 |
| 9 | A process that waits ready (runs); limits of heaps and of all pages together, memory pressure; every host (WebDriver, the web platform tests' runner, the performance tools) | A, C | January 8 |
| | **On by default**, after a whole run of the web platform tests and the clients' suites in this form | all | **January 11** |
| 10 | A navigation to another site and a popup that cannot reach its opener get a process of their own (the session history moves to the browser); a copied process on Linux | | January |
| 11 | Frames of other sites in processes of their own (Reis et al., *Site Isolation*, USENIX Security 2019: 9 to 13 percent more memory in Chrome); the sandbox | | February |

The first landing needs pieces 1 to 4 and no store. What stands against January 11 is piece 8, the longest, and what the clients' suites show.
