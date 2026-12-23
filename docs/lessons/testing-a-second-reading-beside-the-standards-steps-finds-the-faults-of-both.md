# Testing: a second reading beside the standard's steps finds the faults of both

**Date**: 2026-12-23
**Lesson**: Where a short way answers for an algorithm of many states, run both over generated inputs and compare the whole result; and read
each difference as a fault of either.

**Why**: The state machine that follows a standard step by step looks like the reference. It is code too: its tests are the inputs somebody
thought of, and WPT's files hold one construct at a time, seldom two together.

**What Happened**: #829 gave the URL parser a pass by a table for what pages write, with the state machine kept for the rest. A test puts
12,000 URLs and references together from lists of beginnings, hosts, ports, segments, queries and fragments, each list with a few odd ones,
against every kind of base URL, and compares the two records field by field; a Debug build does the same for every URL any other test parses.
One difference it showed was the
state machine's: "data:é ?x" has to have its last space encoded ("append "%20" to url's path"), and the state machine did so only in a path of
ASCII, because it wrote other text in a branch of its own. WPT's urltestdata.json and setters_tests.json have a space before a "?" or a "#"
twelve times, each time in a path of ASCII, so Crane passed them all with that fault.

**Fix**:
1. The short way decides by looking alone and answers "not mine" (null) for everything it has no rule for; nothing of it is kept then.
2. Make the inputs of lists of parts, with the odd ones among the plain, not of random bytes: most random bytes are one refusal.
3. Compare all that the result holds - the text, every offset, each flag - not only what it serializes to.
4. Count how many inputs the short way took, and assert that it is most of them: a pass that always says "not mine" passes every comparison.
5. At a difference, read the standard before you change either side.

**Takeaway**: **Two readings of one algorithm, compared over generated inputs, test each other; the slow one can be the one that is wrong.**
