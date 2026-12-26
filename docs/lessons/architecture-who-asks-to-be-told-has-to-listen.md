# Architecture: Who asks to be told has to listen, and a default is a case to test

**Date**: 2026-12-25
**Lesson**: A part of the program that asks others for events, or to wait for its answer, owes them a reader for as long as it has asked. Ask when somebody needs it, stop asking when nobody does, and test the program as it starts by default, with nobody there.

**Why**: Asking costs the one who is asked. What is told to a reader who does not read piles up, and who waits for him waits for ever. Neither is seen where it was caused: the page has a worker that never runs, and the browser grows.

**What Happened**: Crane's MCP server is a DevTools client of its own browser. It attached to the browser's page as the browser started, had each of the page's workers wait until it had told them their rules, and asked for the console and the requests. It read what it was told only while a tool ran, because every test, and every agent that was watched, called one tool after the other. `crane <address>` has the server on by default: with no agent there, no worker of its page ever ran, and a page that logs and loads took 40 MB more in half a minute, without end. It was so in the first release. A probe that asked something else found it, because it happened to start Crane the way that a person does.

**Fix**:
1. Attach when the first client says something, let go when the last one has gone. The count of clients is kept where they come and go, in the transport.
2. Between two calls a thread reads what comes, under the lock that a call holds.
3. Nothing waits for the server unless it has something to say to it: workers wait only while there are URL rules.
4. What is kept for a client that is silent has an end in entries and in bytes, and the list says how many have gone.
5. The tests start the browser with its default options, let nobody come, or let a client come and say nothing more. What is asserted is whether a session is attached (`Target.getTargets`), and that the worker asked the site for something.

**Takeaway**: **For each subscription, name who reads it while nothing else happens, and who ends it. Then start the program with no options, connect nothing, and look at what a page can no longer do.**
