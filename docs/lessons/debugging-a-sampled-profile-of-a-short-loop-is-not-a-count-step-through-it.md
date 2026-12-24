# Debugging: A Sampled Profile of a Short Loop Is Not a Count - Step Through It

**Date**: 2026-12-24
**Lesson**: Where a function's share of an operation of a thousand instructions decides what to do next, run the operation one instruction at a time under ptrace and count the addresses. It is exact, and it is quick enough.

**Why**: A profiler attributes a sample to where the processor was when the interrupt came, or to the branches it had last taken. A loop that a page runs again and again has a period, and the sampler has one: some of its instructions are met more often than they run, others never. Branch records favour code with many branches. On a processor without precise events nothing corrects it.

**What Happened**: A new element took 1,020 instructions and one of the text nodes beside it 2,160 (GitHub #1075). Sampled by its branches, the element's callback read as 170 instructions of an operation and the release of the dead as 333, more than anything else. Counted, the callback was 243, and one element in the release's loop well under a hundred: two changes had been planned for a loop that had nothing to give. The count of a text named what had: the block of its nine bytes was written, measured, booked and freed for each one, 560 instructions in seven small functions, none of them among the profile's first.

**Fix**:
1. Start the release program on the page, find the thread that runs (its ticks in /proc), attach with `PTRACE_SEIZE`, and `PTRACE_SINGLESTEP` it, adding one to a table at each address. 200,000 steps a second on x86-64 Linux: 30 seconds are 6,000 operations of 1,000 instructions.
2. Sum by symbol (`nm -n`), and by the innermost inlined function (`addr2line -aCfi`), and divide by how often the first instruction of the operation's entry ran.
3. The host may be as busy as it likes: the count does not move. What it does not say is time; for that count cycles on a quiet host, by the difference between two run lengths.
4. Let the window reach a collection, or take a second one that does: what frees the dead is half of the operation, and is in none of the others.

**Takeaway**: **Sampling says where time goes in a program; for what an operation is made of, single-step it and count.**
