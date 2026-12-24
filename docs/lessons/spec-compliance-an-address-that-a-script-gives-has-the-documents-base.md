# Spec Compliance: An address that a script gives has the document's base: ask one function for it

**Date**: 2026-12-23
**Lesson**: A document has three things that look like one: its URL, its base URL and its origin. An algorithm names the one it means, and each has one function that answers it for a page and for a worker.

**Why**: On nearly every page the three agree, so code that takes the wrong one works, and so does its test. They part with a `<base>` element, and in a document with no address of its own (`srcdoc`, `about:blank`), where the URL has no host and the origin is the creator's.

**What Happened**: `navigator.serviceWorker.register()`, `getRegistration()` and `cookies.subscribe()` read "relevant settings object's API base URL" and "client's origin" and took both from the creation URL (GitHub #1022). With `<base href="/app/">` the script was asked for in the wrong folder. Repaired by the base URL alone, a `srcdoc` frame failed with a SecurityError: its URL is `about:srcdoc`, whose origin is opaque, while the frame has its parent's.

**Fix**: `dom.global_settings.apiBaseUrl(realm)` answers the API base URL in every kind of global, and the client's own origin is compared, never the origin of its URL. The tests ask from a page with a `<base>`, from a `srcdoc` frame and from a sandboxed one, whose origin is opaque.

**Takeaway**: **Where an algorithm says base URL, URL or origin, take the function of that name. Test it on a page with a `<base>` and in a frame with no address.**
