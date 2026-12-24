# Workflow: A table for what shows today is short tomorrow

**Date**: 2026-12-24
**Lesson**: Where a generated page picks what it shows, a hand-kept table behind it covers everything that can be picked, and a check asks for the line that is missing.

**Why**: The performance page names single tests in plain words where it lists the widest gaps and the biggest changes. The
lists are picked from about 450 rows by a rule, and the rule picks others as soon as the numbers move.

**What Happened**: The page was asked for with words for "the tests that can appear in the two lists today", and got them: 54.
It passed every comparison with its model, since the model was the same day's. The next round was its first real one: six of the
eight charts under "What changed" and one of the widest gaps stood under bare names such as `dom.class-on-off-used` (GitHub
#1161). The check that came with the table looked one way only: it named words whose test was gone, and not tests without words.

**Fix**: Words for every row a round can have. Most of the work is not writing: 379 tests and 73 rows of pages need 310 lines
and 72 short names, because a test that is another's work in another page (`-small`, `-large`, `-used`) takes the other's words
and the page's. `perf_bench check-suite` names a row without words, so whoever adds a test is asked for them by the gate that
he runs anyway, and no two tests may have the same words.

**Takeaway**: **Ask of a table that a page reads: what will it be asked for tomorrow? If a rule picks, cover all it can pick from, derive what repeats, and let the check look both ways.**
