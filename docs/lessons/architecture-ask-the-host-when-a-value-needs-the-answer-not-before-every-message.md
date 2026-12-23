# Architecture: Ask the host when a value needs the answer, not before every message

**Date**: 2026-12-22
**Lesson**: An option that is a value has to be worked out before the call, whether the call uses it or not. If only a rare input needs it and it costs something to know, pass who to ask instead.

**Why**: The cost is hidden at the call: a field in a struct looks free. What fills it may walk a document, build a string and hash it.

**What Happened**: A structured serialization was given its realm's agent cluster and whether the realm may share memory, in its options. Only a SharedArrayBuffer and a WebAssembly.Module are bound to a cluster (HTML StructuredSerializeInternal; WebAssembly Web API section 3). The host answered from the document's origin: a copy of the origin's text, its site, a hash. It was asked as a message was written and again as it was read, about 4,000 of the 80,000 instructions of a MessageChannel's round trip, and the same for a worker's messages, structuredClone and a window's (GitHub #851).

**Fix**: The options carry a function and its data (`ffi.RealmSharingAsk`). V8's delegates call it when they meet the first value that needs the answer and keep what it says for the rest of the message (`AskedSharing` in v8_wrapper.cpp). The function runs no script and allocates nothing of V8's, because V8 reads a message with script disallowed. The tests count what the host is asked: nothing for a message of anything else, once on each side for one with any number of the two; what it decides is pinned by the tests that were there.

**Takeaway**: **When an option costs more to work out than a load, look at who reads it. If most calls do not, make it a question. The test of such a change is a count of the questions, not a time.**
