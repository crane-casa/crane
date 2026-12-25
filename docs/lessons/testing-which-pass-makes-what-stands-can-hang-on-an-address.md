# Testing: Which pass makes what stands can hang on an address

**Date**: 2026-12-24
**Lesson**: A test that warms up once and measures the second pass takes for a leak whatever the program makes once and keeps, when the warm-up happened not to make it. What an object asks for can depend on where V8 has put a map, and that is another place in each tree, each build and each process.

**Why**: Crane remembers a page's constructors in a table of 64 places that is found by the address of V8's map (src/runtime/engines/v8/plain_object_wrap.zig `Constructors`). A constructor that it knows makes a TextEncoder with no instance; one that is new to it is made the general way, with one. Two constructors may want the same place, and then the first object of the second is made the general way. A member called on an object with no instance makes the realm's one instance that stands for all of them (stateless_objects.zig), which the realm keeps to its end.

**What Happened**: The sweep that reads every accessor of a thousand objects with their wraps failing (tests/v8/leak2_fresh_result_wrap_failure_test.zig) makes each fixture twice and counts what the second leaves. In most trees the first TextEncoder had no instance, so the realm's instance was made while it warmed up. In one tree the two wanted places met: the first was made the general way, the second pass made the realm's instance, and the sweep said "TextEncoder 1, owned by nobody". It failed there in 3 of 10 runs of a process, in 9 of 11 processes, and never in the tree before or after. The change that was in that tree, and that was suspected first, had nothing to do with it: with it switched off the same tree passed, and with the map's place taken away by hand the test failed without it.

**Fix**: The test counts what stands by design apart (`standing`), and its last line names what it found. The red takes the map's place away, so that it fails each time.

**Takeaway**: **A count of what is left knows what stands: name the objects that the program keeps one of and take them off, whichever pass made them. And before a change is blamed for a test that fails now and then, make the failure certain and switch the change off.**
