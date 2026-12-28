# Architecture: What a host tells V8 of a script decides whether it is compiled again, and for whom

**Date**: 2026-12-27
**Lesson**: V8 takes a text's compiled form for another script only where the host-defined options are equal, value by value. An address in them turns the cache off; nothing in them about the page shares it between sites.

**Why**: V8 keeps one table of compiled scripts for an isolate (`CompilationCacheTable::LookupScript`). Its key is the text, the URL, the place, the flags and each of the ScriptOrigin's host-defined options, compared with `StrictEquals`. Crane's option was the address of a record that each document made for the import()s in the script, so no two documents ever agreed: every frame and every page load compiled its scripts anew.

**What Happened**: GitHub #1973 had the option say what an import() asks: the base URL and the fetch options. The scripts of a page were then compiled once for all its documents, and for every other site's too: all tabs of a Browser are in one isolate. A page could have timed whether another site's page had run a script. Chrome has no key for this, since it gives each site a process.

**Fix**: A third option names whose scripts may be shared (`engine.HostHooks.scriptPartition`): the origin and the top-level site, as Firefox's key has them. A document of an opaque origin has a symbol of its own, which equals nothing. Tests tell a shared script from another one by its number in the debugger, and count compiles: never by time.

**Takeaway**: **Before you copy a cache of Chrome's, ask what its processes keep apart. In one process the key has to say it.**
