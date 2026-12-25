# Workflow: An output drawn anew drops what other files say of it; grep for them first

**Date**: 2026-12-24
**Lesson**: When a page, a report or a log is written anew, every sentence elsewhere that says what it shows is a requirement. Find them before the old one goes, and hold each with a test or take it out.

**Why**: The new output's tests are written with it. They check what was thought of then, and nothing that was forgotten.

**What Happened**: The performance page was drawn anew (GitHub #1057). The old one marked the rounds on either side of a changed
machine. The new one did not, with every test green. The daily check went on printing "the page marks the band", and
docs/performance.md said so twice. So the step of the day on which the kernel changed stood in the chart as Crane's own. It
was found by accident, while the check called a mere restart another machine (GitHub #1188).

**Fix**:
1. Before the old writer goes, grep the docs, the tools and the pool's scripts for the output's name and for "the page".
2. Keep each thing said, with a test of the new output, or remove the sentence in the same commit.
3. Name in the merge message what was dropped on purpose.

**Takeaway**: **What other files say of an output is its specification; a rewrite with only its own tests is checked against itself.**
