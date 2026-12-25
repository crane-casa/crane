# Architecture: A dispatcher that names each hook drops a new one in silence

**Date**: 2026-12-24
**Lesson**: A new optional hook of an observer struct was asked for by its caller, set by its listener, and never called: the dispatcher between the two passes each hook on by its name, and nothing says that one is missing.

**Why**: An optional function pointer has a meaning when it is null: "nobody asks". A layer that copies such a struct field by field turns a hook that it does not know into that meaning, so the compiler, the caller and the listener are all content.

**What Happened**: `bypass_service_worker` was added to `fetch.network.observer.Observer` for CDP `Network.setBypassServiceWorker` (GitHub #1001). FetchJob asked it, DevTools' fetch observer had it, and every request of the page still went to its service worker: `src/browser/fetch_dispatch.zig`, which the Browser puts in front of its listener, has one line and one function for each hook, and had none for this one. Its own words are that it passes every call on.

**Fix**:
1. Pass the hook on, as the others.
2. Test the dispatcher by reflection, not hook by hook: set every optional field of the listener to something, and ask that every field of what the dispatcher gives is set (fetch_dispatch.zig, "every hook that a listener has is passed on"). The next hook that is forgotten fails there, with its name.

**Takeaway**: **A layer that forwards a struct of optional hooks needs one test over all of the struct's fields: a null hook means "nobody asks", so a forgotten one is no error anywhere.**
