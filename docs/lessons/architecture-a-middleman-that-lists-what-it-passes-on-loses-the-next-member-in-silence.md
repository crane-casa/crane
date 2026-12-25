# Architecture: A Middleman That Lists What It Passes On Loses The Next Member In Silence

**Date**: 2026-12-25
**Lesson**: Code that stands between a set of hooks and its listener, and passes on each hook that it knows, has to walk the hooks and refuse to compile for one that it does not know.

**Why**: The members of such a set are optional, so one that nobody sets is a legal answer: "nobody listens". A middleman that was written before the member has exactly that answer for it. Nothing fails, no log has a line, and the two ends are both right.

**What Happened**: `fetch.network.observer.Observer` got a member for WebSockets, `web_socket`, for DevTools (GitHub #1300). The socket called it and DevTools set it, and no client heard anything: the Browser's own dispatcher (src/browser/fetch_dispatch.zig) holds the observer's slot, and its `observer()` named eleven members in eleven `if` lines.

**Fix**: The dispatcher has a table of the calls that it passes on, and a loop over `@typeInfo(Observer)` that takes each member from the table and is a compile error, with the member's name, for one that is in neither the table nor the list of the four calls that the dispatcher needs itself.

**Takeaway**: **Where a struct of optional hooks is copied, wrapped or merged by hand, walk its fields at compile time and make a forgotten one an error.** The same holds for a `clone()` and for a table of defaults.
