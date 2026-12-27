# Workflow: A Slow Answer to an Event Is a Wrong One; Count What It Does to the Click

**Date**: 2026-12-26
**Lesson**: A cost that stands between a person's look and the event that follows is no cost: the page has moved by then, and the click goes to something else. Measured as time it goes on the list for later; measured as "did the click land" it is a button that does not work.

**Why**: A click is three events, a move, a press and a release, and what each of them hits is decided when it is handled, not when it was sent. Every one waits for what the one before it changed: `:hover` on the way in, `:active` at the press. Where a style takes 0.6 seconds, the release comes 2 seconds after the look.

**What Happened**: airbnb.com's sheets have 10,083 rules whose first class is on every element (`.dir.atm_…`), and Crane filed each rule under the first class of its subject. That was found as a cost of the load, 21 percent of the processor's time, and put off with the other costs (GitHub #1597). A day later the same page stood in another list: a tab that Chrome 160, Firefox 162 and Safari 27.3 pick at a click, in every run, was never picked in Crane. The list of a person's first steps said so, and the profile of the three events said why: 80 percent of them were those same rules. Beside "0.65 seconds for each event of the mouse, and the click lands on a `<div>`" the repair was not put off again.

**Fix**:

1. Where a profile finds a cost in the answer to an event, take the step of a person on the page that has it, and look at what the step did, not at how long it took.
2. Write both into the issue: what it costs, and what a person or a program sees of it.
3. Look through the list of steps that fail before you put a cost off: the two may have one cause.

**Takeaway**: **Before a cost in the answer to an event goes on the list for later, ask whether the click still lands.**
