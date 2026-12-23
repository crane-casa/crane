# Testing: a history rule is checked against whole histories, replayed from the start

**Date**: 2026-12-23
**Lesson**: Code that edits a joint session history in place is checked against a model that keeps every step's whole page, over random sequences of the operations, before the page tests are believed.

**Why**: A session history has one list of entries and many readers: which entry a navigable shows at a step, which steps are used, who holds a step's record, what a removed document leaves. A rule for one operation looks right for the histories one thinks of, and is wrong for a sequence of three operations that nobody writes down as a test.

**What Happened**: The frames of a page loaded again take up the steps of its earlier document's frames, and a replace takes one step alone (GitHub #449, #470). The cases written by hand passed while the design had three mistakes: "a later step" had been read as "a step with a greater number", where only a step that shows the frame's own document counts; an entry whose step went was dropped, where it lives on at the next step that shows it; and the browser's record of a step went with the entry that carried it, where it belongs to the step.

**Fix**: The model is a list of pages: for each step, the whole tree as it is shown there. Push, replace, reload, a frame's navigation, a frame that script adds, traversal, crash and restore are each a few lines on it. A test (tests/html/navigation/str652_nested_histories_test.zig, the last one) runs the same random operations on the history and on the model, and compares every step of every frame after each. The same model beside a port of the history to a small script ran 150,000 histories and needed no build: the three mistakes were found and the rules settled there, and then written in Zig.

**Takeaway**: **Write the slow, obvious model of what the reader sees, and let random sequences compare it with the clever one. A rule that is hard to say for all sequences is a rule that has a counterexample.**
