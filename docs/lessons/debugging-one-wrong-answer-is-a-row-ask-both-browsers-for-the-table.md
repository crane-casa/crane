# Debugging: One wrong answer is a row: ask both browsers for the table

**Date**: 2026-12-25
**Lesson**: When one case of "who is told of what" is wrong, write one page with every case - each kind of value, each way that the code comes to run, each world, each worker - and compare the two answers line by line, before you repair the one that you met.

**Why**: Such a step is written once in the specification and many times in an engine. The cases that share the mistake look like other subjects (an observer, an idle period, a canvas), so no search for the first symptom finds them, and each would come back later as an issue of its own.

**What Happened**: A recorded news site gave a DevTools client 30 exceptions with the value undefined. That was one row: a ResizeObserver's loop is an `error` event and no exception of a script (GH #1338). The probe for it cost ten minutes, and asking the rest with the same page cost ten more:
1. Fourteen thrown values: a text, a number, undefined, null and a plain object reached the client without a value or a stack; an Error, a rejection and `reportError('text')` were right (GH #1352).
2. Thirteen ways for a callback to run in an isolated world: a timer, a listener, a microtask and a frame were right, and six told the page's listeners what the client's own script had thrown (GH #1353).
3. Four kinds of worker: an error of one came to the page's session without its value, a rejection to nobody (GH #1258 has the table).

The second had nineteen copies of one function behind it, of which seven had the realm that threw. The first needed a new field in the same record, which would have been nineteen edits.

**Fix**:
1. Write the page so that every case says its own name in what it throws, and print one line per case.
2. Run it in the reference browser first: its output is the test's expectation, word for word.
3. Look at which rows are right too: what they do differently from the wrong ones is the cause (here: they passed `.realm`).
4. Repair where all rows meet. If they meet nowhere, make that place first, in a commit of its own.

**Takeaway**: **A symptom is one row of a table that nobody has written down: write it down in both browsers, and repair the column.**
