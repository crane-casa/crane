# Testing: Whom you end may be gone before your call returns

**Date**: 2026-12-25
**Lesson**: A call that ends or wakes another thread's object is still using that object when the other thread has already heard of it. Whoever calls must keep it alive until the call has returned.

**Why**: `engine.killAgent` marks the agent as ended, wakes it if it waits, and then asks V8 to end its script, each from the caller's thread. Between the first step and the last the agent's own thread may run: its script ends, and its owner destroys the agent. The protocol says so ("while the caller keeps `agent` alive"), and the Browser holds a lock for it that its agent's end takes as well (BrowserHost.ScriptAbort). A test that hands the agent from one thread to the other has nothing of that unless it is written down.

**What Happened**: The test of an agent that its host ends in the middle of a wait (GitHub #1243) ran green with all processors and in 130 runs on Linux. On two processors, beside a compile, 5 runs of 60 hung until the launcher's limit. The main thread had just been put aside by the wake that it gave; the agent's thread ended the agent; then the main thread went into `Isolate::TerminateExecution` of an isolate that was gone, and spun in the lock of freed memory. The hang had no thread that looked guilty: the agent's was gone, and the main one slept 17,000 times a second (`voluntary_ctxt_switches` in /proc/<pid>/status), which is what an absl::Mutex does that never comes free.

**Fix**: A second flag beside "it is made": the agent's thread waits for `host_done` before it destroys the agent, and the caller sets that after its call has returned.

```zig
defer agent.deinit();
defer Shared.waitFor(&shared.host_done);
```

**Takeaway**: **In a test of threads write down who may destroy the object, and what has to be over before that: "it has ended" is not "nobody is in it".** Run each new one some sixty times on two processors that others use too (`taskset -c 6,7`), and look at how long a run takes. A hang that ends at a limit reads like a slow test.
