# Architecture: An end that is told before its beginning is lost

**Date**: 2026-12-24
**Lesson**: Two events about one thing that two threads tell can reach the client in either order, and a client that has not heard of the beginning throws the end away. Tell the beginning where nothing can overtake it: on the thread that makes the thing, before the other thread exists.

**Why**: A DevTools client keeps a table of the requests it was told of. Playwright looks an end up by the request's id and returns when it finds none (`_onLoadingFinished`, `_onLoadingFailed` in its crNetworkManager). The request that comes after it is in flight for good, and `networkidle` never comes. A connection's queue keeps the order in which things are put in it, and no more.

**What Happened**: Playwright's `page.goto(url, { waitUntil: 'networkidle' })` timed out on every page that starts a worker (GitHub #1233): the page's session heard of the request for the worker's script, and nobody heard of its end. The obvious repair is to tell the end on the worker's session. But the page's session heard of the request in a task that the worker's thread sent to the page's loop. A page that goes on computing for 300 ms after `new Worker()` runs that task last, and by then the script is in, the client has attached to the worker and has been told of the end. The repair would have passed every test of a small page and hung on the large ones.

**Fix**: The page's thread tells its own sessions of the request and draws the id of the worker's target, as the last thing before the worker's thread starts (src/html/worker_host.zig `tellOfScript`, src/devtools/worker_fetch_observer.zig `scriptAsked`). Chrome's browser process tells it in the same place. The end goes out from the worker's thread, on the worker's session, or on the owner's when the worker never gets as far as its script.

**Takeaway**: **For each pair of events that a client puts together, ask which thread tells each, and what each waits for. If the first can wait for something that the second does not, move the first, not the second. And everything that is told of a beginning is told of an end, on some session, also when the thing in between is ended early.**
