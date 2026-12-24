# Workflow: A hand-made model shows the one shape of its input it was made from

**Date**: 2026-12-24
**Lesson**: A page made by hand from one real input is a model of that input. Before a generator is written after it, read the program that writes the input, and test the generator on every shape that program can write.

**Why**: The sample holds accidents, and nothing in it says which of its features are rules. The writer of the input says that: its script names the cases - what it leaves out, what it writes when something failed, which build runs beside which.

**What Happened**: Lane perfpage (GitHub #1057) wrote /performance/'s generator after a page that main had made by hand from round 26L's journal and the user had approved. Every number of the model could be made again from that journal, and a generator that did only that would have broken on the next round:
- Round 26L timed all five browsers. Since 2026-12-22 the daily job times Crane alone while the browsers and the tests stay what they were: a page that reads the round's own journal and no other has one browser the next day. That rule stood in a comment of the job's script, not in the journal.
- The model called the numbers before "25L", the round before. The build that ran beside Crane was another one, made two days after round 25L's. The row says which build it is.
- Five tests are over in Crane before its page's clock moves once. The model left them out in silence, because a zero counts as "none" in the script's language: the page did not show the tests at which Crane is quickest.
- Firefox's line ran through Crane's number in one of the four measures, not the one in view.
- A heading, "The same beside 1,000 other callbacks", needed the heading over it, which was there that day.

**Fix**:
1. List each field the output reads and, beside it, who writes it and what else it can hold: absent, zero, failed, kept from an earlier run, two in a day.
2. Read the writer for those cases, the job's script as well as the format; grep it for "only", "skip" and "kept".
3. Give the generator a small made-up input for each case, and a stand-in for the next real one; look at the page it writes, all the way down and at every width. (The model's table of all tests broke their names after three letters on a phone; only a picture of that section shows it.)
4. Read a label that says which run or build a number is of from the row. Never count it back from the sequence.
5. Say what the model has wrong, and why the output differs there. Do not copy it.

**Takeaway**: **Before you write a generator after a hand-made page, read the program that writes its input and make a test input for every shape it can write: the sample shows one.**
