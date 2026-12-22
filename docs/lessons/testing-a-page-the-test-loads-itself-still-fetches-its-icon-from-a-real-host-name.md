# Testing: A page whose markup the test loads itself still fetches its icon, from whatever host its URL names

**Date**: 2026-12-21
**Lesson**: A test that gives a page an http://<name>.test/ URL and loads the markup itself makes no page request, but the engine still fetches the page's default /favicon.ico after its load, so the name goes to the machine's resolver. Answer the names tests use inside the test platform, and count the lookups that leave it instead of timing them.

**Why**: A Browser's virtual clock moves only while no fetch is in flight (EventLoop.fastForwardToNextWakeUp). A lookup normally ends in milliseconds, so the icon's fetch is gone before the test waits for a timer. When the lookup takes longer than the wait, the fetch stays in flight, the clock stands still, and a page timer never comes due. The test then fails on a wait that names neither the fetch nor the network.

**What Happened**: GH #734. In one Linux gate two tests of the documents' 10 s attribute caches ended in error.TimedOut after 13.8 s, and each passed alone. The tree differed from one that had just passed by one assignment, which suggested the assignment.
- Running the tests over and over showed nothing: 11,088 runs of the two files under load and 11 whole runs of the html suite all passed.
- Printing what the event loop was waiting for, at the timeout, named it: one fetch in flight, the clock at its start value, the timer 10,001 ms ahead.
- Holding getaddrinfo for that one name for 20 s failed 12 of the two files' 21 tests, both of the gate's among them, after 13.5 s.
- That a lookup was slow during the gate is inferred: nothing on the machine records it.

**Fix**:
1. The testing platform defines the test executable's getaddrinfo (src/platform/adapters/testing/host_lookup.c). A test with a resolver stub of its own puts it in front (`setResolver`, tests/fetch/dns1_resolver_test.zig); why it is not a weak definition: testing-a-weak-definition-does-not-beat-a-system-librarys-on-macos.md. A name under .test is answered "no such host" at once; every other name goes on to the C library.
2. The test counts lookups: the page did ask for its host, and the machine's resolver was asked for none (tests/html/dns734_test_names_test.zig). A timed test passes on every machine whose DNS is fast.

**Takeaway**: **A repeated run measures how often an outside condition happens, not whether the code depends on it. When a wait fails once and never again, print what it was waiting for, then hold that one thing.**
