# Performance: count a row in a page somebody has used

**Date**: 2026-12-22
**Lesson**: A short path that asks "has this document ever had one?" is a short path for benchmarks. One focused element, one popover shown and closed, one computed style, one `url()` in a sheet, one observer of another subtree or one `<use>` icon answered yes for every node of the document, for the rest of its life - and every real page has all of them within a second.

**Why**: A sticky fact of the document is the right question for leaving a STEP out: the step looks at the node again when the answer is yes, and does nothing. It is the wrong question for choosing a PATH: when the answer is yes the whole short path is gone, for nodes the fact has nothing to do with. The rows of a clean page cannot show it. They have the fact at no.

**What Happened**: Lane ins653 (GitHub #653) made most insertions, removals and attribute writes a direct call of the binding, at or below Chrome's instruction count. Each asked six facts of the document that were made for skipping steps. In a page with the six uses above, the same calls cost, in instructions an operation, clean page then used page: remove a list's last item and insert it first 4,300 and 12,852 (Chrome 5,039 and 5,523); write an ID 1,473 and 4,653 (1,913 and 1,792); write a text 1,639 and 10,490. An open DevTools agent did the same to every page of the process, and an agent that drives a page keeps one open all session.

**Fix**:
1. Give every row that a short path serves a twin in a used page (tests/perf/workloads/used-page.html), judged by the same bar.
2. Ask each fact of the node it is about: a bit on the element where its style state is made, or where a designation or the top layer first names it, read with the node's other bits. The document's fact comes first and is only a shortcut to no.
3. Ask whether the step runs script. Most that looked like a reason to go the long way only mark something stale or queue a task: the short path runs them itself.
4. Ask an observer list whether it wants THIS record of THIS node, not whether there is one.
5. A tool that listens - DevTools' probes - is told where the long path tells it. Whoever listens is no reason to be slow.
6. What a call owes at its exit, it pays at its exit. The short path gave way to the long one while finalizers were waiting, since only the long one had an exit that ran them. They run in slices with a gap between them, so in a page that drops objects something is owed for whole stretches at a time, and every write in them went the long way.

**Takeaway**: **"The document has never had one" is a benchmark's answer. Before a short path is called done, count it in a page where somebody has clicked, focused, opened and measured something.**
