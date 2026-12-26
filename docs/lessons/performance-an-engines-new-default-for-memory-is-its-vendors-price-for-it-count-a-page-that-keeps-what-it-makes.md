# Performance: An engine's new default for memory is its vendor's price for it: count a page that keeps what it makes

**Date**: 2026-12-25
**Lesson**: V8 16.0 decides anew how far a heap may grow until its next full collection. Of the 394 memory rows of the suite one was far over the bar with it, and a page that keeps what it makes for two seconds held twice the memory.

**Why**: How far a heap may grow is a trade of memory for time, and the rule that an engine ships has numbers in it that say what memory is worth to its vendor. V8's new rule is the square root of the paper that it cites (M. Kirisame, P. Shenoy, P. Panchekha, "Optimal Heap Limits for Reducing Browser Memory Use", OOPSLA 2022, arXiv 2204.10455). The paper proves the root and leaves the price open. V8 put 80 before the root and a ceiling of four times what lives above it, for a browser whose tab is a process of 200 MB before a page is in it. V8 15.7 had taken its ceiling from how large the heap may ever be: 1.75 for Crane's first agent, 1.3 for a later one. A suite of short rows does not see such a number. Each row makes a little and drops it, and a ceiling matters to a page that holds much and goes on.

**What Happened**: V8 was moved from 15.7 to 16.0. The whole suite was counted, instructions 0.997 and memory level, and "V8's own rule stays" was already said when somebody asked for two older figures once more: one busy tab and ten of them, a page of eight lines that pushes records into a list for two seconds and cuts it back at 400,000. It held 69 MB on 15.7 and 147 on 16.0; ten tabs 590 and 890. The first cure was the number that the paper leaves open, 80. With 6 in its place the busy page held what it had held, and the rule by which it was to be chosen (no more than 10 percent over 15.7 in the two busy pages) was met. Then a page that keeps five times as much was counted beside them: at 10 already it had a full collection for every 55 MB that it made, where 15.7 had one for 85, and paid 4,650 instructions for each record where it had paid 2,700. A root leaves a large heap less room for its size than a small one. The number to turn was the ceiling.

**Fix**:
1. When an engine is moved, compare its list of flags (flag-definitions.h) with the last one's. A default that went from false to true is a decision that you take over with the version.
2. Look for the numbers in the rule, all of them. Where the source cites a paper, read what the paper leaves open, and which numbers in the code are not the paper's.
3. Measure what the rule is about and not what the suite has: here a page that keeps what it makes, small and large, in one tab and in ten, and what a record costs that lives a while. Print the old engine beside it each time.
4. A rule for choosing a number needs a page at each end. Two pages of one size choose a number that is right for that size.
5. Make the choice a build option with the table beside it (src/runtime/engines/v8/heap_growth.zig), so that who moves the engine next finds the question and not only the answer.

**Takeaway**: **"No row is over the bar" says what your rows see. A new default for memory is a price that somebody else set: find the page that pays it, a small one and a large one.**
