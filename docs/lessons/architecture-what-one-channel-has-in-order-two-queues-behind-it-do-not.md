# Architecture: What one channel has in order, two queues behind it do not

**Date**: 2026-12-27
**Lesson**: Two words of another process come over one channel in the order in which they were said. Where each then goes to the page's thread by a queue of its own, the page may hear the second first. Whoever acts on the second has to take the first with it.

**Why**: The thread that reads the channel hands each message to its service, and each service has its own way on: a task for the page's loop, a list that the network's pump looks through, a listener's record. The loop takes from these by its own rules, a navigation's answer before all tasks. The same holds the other way: what a page collects until its task ends (its localStorage writes) is said after what it says at once (a request, a message, a lock).

**What Happened**: GitHub #691, four times on one day, each a web platform test that failed now and then with a process for each page and never in one:
- `cookieStore.set()` resolved before the change event of its own cookie.
- A `BroadcastChannel` message, and the next holder of a Web Lock, came before the localStorage writes that they spoke of.
- A cookie that the page had just set was not there for the test runner's own command, which read the browser's jar beside the channel.
- `Clear-Site-Data` had cleared the storage, and the document that heard the answer read what was gone: 15 of 200 reads in the test.

**Fix**: Not a lock and not a wait, but a `catchUp` at the place that acts:
1. Keep what was heard and not yet acted on in a list of its own, under a lock. The posted task takes the whole list, and so does `catchUp()`; whoever comes second finds it empty (dom/storage_events.zig `Relay`, dom/cookie_change_listeners.zig).
2. Call it where the later word is acted on: where the promise is resolved, where the response is read.
3. For what the page says: flush what it has collected before the message that speaks of it (dom/storage_checkpoint.zig `flushBeforeTelling`), a request too.
4. Test it with a loop of a few hundred rounds in one page; one round shows it once in many runs.

**Takeaway**: **For every pair of words that a page can compare, ask by which queue each reaches its thread. Where they are two, the one that acts takes the other's list along.**
