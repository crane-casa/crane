# Workflow: A list against one browser hides what the others win

**Date**: 2026-12-26
**Lesson**: Where Crane is compared, ask every major browser in every test, show each one's own count beside Crane's, and let a test read the finished page for a sentence that names one of them alone.

**Why**: "Where Crane is slower than Chrome" reads like the list of our weak places. It is the list of Chrome's strong ones. A test that another browser wins is not on it, and nothing on the page says that something is missing. A total hides the same thing in another way: a browser that is ahead in most tests can be far behind in the sum.

**What Happened**: The performance page had such a section, and a filter and an order of the same kind, beside charts that showed five browsers fairly (GitHub #1639, after the user had asked for fair comparisons more than once). When both browsers were asked, Crane was behind in 71 of 380 tests, and in 32 of these only Firefox was ahead: five of the eight widest gaps were new to us. Safari stood on the page as four totals, 3.11 seconds for Crane and 7.74 for Safari. Test by test that Crane was slower in 66 of 101. The week's round that would have told us had failed six days before, because a Safari was open on that Mac, and its only sign was an alert at 5 AM on a Sunday.

**Fix**:
1. One list of the major browsers in the program (`tools/perf_bench/linux_report.zig` `majors`), used by every place that compares. No place names a browser of its own.
2. The same count for each of them, not for Crane alone: Chrome was behind one of the other two in 351 tests, Firefox in 338.
3. A test makes the page with everything on it that it can say, walks over its headings, sentences, labels, rows and head, and fails on one that names Chrome without Firefox. It found a sentence that nobody had on the list.
4. What cannot run in a round (Safari on Linux) is named at the page's top as not measured, with a link to where it is.
5. A round that needs a condition on its host asks for it a day before, at an hour when somebody reads it.

**Takeaway**: **"Better than X" is no measure of where we stand. Count where any of them is ahead, show all of them the same count, and let a test hold the page to it.**
