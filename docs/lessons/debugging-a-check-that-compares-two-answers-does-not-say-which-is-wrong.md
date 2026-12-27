# Debugging: A Check That Compares Two Answers Does Not Say Which One Is Wrong

**Date**: 2026-12-27
**Lesson**: A debug check that holds a kept answer to a new one says that they differ. The new one was wrong here. Print both before you look for the change that nobody was told of.

**Why**: The check's text was "a generated text is another one, and the count of before was kept". It names the fault that it was written for, a change that was missed, and so it sends whoever reads it to look for one.

**What Happened**: A search on saved pages ended once in this check. An hour went into who may have changed something without a word. That found a real fault of that kind, with a test of its own - and the search ended as before with it repaired. With both texts, the marks of each element and the last eighty changes printed, one run showed it: every mark was right, the kept count was right, and the new count was wrong. It went through an element that the kept count passed by, whose contents are skipped and which has no box (`display: contents`), and its containment ended with a box that was not there.
The search's seed had not brought the finding again in 64 runs either, and that was taken for a matter of time. It was asked for without the search's settings, which are a part of the seed: with them it came in 13 of 24 runs.

**Fix**:
1. Run a seed with everything that the search gave it: its environment as well as its arguments (`/proc/<pid>/environ` of a run that goes on).
2. Before any theory, let the check print both answers, where each stands and what led to them, and read which one is right by the specification.
3. A fault found on the way gets its own test and its own repair. Then the first finding is asked for again, as often as before.

**Takeaway**: **When two answers differ, ask first which one is right. The name of a check is a guess of the one who wrote it.**
