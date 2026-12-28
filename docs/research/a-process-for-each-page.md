# A process for each page

Design of December 27, 2026, brought up to date the same evening ([#691](https://github.com/crane-casa/crane/issues/691)). A page that ends its process - a fault of Crane's, the JavaScript engine giving up, the system's memory killer, `kill -9` - ends itself and nothing else. It runs: `crane --process-per-tab`, on Linux and macOS.

## Which process has what

**The browser's process** has the clients (CDP, MCP, WebDriver) and the list of tabs, the network with its caches, the cookies and all storage, permissions, downloads. It parses no page and runs no script.

**A page's process** has one *browsing context group*: a tab, the popups that can reach it, all its frames, its dedicated workers, its back/forward cache, its layout, and the page half of each DevTools session with the engine's inspector.

**A worker's process**: the shared workers and the service workers of one site. It has no page, starts with the first of them and ends with the last. The registrations are the browser's.

| | Chrome | Firefox | Safari | Crane |
|---|---|---|---|---|
| a page's process is for | one site's part of a group | one site's part of a group | a page; a navigation to another site gets a new one | a group; another site's navigation, then its frames, come later |
| network | process of its own | parent; HTTP/3 and WebRTC in a socket process | process of its own | browser's process |
| cookies, storage | browser's and storage service | parent | networking process | browser's process |
| shared, service workers | in a page's process of their site | in a page's process of their site | in a page's process of their site | in a process of their site's own: a page that ends takes no worker of another's with it |

Safari's cut is the first one here: it holds a crash in with no proxy for a window that is in another process. The browser's process keeps the network because its messages are the same if it moves out later.

## How they speak

One stream socket pair for each process, cut into the messages of numbered services (`src/ipc`): what a page says first is heard first, a cookie before the request that needs it. (Firefox's IPDL and WebKit's `IPC::Connection` have one stream too; Chrome's Mojo has a pipe for each interface and ties together those whose order matters.) A message is a Zig type, written and read by its own shape at compile time; both ends are one program. **A page may wait for the browser; the browser never waits for a page.**

The seam is the one that the threads have today: what the DevTools thread and the profile's owner post to a page's thread, and hear from it, becomes messages; a thread in the page's process reads them. So one process and many are the same code.

In the middle of a script:

| | what crosses |
|---|---|
| `document.cookie` | nothing while the last answer is true, which the browser says; else a call (Firefox and Safari keep a copy in the page's process, Chrome a version number in shared memory) |
| `localStorage` | one call for the whole area at its first use; the writes when the task ends, or ahead of whatever another page or a client hears before that; others' writes as messages |
| synchronous XHR, `importScripts`, `alert()` | the page waits for the browser's messages |
| `window.open()` | a popup that can reach its opener is made in the same process |
| permissions | one call for a site at its first question, then the browser's word of each change |
| a blob URL that a page of another process made | a call for its data; of the page's own nothing but the name crosses, as they are made and as they go |
| IndexedDB, Cache Storage, Web Locks (but `query()`, a call), BroadcastChannel, ports, a service worker's events and clients | nothing waits: messages |
| a fetch of a page that a service worker answers | the request, the answer and pieces of the bodies, by the browser; nothing where the worker listens for no fetches, which the page's process knows |

## A page's process, from start to end

**What it is given:** `--type=page` and descriptor 3; all else is the first message: the program's build id, the browser context's settings, its heap's limits, its half of the frame ids. No path of the profile, no proxy or certificate, no other descriptor, no name of another page.

**How it starts:** the program itself, by `posix_spawn`, on Linux and macOS: the page's process first and the browser beside it, so that the first page waits for one start and not for two. Then one more process waits, its engine started and its Browser made, for the next tab (Chrome's spare renderer, Firefox's preallocated processes, Safari's prewarmed one).

**On Linux it will be a copy** of the one that waits (`fork`), as in Chrome's zygote and Firefox's fork server; those copy before the engine has an isolate, and most of the memory comes after. Of the 5.4 MB that a small page's process has of its own, 2.7 are to the byte what the waiting one had, and a copy shares them until it writes. A copy has one thread, one address layout and one random state for all pages (Baumann et al., *A fork() in the road*, HotOS 2019; Lee et al., *From Zygote to Morula*, 2014): the engine's threads are held until it is made, its random numbers go on from another place, and the layout is alike, as with Chrome's. A trial is green in the tests. macOS has no safe copy of a program that used its frameworks.

**When it ends:** the channel closes, the system says how. The browser needs no last word: a page's process says each change of its tabs' history, their windows and its sessions' state ahead of whatever follows from it (as Chrome's renderer does; Firefox's parent and Safari's UI process hold the history in the same way). Clients hear `Inspector.targetCrashed` and `Target.targetCrashed` with the signal, in Chrome's words (Firefox 162 shows about:blank, Safari 27.3 ends the driver's session and with it every other page); WebDriver and MCP have their own. What the page held goes: transactions, locks, connections; and with a worker's process the fetches that it was to answer, but no registration: the next event starts the service worker in a new one. A reload makes the same tab again in a new process, with its history and what its sessions had set. A process that ends before it has said a word has shown no page: another one takes its place, once.

**When it does not answer:** its script is asked to stop, then the system ends the process, and the browser waits for neither. A client that sends the tab elsewhere gets the page it asked for, with the tab's history, and hears of no crash: the script is stopped after 1 s and the process ended 1 s later. (Chrome 160 answers and the old page stays, Firefox 162 and Safari 27.3 never answer.) A tab that closes is gone at once, as in all three; its process has 500 ms for each of the two (there up to 42 s). `Runtime.terminateExecution` stops a script and never ends a process. None of it needs a change of the engine.

**Its crash report** it writes itself, as today, and the report says that it was a page's. Under a sandbox it will leave it in shared memory and the browser will send it, as Firefox does; Chrome has a process for that, Safari leaves it to the system.

**It is not trusted**, though it takes more than this to hold back a page that has taken over its process ("On by default"). Every number, tag and length is checked as it is read, and what is none ends the process. What only the browser may know does not cross: cookies that script may not see, passwords, other sites' data. A sandbox comes later; nothing here gives a page's process a file, a socket or a name that a sandbox would take away.

## On by default: January 11

In `crane` on Linux and macOS, once

- WebDriver's windows have processes (piece 9);
- 100 pages cost less than they do anywhere else (12);
- the browser reads each message of a page's process to a client whole, and lets on only what is one message of that page's own session. A changed byte in one ended the client's connection, and with it every other page's, in the first run of a page's process that lies (December 27);
- that page, which changes, cuts, repeats, drops and misdirects what a real page's process says, by chance, has run for an hour without a finding.

Until the last two hold, a page that takes over its process can reach the other pages through what it says, and the switch's help says so. Until all four do, Chrome's switch `--process-per-tab` turns it on; afterwards Chrome's `--single-process` turns it off. Programs that build Crane in, and iOS, keep the one process: `page_processes` is a capability of the platform, and a host that names a program gets processes too.

## What it costs

Medians of five starts, small pages, each of a site of its own, all processes of a browser together, on x86-64 Linux (shared memory counted once); Safari's engine on macOS (footprint; Crane in one process has 14 and 24 MB there).

| | Crane, one process | Crane, a process each | Chrome 160 | Firefox 162 | Safari 27.3 |
|---|---|---|---|---|---|
| one page, MB | 43 | 45 | 380 | 555 | 54 |
| ten pages, MB | 74 | 93 | 499 | 577 | 313 |
| a page more, MB | 2.4 to 3.5 | 5.4; copied 2.7 | 10.8 | 14.9 | 25.7 |
| 100 pages, MB | 183 | 510; copied about 290 | 1,350 | 649 | not asked |
| a new tab until its page asks for something, ms | 7.2 | 5.9 | 23 | 66 | 66 |
| reading `document.cookie`, microseconds | 0.57 | 0.15 | 1.70 | not asked | not asked |
| `fetch()` of 200 bytes from the same machine, microseconds | 87 | 109 | 1,180 | not asked | not asked |
| a page of 181 files, millions of instructions, the system's among them | 436 | 455 | 4,379 | 13,832 | 3,222 (Crane there 505) |

"Copied" is what the trial is to show: it is worked out from the contents of the waiting process's memory.

## The pieces

A to D are who works on it; pieces of different letters go on beside each other. Pieces 1 to 7 are in one tree and land together.

| | Piece | Who | |
|---|---|---|---|
| 1, 2 | Processes and the channel (`src/ipc`, platform protocol 6.13); one page in its process, killed while another works | A | run |
| 3 | The end of a process: what the browser holds, what clients hear, pages ended from outside, the tab made again | B | runs |
| 4 | Dialogs, windows, held requests, workers as targets, the network's extra events, crane's log, downloads | A | run |
| 5 | The network in the browser's process: WebSockets, the cookies' headers, the HTTP cache, passwords, preflights | C | runs |
| 6 | Cache Storage, IndexedDB | D | run |
| 7 | Cookies, localStorage, permissions, Web Locks, BroadcastChannel, blob URLs, Clear-Site-Data | C, A | run |
| | **First landing, behind `--process-per-tab`** | | **December 31** |
| 8 | Message ports between processes, shared workers in processes of their own; service workers | A; B | run |
| 9 | A process that waits ready, the system's memory pressure, the web platform tests' runner; WebDriver's windows; the performance tools | A; open | the first three run; January 8 |
| 12 | What 100 and 1,000 pages cost: less than anywhere else for 100 (398 MB); a page's process on Linux is a copy | A | January 9 |
| | **On by default**, after a whole run of the web platform tests and the clients' suites in this form | all | **January 11** |
| 10 | A navigation to another site and a popup that cannot reach its opener get a process of their own (the session history moves to the browser) | | January |
| 11 | Frames of other sites in processes of their own (Reis et al., *Site Isolation*, USENIX Security 2019: 9 to 13 percent more memory in Chrome); the sandbox, which must leave the browser able to copy a process, and nothing in the channel may stand on a process's number | | February |

Puppeteer's own suite passes as many tests with a process for each tab as in one process, but for two about service workers. What stands against January 11 are the service workers, the longest piece, and WebDriver.
