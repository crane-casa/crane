# Architecture: Two impls that mirror each other's state break when one moves

**Date**: 2026-12-22
**Lesson**: A struct in one impl that repeats the first fields of another's private state is a cast the compiler cannot check. Put the state both need in one module that both import, or call a hook its owner installs.

**Why**: An impl may name no other impl, so two that write in each other had each declared the other's `InternalState` again and cast to its own copy. The two copies agree only while nobody edits either.

**What Happened**: URL and URLSearchParams update each other (URL 6.2, "update steps"): each impl held a copy of the other's private struct. GitHub #621 keeps a url as one text with the places of its parts, which moves the fields of URL's state. Nothing in the build says that the other's copy has to follow: a `params.set()` would have written through the old layout.

**Fix**: The steps the two run on each other are functions of src/dom/url_query.zig, each installed by the impl whose state it writes, and each impl reads the other's state by nothing at all.

**Takeaway**: **Search for the other side before you change an impl's private state: `grep -n "InternalState = " src/webidl/impls` finds the mirrors; a mirror is replaced by a hook, never by a second edit.**
