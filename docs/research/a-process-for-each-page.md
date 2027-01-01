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

**How many there are:** one for each tab, until all of them would take a quarter of the memory (a container's, where it allows less) or half of the processes that the system allows; from then on a new tab joins the process with the fewest (`RendererPool.processLimitOf`; Chrome's `--renderer-process-limit` sets another number). Two tabs of different browser contexts never share one. A lower number would save memory and lose what the processes are for: with at most 32 of them for 100 pages, one crash takes three or four pages, and pages of several sites lie in one process, which Chrome and Firefox never let them.

| | a process for each | shared |
|---|---|---|
| Chrome 160 | page, and each site in it | from 82 processes on, by pages of one site |
| Firefox 162 | site | by all pages of the site: four processes for each |
| Safari 27.3 | page | by a page and what it opened |
| Crane | tab, with what it opened | from a quarter of the memory on, by the pages of one browser context |

## How they speak

One stream socket pair for each process, cut into the messages of numbered services (`src/ipc`): what a page says first is heard first, a cookie before the request that needs it. (Firefox's IPDL and WebKit's `IPC::Connection` have one stream too; Chrome's Mojo has a pipe for each interface and ties together those whose order matters.) A message is a Zig type, written and read by its own shape at compile time; both ends are one program. **A page may wait for the browser; the browser never waits for a page.**

The seam is the one that the threads have today: what the DevTools thread and the profile's owner post to a page's thread, and hear from it, becomes messages; a thread in the page's process reads them. So one process and many are the same code.

In the middle of a script:

| | what crosses |
|---|---|
| `document.cookie` | nothing while the last answer is true, which the browser says, nor behind a line that the page has set before with another value (GitHub #2099): the page's process applies no rule for cookies, it repeats what the browser made of that line. Else a call (Firefox and Safari have the cookies and the rules in the page's process, Chrome's asks behind each write) |
| `localStorage` | one call for the whole area at its first use; the writes when the task ends, or ahead of whatever another page or a client hears before that; others' writes as messages |
| `sessionStorage` | nothing waits: each write is a message of its own, before the script goes on, so the tab's next page has the last write of one whose process has gone; that next page waits once for each area, at its first use |
| synchronous XHR, `importScripts`, `alert()` | the page waits for the browser's messages |
| `window.open()` | a popup that can reach its opener is made in the same process |
| permissions | one call for a site at its first question, then the browser's word of each change |
| a blob URL that a page of another process made | a call for its data; of the page's own nothing but the name crosses, as they are made and as they go |
| IndexedDB, Cache Storage, Web Locks (but `query()`, a call), BroadcastChannel, ports, a service worker's events and clients | nothing waits: messages |
| `fetchLater()`, and a request with `keepalive` behind a preflight | nothing waits: one message more as it is put off, or as the preflight goes out |
| a fetch of a page that a service worker answers | the request, the answer and pieces of the bodies, by the browser; nothing where the worker listens for no fetches, which the page's process knows |

## A page's process, from start to end

**What it is given:** `--type=page` and descriptor 3; all else is the first message: the program's build id, the browser context's settings, its heap's limits, its half of the frame ids, and when the Unix epoch was on the clock that all processes read: `performance.timeOrigin` is measured from there in every page and worker, so that what one tells the other of time fits (HR-Time 4 has one such moment for all that can communicate; Chrome, Firefox and Safari estimate it for each page and worker anew). No path of the profile, no proxy or certificate, no other descriptor, no name of another page.

**How it starts:** the program itself, by `posix_spawn`, on Linux and macOS: the page's process first and the browser beside it, so that the first page waits for one start and not for two. On macOS that one is the first page's, and then one more waits, its engine started and its Browser made, for the next tab (Chrome's spare renderer, Firefox's preallocated processes, Safari's prewarmed one). It goes where nobody opens a tab for half a minute: it has 5 MB, and the next tab takes 17 ms then and not 2 ([#2331](https://github.com/crane-casa/crane/issues/2331)). On Linux it is the one that waits, from the beginning, and the first page has a copy of it as every later one ([#2330](https://github.com/crane-casa/crane/issues/2330)): a browser begins one program for its pages, and holds 2.2 MB less than when the first page's was another.

**On Linux it is a copy** of the one that waits (`clone`, asked for over a socket of its own), as in Chrome's zygote and Firefox's fork server. Those copy before the engine has an isolate; most of the memory comes after, so this one copies there. Of the 5.4 MB that a small page's process has of its own, 2.7 are to the byte what the waiting one had, and a copy shares them until it writes. macOS has none that is safe: its manual (`fork(2)`, 27.3) has every API of every library be "assumed to be unsafe" in a copy until that starts another program. (The engine would not be in the way: a copy there has its code region, may run it and write to it, tried on 27.3.) What such copies are known for (Baumann et al., *A fork() in the road*, HotOS 2019; Lee et al., *From Zygote to Morula*, 2014), and what is done about it:

- **Locks.** A copy has the one thread that made it, so a lock that another one held would never be opened. The process that is copied has two threads, and no copy is made if there is a third: the Browser's, which makes it, and the reading one, which waits for that. The engine is held to no thread of its own until it is in the copy; it starts them there. So is what gives the allocator's free memory back, which has one for a millisecond elsewhere. Where there is no copy all the same, the program is started in its place, on the channel that the copy was to have: what the browser has said there it needs as well.
- **What is drawn at random.** `crypto`, blob URLs, opaque origins and everything else with an id take the system's bytes at each draw, so nothing of theirs is copied. `Math.random()` has a seed of its own in each copy: V8 takes one from the system as it first draws, and the process that is copied draws nothing. V8 gives no way to seed it anew, so a copy that finds the opposite ends itself. The random order of Crane's own heap is drawn anew in each copy ([#2337](https://github.com/crane-casa/crane/issues/2337)).
- **What stays alike:** the seed of V8's hash tables and the layout of the memory, one for all copies of a run. An engine of its own for each page, made after the copy, was measured on December 30: 1.7 MB more for each page, and 0.6 to 0.9 ms for each new tab ([#2337](https://github.com/crane-casa/crane/issues/2337)); piece 11 asks again. Chrome's have the program's layout in common, not the heap's. Whoever breaks into one page's process knows more of the next one's than there; he has still to get in.
- **The sandbox** (piece 11) can allow it: the process that is copied never has a page, and each copy gives the right to make processes away before it hears of one. A page's process then cannot copy itself. It needs no more of the system than `clone` with `CLONE_PARENT`, in the browser's own namespace of processes; where that is refused, as some containers may, each process is started.

**Its threads:** the page's own, one that reads the channel, and four of the engine's, which compile scripts beside the page and help it to collect. With four, a collection takes no longer than in one process, where the engine has up to sixteen (36 MB alive on x86-64 Linux: 31 and 30 ms; with two threads 38, with one 46), and a small page has 30 KB more than with two. They are made when the page's process begins, in a copy too, and stay. Where the system has no thread to give, the page goes on with its own, and asks again once a second as long as the engine wants one. (Chrome gives a renderer up to one fewer than there are processors, and lets those that were added go after 30 s without work; Firefox has two to eight that stay; Safari's engine at most eight, which go after 10 s.)

**When it ends:** the channel closes, the system says how. The browser needs no last word: a page's process says each change of its tabs' history, their windows and its sessions' state ahead of whatever follows from it (as Chrome's renderer does; Firefox's parent and Safari's UI process hold the history in the same way). Clients hear `Inspector.targetCrashed` and `Target.targetCrashed` with the signal, in Chrome's words (Firefox 162 shows about:blank, Safari 27.3 ends the driver's session and with it every other page); WebDriver and MCP have their own. What the page held goes: transactions, locks, connections; and with a worker's process the fetches that it was to answer, but no registration: the next event starts the service worker in a new one. A reload makes the same tab again in a new process, with its history and what its sessions had set. A process that ends before it has said a word has shown no page: another one takes its place, once. A tab keeps 100 steps of its history. Of what pages keep in them - their states, what was typed - the browser holds 64 MB, that of the nearest steps first: the page itself has all of it, and its tab's next page what was held.

**When the browser ends, or a browser context does,** the processes that have pages still are asked to leave, all at once, as a Browser leaves in one process: none of their scripts runs any more, a `fetchLater()` is sent, what a page committed to IndexedDB and waits for another transaction is written, and the process ends itself. One that takes longer than two seconds is ended. A page that goes by itself has its last words heard in the same way: whatever it said before its end is done, and what it could only do once the browser had answered it asks for then. A crash does not take a page's last requests with it: the browser has what the page put off with `fetchLater()` from the call on, and a request with `keepalive` that waits for its preflight, and sends them once the process has gone (Chrome 160 too; Firefox 162 and Safari 27.3 have no `fetchLater()`). A redirect in the answer is followed only as long as the page's process is there (#2242; all three browsers follow it).

**What a page downloads** is the browser's process's as soon as its bytes come ([#2560](https://github.com/crane-casa/crane/issues/2560)). The page's asks for it, for what is asked for is the page's to say, and has the head of the answer; it writes what it was sent of the body, and says so. From there on the browser's has the rest from the network by itself, with the codings undone as for a page, writes it on a thread of its own, and tells the clients. So the file is whole though the page's process crashes, is ended, or is left. Its process does not stay for it, and the browser sends the page no byte of it: 100 MB over the channel were 200, to the page and back. Three kinds stay the page's: a `blob:` or `data:` URL, which is there at once; an answer that the page's service worker makes; one whose body a client gives. (As the page's process ended after four of a download's nine seconds, on January 1, 2027 on a Mac, Chrome 160 and Firefox 162 had the whole file; Safari 27.3 was not asked, for it asks its user before it takes one.) What a page has only asked for when its process ends, and has no answer to, is lost still. But a page that closes, or is closed, right behind the click keeps its process until the answer has come ([#2196](https://github.com/crane-casa/crane/issues/2196)).

**When its client sends the tab elsewhere while it runs a script,** the page is left, and not stopped ([#2559](https://github.com/crane-casa/crane/issues/2559)). After 0.5 s, where the address is of another site, and after 8 s for a page of its own, a reload or a step in the history, the tab goes on in a new process with its history, its session storage and its clients' settings. The old page goes to its end where nobody sees it: with the rest of its script, its unload events, and what it sends, stores and downloads. Its process hears so on the thread that reads the channel, beside the script: each dialog is answered no from then on, no window opens, no command of a client runs. It has 30 s, and until the tab leaves another one: there is one such page at most for a tab. (Measured on January 1, 2027, on a Mac. To another site Chrome 160 does the same after 0.5 s; for a page of the same site it waits for as long as the script takes, and so do Firefox 162 and Safari 27.3 for any. None of them stops a script for a navigation, and none has an end for one that never ends.)

- **Who asks the server for the next page** is settled by one word. A marker goes ahead of each navigation to the page's thread, which says it when it gets there. The browser's process takes the page for left, or hears the marker, under one lock. Once the page is left its process gets no page for its tab any more, however far its thread has come with the navigation by then. So a server is asked once, and a form is not sent twice.
- **The session storage** is the tab's, and both processes have it for that time: when one writes, the other is told that what it has of the area is not true any more, and asks at its next use.
- **Where other tabs share the process** they would wait for the same thread, and there is none to leave: the script is stopped after 8 s. Where that does not help the process is ended about two seconds later.

**When it does not answer:** its script is asked to stop, then the system ends the process, and the browser waits for neither. A tab that closes is gone at once, as in all three. Its page has half a second for its listeners, as in one process ([#2191](https://github.com/crane-casa/crane/issues/2191)); then the one that runs is stopped, none begins behind it, and what the page has written, committed and sent by then is kept. A process that has the tab still a second later is ended (there it can be 42 s). `Runtime.terminateExecution` stops a script and never ends a process. None of it needs a change of the engine.

**Its crash report** it writes itself, as today, and the report says that it was a page's. Under a sandbox it will leave it in shared memory and the browser will send it, as Firefox does; Chrome has a process for that, Safari leaves it to the system.

**It is not trusted**, though it takes more than this to hold back a page that has taken over its process ("On by default"). Every number, tag and length is checked as it is read, and what is none ends the process. It speaks for its own page: a client hears from it the answers that are awaited there and a page's events, never those of a target, a context or a download; its popups, its workers and its frames have names of its own range, so none can be taken for another page's; whose lock, blob URL, port or shared worker is meant is looked up among its own. What only the browser may know does not cross: cookies that script may not see, passwords. Which sites it speaks for the browser takes its word for as yet, so one that is taken over can ask for what any site has stored in its browser context; the browser gave it every document that it shows, and can know. A sandbox comes later; nothing here gives a page's process a file, a socket or a name that a sandbox would take away.

## On by default: January 11

In `crane` on Linux and macOS, once WebDriver's windows have processes (piece 9). What else had to hold does:

- 100 pages cost less than they do anywhere else (12);
- the browser reads each message of a page's process to a client whole, and lets on only what is one message of that page's own session, an answer that is awaited or a page's event. A changed byte in one ended the client's connection, and with it every other page's, in the first run of a page's process that lies (December 27);
- that page, which changes, cuts, repeats, drops and misdirects what a real page's process says, by chance, or claims by plan what is another page's, has run for an hour without a finding (`tests/devtools/page_process_lies_test.zig`).

Until then Chrome's switch `--process-per-tab` turns it on; afterwards Chrome's `--single-process` turns it off. What is still missing against a page that takes over its process - a sandbox, and a check of the site that it speaks for - is said where the switch is described ([cli.md](../cli.md)). Programs that build Crane in, and iOS, keep the one process: `page_processes` is a capability of the platform, and a host that names a program gets processes too. One code serves both. A field that leads to another process has a type without a value where a build has none (`ipc.Only`, src/ipc/root.zig), so what works with it is not in such a program and needs no guard; `-Dplatform-without=page_processes` makes one on any system, and `zig build check-one-process` holds that it can be made ([#2149](https://github.com/crane-casa/crane/issues/2149)).

## What it costs

Medians of five starts, small pages, each of a site of its own, all processes of a browser together, on an x86-64 Linux machine with no other work (shared memory counted once), December 28; Safari's engine on a Mac that had other work (footprint; Crane in one process has 14 and 24 MB there).

| | Crane, one process | Crane, a process each | Chrome 160 | Firefox 162 | Safari 27.3 |
|---|---|---|---|---|---|
| one page, MB | 32 | 39 | 437 | 522 | 54 |
| ten pages, MB | 62 | 63 | 535 | 604 | 313 |
| a page more, MB | 1.7 | 2.6 | 10.5 | 10.9 | 25.7 |
| 100 pages, MB | 196 | 300 | 1,480 | 1,595 | not asked |
| a new tab until its page asks for something, ms | 8.1 | 10.5 | 16 | 43 | 66 |
| reading `document.cookie`, microseconds | 0.57 | 0.14 | 1.03 | 2.15 | not asked |
| `fetch()` of 200 bytes from the same machine, microseconds | 61 | 73 | 247 | 327 | not asked |
| a page of 181 files, millions of instructions, the system's among them | 257 | 284 | 3,878 | 13,964 | 3,222 (Crane there 505) |
| a service worker that runs, MB more | 6.2; its own 1.7 | 7.9; its own 2.4 | 3.2; its own 2.3 | 19.0; its own 17.4 | not asked |
| a `fetch()` that a service worker answers, thousands of instructions, without the system's | 349 | 405 | 2,257 | not asked | not asked |

A process each, started one by one and not copied, holds 481 MB with 100 pages.

A service worker: a second page, of a site of its own, whose worker has answered a fetch of it, against the same page without one. "Its own" is what comes from no file; the rest is the program's code that it is the first to touch. In Chrome it runs in the page's process, in Firefox and in Crane with processes in another one. Without work it ends after half a minute, and its process with it.

**On macOS** a process of its own costs more than on Linux: 8.5 MB for a small page, of which the engine's heap has 2.2, Crane's and the engine's own blocks 2.5, and what Apple's libraries write as they start 1. It was 12 before the constants stopped being written at each start (GitHub #1219) and before such a process had one pool of blocks for all processors (`MallocSpaceEfficient`). Footprint of all processes, medians, small pages, each of a site of its own:

| | Crane, one process | Crane, a process each | Chrome 160 | Firefox 162 | Safari 27.3 |
|---|---|---|---|---|---|
| one page, MB | 14 | 25 | 245 | 724 | 88 |
| ten pages, MB | 51 | 101 | 450 | 1,000 | 320 |
| 100 pages, MB | 170 | 863 | 2,373 | 4,338 | 2,617 |
| the next tab with 100 there, ms | 6 | 12 | 18 | 35 | 55 |
| 1,000 pages on a Mac of 16 GB, MB | 732 | 8,585 | 19,537 | not tried | not tried |
| the next tab with 1,000 there, ms | 8 | 19 | 162 | | |
| swapped by then, MB | 0 | 0 | 927 | | |
| one crash of 1,000 pages takes | all | one | one | those of its site | one |

(16 GB: a Mac of 24, where a program of the test holds 8 GB, locked in memory, for as long as it runs; no setting of the machine is changed. Firefox's pages of one site share four processes, so 100 pages of one site have 1,012 MB there.) The system ended none of the 1,000 pages, Crane's nor Chrome's: macOS compresses memory and then swaps, and ends programs once it has no room for that. One of Chrome's that had rested took 2.5 s to answer, Crane's a millisecond. With as many processes as a quarter of 16 GB has room for, 455, 1,000 pages of Crane's have 4,435 MB, and one crash takes two or three; with at most 32 it is 989 MB, and 362 for 100 pages; with at most 16, 236 for 100.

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
| 11 | Frames of other sites in processes of their own (Reis et al., *Site Isolation*, USENIX Security 2019: 9 to 13 percent more memory in Chrome); the sandbox, which must leave the browser able to copy a process, and nothing in the channel may stand on a process's number; and once more whether each page gets an engine made after the copy, with a hash seed and a heap of its own (#2337) | | February |

**Both forms give the same** (December 28, one program, x86-64 Linux). The web platform tests, the whole list of 23,477 files: 2,090,110 subtests pass in one process and 2,090,109 with a process for each page; the one is steady in neither form, and no file ends, stands still or runs out of time in one of them alone. The clients' own suites: of Playwright's 5,285 tests the same 4,857 pass in both; of chrome-devtools-mcp's 2,404 it is 2,348 and 2,349; of Puppeteer's 1,674 it is 1,445 in each. The remote end's own tests run in both forms in every gate. What stands against January 11 is WebDriver.
