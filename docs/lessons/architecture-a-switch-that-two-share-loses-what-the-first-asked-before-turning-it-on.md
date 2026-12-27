# Architecture: A Switch That Two Share Loses What the First Asked Before Turning It On

**Date**: 2026-12-26
**Lesson**: When a second kind of object may turn a shared switch on, whatever the first kind asked before it did so is asked no more, and nothing says so. Read what stands before each write of the switch, and decide whether it is a rule of the switch or of the one who asks.

**Why**: `young_armed` says that the next young collection asks about an agent's new objects (src/runtime/engines/v8/v8_wrapper.cpp, "YOUNG OBJECTS"). The first object after a collection turned it on, and asked before whether its page has an isolated world: if so, no object was young. Every later object read the switch alone. Then nodes became young as well (GitHub #1417), and a node turns the same switch on with no such question, for it needs none. From there every object behind a node was young in a page with an isolated world, which the file said that none is.

**What Happened**: No test failed, and none could: the state was sound. It came out when a test of something else counted the places where V8 is asked for memory, and five kinds of object had none in such a page, those whose test makes a node first.

**Fix**: The question had no reason of its own. The two wrappers that an object has in two worlds are tied by properties of theirs, and not by what stands beside them. So it went, the file says why, and the random walk over young objects hands them from one world to the other (tests/v8/node650_young_objects_test.zig). Had it had a reason, it would have belonged where the switch is read, for each object, and not where it is turned on.

**Takeaway**: **"Asked once, before the switch is on" holds only while one party turns it on. Give a shared switch a second writer and you have changed the first one's rules.**
