# Architecture: A change check that asks the last question again misses those before it

**Date**: 2026-12-25
**Lesson**: "Does it still answer as it did?" is only as good as the list of what it was asked. If a layout asks a box the same question at several widths or heights and keeps the last answer, a later check of that one answer passes changes that the others would have shown.

**Why**: A flex container asks an item for widths, for a height at a width, and for a layout, and keeps each answer beside the item (GitHub #512). When something in the item changes, the item is asked again (`flex.answersAsBefore`), and the container is laid out only if an answer moved. But one layout may ask the same question more than once: how high it is with a collapsed neighbour on its line and then without, at the width that the container asks for itself and then at the one it has, in a container that had no height yet and then in one that had. The record has room for one answer, the last.

**What Happened**: Random edits (`incremental_test.zig`, version 22) found it five times in five forms, each once in some ten thousand to a hundred thousand rounds: a text got longer, the item was as high as before at its last width and a line higher at the width it was asked first, so the line should have grown and did not.

**Fix**:
- Whoever asks a second time says so on the record (`measured_before`, `reads_height` with a measure, a collapsed item), and a check that finds the mark does not compare: the container is laid out again.
- The check never tries to repeat the whole history. These cases are few, and one layout too many costs less than a rule for each.

**Takeaway**: **Beside a kept answer, keep whether the question was asked in another way too. A comparison may skip work only for a question that was asked once.**
