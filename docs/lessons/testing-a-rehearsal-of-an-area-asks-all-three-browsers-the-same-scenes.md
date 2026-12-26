# Testing: A rehearsal of an area asks all three browsers the same scenes

**Date**: 2026-12-26
**Lesson**: Write what people do with an area as scenes, run each scene in all three browsers and in Crane through the browsers' own input, and count the facts in which the three agree and Crane does not.

**Why**: Web-platform-tests ask what a specification says. What the arrow keys do in a list box, where a word's key stops and what Enter does in a slider no specification says ("the user agent should allow the user to ..."), so no test there asks it, and a test of our own asks only what its author thought of.

**What Happened**: Crane passed 5,361 of the 5,425 subtests of WPT's html/semantics/forms. Then 65 scenes of what pages build forms from (782 steps: type, click, Tab, the arrow keys, Enter, in each kind of control, in forms, frames, dialogs and shadow trees) and eleven pages of libraries of controls (135 steps) were run by one script in Chrome 160, Firefox 162, WebKit 27.2 and Crane; after each step the page told its values, its selection, its focus and the events in their order. Of 11,998 facts in which the three agreed Crane had 415 otherwise. They were about fifteen defects, and one, the keys of a select (GitHub #1692), was 220 of them. The libraries showed one more: a mouse event without `which`, with which select2 and jQuery UI do nothing at all (#1673).

**Fix**:

1. One page per scene, which writes down what it hears and has; the steps come from outside, as a user's do.
2. The same steps, by one driver, in all four. Where a driver cannot ask a browser itself (Safari), a second way asks the rows that count.
3. Compare facts, not pages: count one only where the three agree. Where they differ, the choice is made on its merits (AGENTS.md, golden rule 2).
4. Group what is otherwise by its cause, write an issue for each, and run the scenes again after the repairs: the number that is left is the result.

**Takeaway**: **Where a specification leaves something to the browser, what the three browsers agree on is the test, and scenes find it in hours.**
