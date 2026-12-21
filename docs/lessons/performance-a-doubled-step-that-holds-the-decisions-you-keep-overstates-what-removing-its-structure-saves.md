# Performance: A doubled step that holds the decisions you keep overstates what removing its structure saves

**Date**: 2026-12-20
**Lesson**: When you double a pipeline step to price a redesign, the step must contain only what the redesign removes. If the step also holds per-element work the redesign keeps, its cost is the ceiling of the saving, not the saving. Double the part you will remove (the list it builds, the second pass it feeds) separately from the walk that decides what goes into it.

**Why**: The lesson on measuring a pipeline step by doing it twice (performance-measure-a-pipeline-step-by-doing-it-twice-in-one-binary.md) counts one step exactly. It does not say which part of the step a redesign will keep. The rendered-text collection's "collect" step built a list, and it also made every element's decisions: its kind, its display, its table role, its select context and its hidden box. A stream removes the list but keeps the decisions.

**What Happened**: Lane itext669 (GitHub #669) doubled innerText's steps in a scratch build. On the 161-element form, collect without its style reads was 140k instructions and the second pass was 27k. The design took those 167k as what a stream would remove, and projected the walk and its emission at about 35k afterwards, for a total of about 95k. The stream shipped and measured 262.8k against main's 318.5k: it saved 56k, not about 130k. Branch-stack attribution of the streamed build then put the collection's per-element function at 69.7k, about 430 instructions an element. Every element ran the whole decision chain - tables, select, option, hidden boxes, br, replaced elements - although almost none was any of them. The next steps cut the per-element work itself: the animation registry found once per walk instead of twice per read (226.7k), then a child read that skips the lineage search (E1) and a fast path for the ordinary element (E2): 206.4k, a 35% cut, still 3.2x Chrome's 64.9k. The documentation page went from 21.05M to 15.49M, below Chrome's 17.7M.

**Fix**:
1. Before projecting a redesign from a doubled step, list what the step does per item and mark what the redesign keeps.
2. Double what it removes on its own: here, run the walk with emission into a discarded sink against the walk alone.
3. Report the projection and the measured figure side by side, at every step, and correct the design when they differ.

**Takeaway**: **A doubled step prices the step, not the redesign: split off the work the redesign keeps before you count what it saves.**
