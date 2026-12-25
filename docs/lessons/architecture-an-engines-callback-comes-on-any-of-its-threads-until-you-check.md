# Architecture: An engine's callback comes on any of its threads until you check

**Date**: 2026-12-24
**Lesson**: V8 calls an isolate's NearHeapLimitCallback on the threads of its compilers too, and its own bookkeeping around the call belongs to the isolate's thread. Check the thread in every callback whose answer or side effects assume it.

**Why**: "The callback runs on the agent's own thread" stood in the header of memory_limit.zig as a fact, and nothing asked. V8's documentation says nothing of a thread. Code objects of Maglev and Sparkplug are allocated on the heap by the thread that compiled them, and at the heap's limit that thread asks for the limit's callback like any other.

**What Happened**: GitHub #1231: the process ended in one of a thousand runs that reached an agent's limit, by a wrong count of its open handle scopes or because V8 found no room for a compile thread's object while the agent's thread was parked.

**Fix**: V8 starts with `--no-maglev-build-code-on-background --no-maglev-deopt-data-on-background --no-concurrent-sparkplug` (snapshot_loader.zig), so that no compile thread allocates on an agent's heap, and `Callback.call` asserts its thread in Debug builds.

**Takeaway**: **A sentence about the thread of a callback is a guess until an assertion says it. Write the assertion with the sentence.**
