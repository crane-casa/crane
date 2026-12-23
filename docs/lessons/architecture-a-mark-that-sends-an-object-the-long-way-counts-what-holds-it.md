# Architecture: A mark that sends an object the long way counts what holds it

**Date**: 2026-12-23
**Lesson**: A mark that is set when something takes hold of an object, and that nobody can take off, makes the object pay for a guest that has left.

**Why**: A mark of one bit says "somebody was here". The one who leaves cannot clear it, for another may be there still, so it stays.

**What Happened**: `observe()` of an IntersectionObserver or a ResizeObserver marked its element, so that the element's end tells the observers. `unobserve()` left the mark. From then on the element was let go step by step, through the queue of what has to be torn down: 3,700 of the 5,970 instructions that a new element took to be observed and no longer observed (GitHub #968). A page that watches each row of a list once, as lazy loaders do, paid that for every row.

**Fix**: The mark is a count of three bits that saturates (`NodeBase.TracesHeld.observed`): one up at each observe, one down at each unobserve, and nobody at zero. An element that seven observers had at once stays at the top and goes the long way, which is right and only slower.

**Takeaway**: **Before you put a mark on an object, name who takes it off. A small count that saturates has a way back where a bit has none.**
