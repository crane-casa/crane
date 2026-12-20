# Architecture: A doom between a kept page's store steps and its store finds no page

**Date**: 2026-12-20
**Lesson**: A kept page's owners act at its unload (the store steps suspend its workers and start their hold meters), but the back/forward cache stores the page later in the same navigation. Anything that dooms the page from another thread in between - a worker's hold-budget trip, a Web Lock contention - finds no cache entry and is lost. An eviction request that can come from another thread must either find a page that is already doomable, or be asked again once the page is stored.

**Why**: `dom.bfcache.doomRealms` looks the realm up in the cache's entries, under the cache's lock, on the asking thread. The navigation runs the store steps (unload step 18, `dom.navigables.destroyWindowDocuments`), then makes the next document's realm, and only then calls `storeKeptPage` -> `dom.bfcache.store`. For 0.1 to 2 ms the page's workers are suspended and metered while the page is in no entry. A trip answered then (`takeHoldTrip` -> `evictOwnerPages`) was spent: `doomRealms` returned false, nothing tripped again, and the page was stored and later restored past its budget. A lock contention in that window left its request waiting for as long as the page stayed cached. No browser has this window. Chrome marks the page in the cache and stores its entry in one UI-thread step (`BackForwardCacheImpl::StoreEntry`), and its worker hosts ask `IsInBackForwardCache` on that thread. WebKit suspends the page and adds it in one main-thread step (`BackForwardCache::addIfCacheable`). Firefox posts a worker's eviction to the main thread (`WorkerPrivate::EvictFromBFCache`).

**What Happened**: GitHub #670. crane/bfw2-bfcache-worker-hold-budget.window.html failed about 1 run in 20. A census ring dumped by the failing runs showed two of its port-flood failures in this order:
- the store steps suspend the worker (+3476.4 ms);
- the second 600 KB message trips its meter (+3477.8 ms);
- the loop takes the trip and `doomRealms` finds no page (3 entries, none its realm) (+3477.8 ms);
- the page is stored (+3478.1 ms);
- the page is restored holding 1.2 MB (+4505.9 ms).
In the other run the store came 61 µs after the failed doom. The test's own race (it flooded before the page was cached) is what let the flood land in the window. The same trace showed each kept page's store steps running twice. `destroyWindowDocuments` (and `destroyDocumentsAtBrowserEnd`) listed the navigable, then walked its `collectDescendants`, which lists the navigable first again. Every step happened to be idempotent, so only a count caught it.

**Fix**:
1. `dom.bfcache` gained stored steps (`installStoredStep`), which run for the page's realm and each frame's once `store` has put the page in an entry, with no lock held.
2. Worker and SharedWorker install a step that re-answers the hold budget of every worker the page keeps suspended, through the trip's own path (`WorkerRegistry.pastHoldBudget` -> `evictOwnerPages`, "masked").
3. LockManager installs a step that contends again for every lock a request waits for (`web_locks.Registry.contendWaiting`).
4. Nothing is left to timing. A doom made before the store took the cache's lock before the store's append did, and the bytes that tripped it were charged before that. So the step, run after the append, reads them over the budget. Two dooms of one page are harmless: the first reason stays, and an eviction already queued is not queued again.
5. The doom now carries its reason into the entry. `take` records that reason, where it had recorded every doom as a lock contention's.
6. Reds: tests/html/flake670_bfcache_trip_before_store_test.zig forces each order with a store step of the test's own, installed after the owners' steps, and counts the store steps per kept page (1).

**Takeaway**: **When a decision is split across two steps of one navigation, a request from another thread can land between them: find every cross-thread request that needs the second step's state, and re-ask it when that state appears, or make the state exist before the first step.**
