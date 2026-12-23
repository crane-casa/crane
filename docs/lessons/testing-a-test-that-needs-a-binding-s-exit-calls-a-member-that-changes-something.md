# Testing: A test that needs a binding's exit calls a member that changes something

**Date**: 2026-12-22
**Lesson**: When a test uses "any call into the DOM" for a side effect of the call itself - the safe point at a binding's return, a report to the engine, a queue that runs - the call must be one that writes: a read is the first thing a binding learns to answer without any of it.

**Why**: `document.body`, `document.hasFocus()` and `event.timeStamp` ran the whole path of a DOM operation when those tests were written: an algorithm entered and left, finalizers run on the way out. Each became a direct member (src/runtime/engines/v8/direct_members.zig): it answers from the object and returns. The tests were about the exit, and nothing in them said which calls have one.

**What Happened**: GitHub #621 moved these members in several rounds. After the first three, the failing tests of finalizers and of memory reports, in `tests/v8` and `tests/html`, were given another getter: `hasFocus()` for `document.body`, `isEqualNode(null)` for `nodeType`, `timeStamp` for `type`. The next round made each of those direct too. The last one uses calls that change something, `document.normalize()` and `kept.cancelBubble = false`, and names the call (`a_binding_exit`) with the reason beside it.

**Takeaway**: **A test that relies on what a call does besides its answer names that call once, says why it has the effect, and picks one that writes.**
