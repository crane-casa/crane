# Performance: A bulk step asks once what has one answer for all its items

**Date**: 2026-12-22
**Lesson**: Where an algorithm is one step made for each of many items, split what the step asks into what has the same answer for every item and what is about one of them. Ask the first before the first item, and again only after something acted; read the second off each item in one look; and send an item that differs through the step as it is written, in its place.

**Why**: "Replace all" removes the children one at a time, and each "remove" finds out for itself who could tell that a child goes: an observer, a range, an iterator, a slot, a step of some kind. None of the answers can change while nothing acts, and in nearly every list nothing does. No single question is slow, so a profile shows forty functions of one percent.

**What Happened**: Lane parse2 (GitHub #651): clearing a list of 200 rows asked the document the same eight questions 200 times, and then queued, weighed, looked for and settled 200 dead trees of four nodes. Asked once, with the rows hung from the first of them as one dead tree, the rows that a used page drops and makes again cost 26.1 million instructions where they had cost 30.9.

**Fix**:
1. Write down everybody who could tell, by reading the step as the standard has it and every function it calls. Each is a line in a table of tests: what makes it true, how many items still go the short way, and what script finds afterwards.
2. For each say whether it is about the parent, about the document or about one item. A document's "one of my elements once had this" is about one item: ask the item. A page that somebody works in has every one of those marks for as long as it lives, and a benchmark's page has none.
3. An item that differs takes the long way in its place, and the shared questions are asked again after it: its steps may have run script.
4. Let a Debug build run the steps that were left out and fail where one acts. It is the only reader that notices a new step.
5. Compare two trees under 300 random calls, where script holds every child of one: nothing that script can see may differ.

**Takeaway**: **The long way stays, as the answer for whoever differs. What the short one saves is the asking, not the step.**
