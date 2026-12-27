# Architecture: A queue to a client ends where the client stops reading

**Date**: 2026-12-27
**Lesson**: A queue between two threads has a producer that never waits and a consumer that may stop for good. Say what happens then, for each kind of thing that is queued, and let nothing that must end wait for the consumer.

**Why**: The browser's threads must not wait for a client, so what they say to it is queued. A client stops reading for ordinary reasons: its own debugger stands, its process is suspended, its handler is slower than the page. With no figure for how much may wait, the page goes on to say things and the queue takes the memory of the machine.

**What Happened**: A page that logged a megabyte every few milliseconds, and a client of the DevTools protocol that stood still: Crane had 3 GB after 18 seconds (GitHub #1872). Browser.close and SIGTERM did not end it either, for the server's stop waited for the thread that writes, and that thread stood in `send()`. Chrome has 256 MB of room for a WebSocket's client and drops without a word what comes after that, answers too; for a pipe's client it has no limit.

**Fix**: What is right depends on who wanted the bytes (src/devtools/outbound.zig):
1. What the client asked for, its answers and a heap snapshot's pieces, always goes out whole: a slow client is no silent one, and there is no more of it than the client wanted. While more than 256 MB wait, its next commands are not read. They stay in the system's buffers and then in the client, which is what a socket's flow control is for.
2. What it is told beside that has no end but the page's. When more than 256 MB of it wait, the connection is over: the memory is let go at once, the client's sessions end, so that no page waits at a breakpoint of its, and the client reads the reason if it reads again. A dropped event or answer would leave it wrong, or waiting, without a word.
3. A stop gives its clients a second, then it cuts the connections. shutdown(2) ends a write that stands on a socket, and does nothing to a pipe: a pipe's writer waits on a wake beside its descriptor, as its reader did already.

**Takeaway**: **Where nobody may wait for the other side, write down how much may lie between the two, what is done with the first byte over it, and how the browser ends while it lies there. Then test it with a client that does nothing.**
