# Testing: A test that uses "any member" for its side effect names the one member that will lose it

**Date**: 2026-12-21
**Lesson**: A test that needs a binding's return to script (the engine is told the DOM's memory figure there) wrote `void document.body;`, the shortest member there is. The shortest members are the first ones a performance change answers without the machinery the test was after. Such a call goes through a named constant that says what it is for, on a member that must keep the machinery.

**Why**: The side effect belongs to the DOM algorithm around the member, not to the member. `document.body` reads two words of the document; since GitHub #621 it is answered from the node alone, with no algorithm, no roots and no safe point. Nothing the test is about changed, and three assertions failed.

**What Happened**: READY 1's first whole run of tests/html failed three tests of the memory figure (dm2_dying_figure, dm2_dying_trees; "the engine's external count fell 0 B"). They look like a regression of the figure; the word they share is `document.body`. They now run `a_binding_exit`, a constant whose comment says a direct member is no safe point.

**Fix**:
1. Name the call for what it does in the test (`a_binding_exit`), once per file, with the reason the member was chosen.
2. When a member is moved to a shorter path, grep the tests for scripts that call it and use nothing it returns.
3. Before blaming the change for a figure, look at how the test makes the moment it reads the figure at.

**Takeaway**: **If a test wants a side effect, it must name the thing that owns the side effect. The convenient member is the one the next optimization takes it from.**
