# Workflow: Ask a browser for every pair at once, and hold a small model of the rules to the answer

**Date**: 2026-12-24
**Lesson**: Where behaviour is a table - which two characters a line may end between - one page that asks for all pairs says in seconds what every browser does, and a model of the rules in a script finds the differences before anything is compiled.

**Why**: A specification gives rules, a browser has tables and exceptions, and a handful of examples shows neither where the two part nor how often. Reading a browser's table is slow, and under its licence nothing of it may be taken.

**What Happened**: For GitHub #1209 a page put each of 208 characters behind each other one, in four surroundings, into a box without width, and wrote down whether a line ended between them: 173,056 answers, in Chrome 160 in 3 seconds and in Firefox 162 in 5. UAX #14 was written as 100 lines of a script first and held to Unicode's own test file (19,346 lines). The differences between the model and the browsers, counted by the classes of the two characters, were a list of a dozen decisions, most of which one sentence of CSS Text explains; each was made once, with its reason. The module in Zig came last. It had one mistake, which the test file showed in its first run.

**Fix**: For behaviour that is a function of few inputs: make the page that asks for all of them, keep the browsers' answers as files, write the model, and compare by class and not by example. Then the port, held to the standard's own test data and to the model's lines.

**Takeaway**: **Count a table, do not sample it: all pairs in one page, the differences by class, and a model before the port.**
