# Debugging: Slow rows of a build with an aged profile are the profile's

**Date**: 2026-12-26
**Lesson**: Before you look for the change that made a row slower, ask how much of its counted profile the build could use, and count the row in builds of both days without a profile. If the instructions are the same there, no change did it.

**Why**: The release is optimized with a count of how often each part of the code runs. A function that has changed since the counting has no counts and is compiled as if it never ran much. So each merge makes the functions that it touches slower until the next recording, and the hot ones are touched the most. The figures say "regression", and they point at the very functions that the merges touched, which makes the wrong answer look right.

**What Happened**: The daily performance round of December 26 raised an alert: 60 rows over their bars, 65 with over 5 percent more CPU cycles than the day before (GitHub #1703). The build's own report, beside the binary, said that 80.5 percent of a profile one day old still fitted, and named the ten functions that had lost the most counts; nearly all of them belonged to the slow groups. Nobody was told, because the warning came below 75. The same commit with a fresh profile took 3.2 percent fewer cycles over the whole suite, and 11 of the 65 rows were left. For these 11, the frozen consoles of each batch, all built without a profile, answered in minutes: the same number of instructions in all of them.

**Fix**:
1. Read the share: `crane.counted` beside the binary, `engine.counted` in the journal, the daily check's own line.
2. Under the bar (`tools/counted_bar.zig`), record a fresh profile and time three builds in one window: today with the fresh one, today with the old one, and yesterday's.
3. For what stays, count the row in builds without a profile on both sides. The same count means the same code: what is left is how the compiler laid it out ([the next step](debugging-cycles-that-rise-without-instructions-are-loads-that-wait.md)).
4. Run the row alone on its page as well. Seven of the 11 were as fast there as the day before: in the suite they depend on what the rows before them leave behind.

**Takeaway**: **A profile ages with every merge, and what it loses looks like the merges' regression. Ask the build what it was built with before you ask the changes.**
