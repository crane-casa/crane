# Architecture: Two objects that have each other need one weak handle

**Date**: 2026-12-24
**Lesson**: V8 makes room for its handles in blocks and gives none back before the isolate ends. Where two engine objects belong together, let each have the other in a field: the collector then finds both dead or neither, and one weak handle says when.

**Why**: What a handle costs is not its four words while it is there. It is the most that there ever were at once, for as long as the page's isolate lives. And how many there are at once is not decided by the code that makes them, but by when the next collection comes.

**What Happened**: An observable array (`document.adoptedStyleSheets`) had a weak handle of its Proxy and one of the Proxy's handler (GitHub #1138). A change made each array leave less garbage. So the young collections came later, 87,000 arrays waited for one where 54,000 had, and a page that had dropped all of them held 1.7 MB more than before: 704 blocks of handles for 446. Every other figure of that page had gone down.

**Fix**:

1. The handler has its Proxy in an internal field. The Proxy has its handler anyway, so the two are a cycle inside the heap, which is nothing to a tracing collector.
2. The adapter keeps one weak handle, the handler's, and one callback of it does what two did.
3. Nobody is lent the Proxy's handle any more: who keeps the value gets a hold of its own, and the getter reads the field into the call's return slot with no handle at all.
4. A test counts V8's own handles for 1,000 arrays (`v8_Debug_GlobalHandleCounter`).

The page holds 16.8 MB after a collection now, for 18.1 (nine launches a side). That is 0.3 MB above the build before the arrays left less garbage, and none of it is handles: both have 112 blocks of them. It is pages of malloc's that a few live blocks keep.

The old pair also gave two answers to one question. A DevTools client that had the handler had an array that answered, while the array's owner had been told that it was gone.

**Takeaway**: **Count the handles that an object takes, not only its bytes, and count them at the page's peak. Of two objects that live and die together, one handle is enough once each has the other in a field.**
