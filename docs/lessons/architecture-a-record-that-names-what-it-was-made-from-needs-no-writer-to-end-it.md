# Architecture: A record that names what it was made from needs no writer to end it

**Date**: 2026-12-24
**Lesson**: Where a kept record holds only while something else is as it left it, keep a number for that something in the record and compare when the record is used. Do not have every writer of it find the record and end it.

**Why**: The writers are many and not all known: a new one is written without a thought of the record, and it is wrong from then on without a sign. The record is used in one place.

**What Happened**: What the user typed into a field can be undone while the field has the text that he left (GitHub #1034). A script writes a field by `value`, `defaultValue`, `setRangeText()`, `form.reset()`, a clone, a restored page and a change of `type`, and six kinds of input have their own way with a text. Each step of the history has a number for the whole text before it and after it. An undo asks the field for its text and compares: the same, and the step is taken back; another, and the step is let go of. No writer knows of the history. A script that writes the value that is there already, as a controlled input does at each key, ends nothing, and nobody had to think of it.

In Chrome the steps are changes of nodes, a script's write replaces the nodes, and the history goes on to undo what is in no page: an event says that something was undone, and nothing was.

**Takeaway**: **Before you add "and tell the X that its record is over" to a writer, ask whether X can see it when it looks.**
