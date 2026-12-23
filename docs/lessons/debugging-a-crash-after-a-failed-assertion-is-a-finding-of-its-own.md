# Debugging: A crash after a failed assertion is a finding of its own

**Date**: 2026-12-23
**Lesson**: When a test fails and then crashes on its way out, read both: the way out is a path of the product.

**Why**: A test that returns early leaves the product in a state no passing run leaves it in - a page paused, a command half done - and then closes everything. A user's client that crashes or is closed does the same.

**What Happened**: Lane node650 (GitHub #843, #890). A test stepped a debugger through three lines and asked each paused frame for its `url`. V8 fills in none, so the first assertion failed, the harness detached its session, and the process ended with a segmentation fault at 0xdddddddddddddded. The report said "crash", three times, and named a line of the inspector's adapter. The assertion was wrong. The crash was right: a client that goes away while the page is paused inside its own Runtime.evaluate is detached inside the pause, its session was freed, and the command returned into it. That was in the shipped code, reading freed memory in silence. V8's header says it: "Embedders should not deconstruct V8 sessions while the nested run loop is running", and has `connectShared` for it.

**Fix**:
1. Take the early way out out of the test (an `errdefer` that resumes the page), so that the assertion says what failed.
2. Keep what the early way out did as a test of its own, with the client leaving on purpose.
3. Look for the same shape around it: whatever runs a nested loop - a pause, a dialog, a synchronous request - may free the object whose method called it. Take from that object what the rest of the method needs before the loop, or keep the object until the call is over.

**Takeaway**: **A failed test that also crashes has found two things. Repair the assertion, then ask who else can leave at that moment.**
