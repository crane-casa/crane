# Architecture: A Quieter Producer Can Move Its Consumer to the Slow Side of a Limit

**Date**: 2026-12-22
**Lesson**: When code that reports changes starts to report fewer of them, every consumer with a "too many, do it all" limit is measured again, below the limit too: the way it takes for few reports may be the slow one.

**Why**: A limit on reports hides what the way below it costs. The consumer was only ever fast because the producer was noisy, and nobody had measured it quiet.

**What Happened**: The fast parser's nodes began to be made and linked as one list (GitHub #651), so the nodes of a detached fragment moved their document's tree version once instead of once each. The layout is told of every move of a page it has laid out, and lays out the whole document when more reports come than it has boxes. A list of 1,000 rows, cleared and filled again, had been 9,000 reports: past the limit, one whole layout, 24 MB. It was 2,000 now, below it, and the incremental pass generated the parent's level of boxes again for every one of them: 221 MB, and the square of it with more rows (GitHub #821). The defect was not new: on the old build, 1,000 rows without children appended by script took 253 MB, and a sorted table as much. The parser's own rows, its tests and its instruction counts all read better than before; the memory pair's layout page found it, and it was the only page that both laid out and filled a list again.

The same change showed a second one. The pass made a level's new boxes before it freed the old ones, in lists that never shrink, so a page that had filled one list again held room for two for good: 1.4 MB on every page that did.

**Fix**:

1. For a change that sends fewer events, list who counts them: grep for the consumers' limits and overflow flags, not only for their handlers.
2. Run each consumer just below its limit with events that all name one parent, on the old build as well: it says at once whose defect it is.
3. A consumer that reads the current state for each event reads it once a pass for each place the events name (html_layout `regenerateOnce`), and the mark belongs to the pass.
4. What a rebuild will not take back is freed before the new is made, where the store keeps its size.
5. The memory pass of the pages that use the consumer is part of the producer's cost check, whatever the producer's own rows say.

**Takeaway**: **Sending less is a change to everyone who counted: measure the consumers below their limits before you call the producer faster.**
