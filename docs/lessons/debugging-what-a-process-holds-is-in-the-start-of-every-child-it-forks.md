# Debugging: What a process holds is in the start of every child that it forks

**Date**: 2027-01-02
**Lesson**: A start that is timed from the parent has the parent's fork in it, and a fork copies the page tables of all that the parent holds: look at the parent's size before you look at the child.

**Why**: Zig's `std.process.spawn` is `fork` and `exec` on Linux. The kernel copies the page tables of the parent's memory before the child exists, and every page that the parent writes afterwards is a fault and a copy. A tool that reads a large file first and starts programs later pays for the file in each start.

**What Happened**: The public day-by-day line said that Crane had become slower by 40 ms (GitHub #2711). `startup.idle-page` read 9 to 14 ms in round 33L and 35 to 63 ms in the rounds before and after it, for the same build. The runner had read the journals of all earlier rounds (200 MB, 876 MB in memory) to decide which browsers run again, and held them through the round. Round 33L timed everything and read nothing.
1. The first guess, the processors' sleep or the file cache after other browsers' turns, was ruled out by round 28L, which had all browsers in turns and was slow.
2. The second, that the kernel waits when the first hardware counter of a machine is opened, was ruled out by two launches 3 s apart on a page that takes 3 s: the kernel keeps counting switched on for a second, and the second launch was slow as well. That was read from the journals that were there, after 15 minutes of waiting for a moment to measure it.
3. What gave it away: the extra was as long for Chrome, Firefox and Ladybird as for Crane, so it was before the program; it grew from round to round; and the one fast round was the one without the option.

Then the run that could have refuted it: one build, one page, with the option and without in turns, three times four starts each on a busy host: 48 to 107 ms with it, 17 to 22 without. Under strace the fork took 18 to 21 ms with it and 0.3 without; the rest are the pages that the runner writes afterwards, each a fault and a copy.

**Fix**: The runner has the rows in an arena of their own and gives it back before the first launch. Its test has an allocator that writes a line when the last byte is back, into the file in which the started programs write theirs, and asks for the order. Seven rounds' starts are in no figure of the page: how much of one was the runner's nobody can say.

**Takeaway**: **An extra that is the same for every program is not in the programs. Write down what each slow run has that no fast one has (an option, a file, a size), over all runs there are, before you think of the kernel.**
