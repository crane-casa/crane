# Testing: An operation that did nothing has passes that rest on that

**Date**: 2026-12-24
**Lesson**: Before an operation that does nothing begins to work, find every web platform test that calls it, in every directory, and run those files with it.

**Why**: A test may call an operation on its way to something else. While the operation does nothing the test passes by it without a word, and what it asks is never asked. The directory that the change is for is not where such a test stands.

**What Happened**: `Selection.modify("move", "forward", "Line")` moved nothing until the caret could go over the lines of the layout. `editing/plaintext-only/insertText.html` calls it between a deletion and a letter ("Moving caret shouldn't cause loosing the style") and passed: the caret had not moved, so the pending style was still there. When the lines came, 24 of its subtests failed. In the same change a mouse that stands still began to hear what comes under it, and the release of the press that opens a select's picker went to an option of the picker, which was picked: four files under `html/semantics/forms/` failed. The change had run the directories that it was for, and the whole comparison of the batch found both.

**Fix**:
1. `grep -rl` the web platform tests for the operation's name and look at each spelling of its arguments (`modify(` with `Line`, `line`, `'line'`). Run every file that is found, before and after.
2. When what is under a pointer can change without a move, go through every default action that asks for it as the button goes up.
3. When such a pass is lost, ask what the browsers do there: the results of wpt.fyi have each subtest's message. Chrome and Safari fail the six cases, so the pass had been one of an operation that did nothing; Firefox passes them, and its rule was the one to build.

**Takeaway**: **A pass that went by an operation that does nothing is a debt: find the operation's callers before you build it.**
