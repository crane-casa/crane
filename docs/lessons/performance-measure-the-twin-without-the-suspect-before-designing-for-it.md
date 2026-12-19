# Performance: Measure the twin without the suspect before designing for it

**Date**: 2026-12-19
**Lesson**: A perf issue's cause written from reading the code can already be history. Before designing a fix, build a twin of the slow case that lacks the suspected cause and measure both, two-point. When the twin costs the same per element, the suspect is not the cause.

**Why**: GitHub #655 said innerText of a form cost 16x Chrome because "a volatile style is resolved again on every read", with :autofill and :invalid making a form's styles volatile. GitHub #659 suspected that an adoptedStyleSheets set paid a full style invalidation. Both causes were inferred from the code and its comments, and both were wrong at main.

**What Happened**: Lane style2 measured each row two-point on Linux (perf stat at two operation counts) and branch stacks (perf record -j any,u), each beside a twin.
- Form innerText cost 1,041 k instructions. The same 16-card tree in a plain div, with no form and no control, cost 823 k. getComputedStyle cost 31.9 k in the form and out of it. The form's extra 218 k matched its 32 extra elements at the same rate per element, about 6.4 k each.
- `StateReads.volatile` had no writer left. A form control's states invalidate through `dynamicStateChanged`, and focus-visible became a generation input in an earlier lane. The comments still described volatility, and so did the perf page's own source.
- The cost was the collection's per-element bookkeeping: a full Resolution set up for every cached read, and a lineage list allocated. `isHtml` asked the name hook, then compared strings, up to twenty times an element. The language was searched for on every element.
- adoptedStyleSheets: setting the same list cost the same as setting a different one (51.0 k against 51.5 k), and the loop read no style at all. The cost was the setter's own engine traffic: the iterator protocol through the V8 API, a Global per item and a new list per set.
- adopted-array-construct was 0.34x Chrome on instructions and 6.5x on wall. It had no off-CPU time: 0 context switches, about 1 minor fault per operation, IPC about 2.6. Chrome's count was about 315 G instructions/s, other processes' work, so the instruction ratio was not comparable on that row.

**Fix**:
1. For each suspect, write a micro page with the slow case and its twin without the suspect: no form, the same list again, no `adoptedStyleSheets` read. Measure both two-point.
2. Grep for the suspect's writers: here, no assignment of `volatile` was left.
3. For a wall-only gap, read `perf stat`'s task-clock, context switches and faults first, then sanity-check the reference's instructions per second.
4. Then profile the real per-element cost with branch stacks, and design for that.

**Takeaway**: **An issue's cause written from the code is a hypothesis: measure the twin without the suspect before designing, and when it costs the same, find the real per-element cost instead.**
