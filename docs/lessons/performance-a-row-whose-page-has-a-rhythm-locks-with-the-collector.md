# Performance: A row whose page has a rhythm of its own locks with the collector

**Date**: 2026-12-26
**Lesson**: Two launches of one program read up to 15 percent apart in a new row, and a small change read 1 to 10 percent dearer from one count to the next. The page let go of all that it kept at every tenth task, and each full collection of a launch found it at the same place of that round.

**Why**: The row kept the last 100,000 nodes: an array was filled in ten tasks, and a new one took its place. A full collection costs what it finds alive and what it finds dead, and in such a page the two change places every ten tasks. V8 comes to one when the heap has grown by so much, which is about the same number of tasks each time. So the two rhythms lock: all collections of one launch find the array full, those of the next find it just emptied. More samples do not help, for all of a launch are of the one kind. It is the resonance that queueing simulations are warned of, and that a profiler avoids with a period that is no multiple of anything.

**What Happened**: The two rows were made to show what a node costs that a page keeps (GitHub #1417). With ten samples of 300,000 nodes a text read 1,916 to 2,155 instructions before a change and 1,899 to 2,192 after it, and the medians said that the change cost 1 to 10 percent, from one count to the next. A run three times as long brought the launches to within 2 to 4 percent. A list in which each node takes the place of the oldest one brought them to within half a percent (2,087 to 2,096 before the change), but for four launches of 84, which lay 6 percent away.

That was half of it. In a page of its own the steadier row read 2,067 instructions an element after the change for 1,943 before, in every launch alike. About ten full collections fell among its samples, and one more of them is 6 percent of what the row counts. Over 17 lengths of the same page the change takes 1.5 percent less. With a million nodes to a run, and some thirty collections, the two read 2,020 and 2,019.

**Fix**:
1. Look at every launch of a new row before you look at the medians, and at the tasks that the collections fall into, for two launches that differ.
2. Let the page be the same at every task: replace the oldest instead of dropping everything at once. A page that has to have a round of its own gets a length that shares no factor with anything that the engine counts.
3. Let so many big collections fall among the samples that one more or less stays inside the bar: thirty for a bar of 3 percent. Launches that agree do not say so, for all of them have the same number.
4. Choose the form by the spread of the base's own launches, before the change is counted with it.

**Takeaway**: **Two launches of one program that differ are a figure about the row. Give the page no rhythm that the collector can fall in with.**
