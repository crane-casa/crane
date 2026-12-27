# Testing: A reader of a format is held to another reader over every file there is

**Date**: 2026-12-26
**Lesson**: Where a format has a second reader, let it write down what it finds in every real file you can get, by sums and hashes, and compare all of them in one test; what the chosen files of a test prove is that they were chosen well.

**Why**: A binary format has many ways to say the same, and each program that writes files uses a few of them. The files of a test suite come from the same few programs, and are cut to be small. What a new reader does wrong shows in the files of the others.

**What Happened**: The widths of the letters of a page's own font are read from eight tables of the file (GitHub #514). Nine fonts of web-platform-tests, with numbers from fontTools, passed. The start pages of 43 sites brought 181 files, from fifteen foundries' tools. A script of eighty lines made fontTools say for each of them the advances at three places of its axes, the kerning of its European, Greek and Cyrillic letters and its ligatures: count, sum and hash of each, 70 KB of a Zig test. It took four seconds to run and said at once that all 543 lists of advances were right, those of the four fonts without `HVAR` among them, and that 45 lists of pairs were not: the counts and sums were the same, and the order was mine, in the script. So it judged the script as well as the reader. The same list then judged a second reader of the pairs, written for speed, without another thought.

The files are other people's, so they stay out of the repository. The list of the fonts of web-platform-tests is made by the same script, and its small ones are the committed test.

**Fix**:

1. For each file: what the other reader finds, as count, sum and a hash in a fixed order. The three together tell a wrong value from a missing one and from another order.
2. All differences are printed, not the first: the pattern in the list of names is the finding ("every one that has Greek").
3. Where your reader leaves something out on purpose (a limit in bytes), the list has both numbers, and says which one it found.
4. The same files, cut and changed, are the campaign for what no reader may do with a damaged one.

**Takeaway**: **Ask the other reader about everything you have, once, instead of about something, well chosen.** It is less work to write, and it is what you need when you change the reader the next time.
