# Testing: A test over a table's rows cannot see the row that is missing

**Date**: 2026-12-22
**Lesson**: A shortcut that reads "not in the table" as "nobody asks" is right only while the table is complete. Its test has to start from who asks, not from the table.

**Why**: A table of what is special is checked by going through it. Each row is then right, and a row that nobody wrote down is not looked at. The one who reads the table takes its silence for an answer.

**What Happened**: Lane ins653 (GitHub #653): the direct `setAttribute` knows from a name's static number which steps want to hear of the change, and writes a name that has no number without a question. Its test wrote every name of the static table on every kind of element, beside the generic path, and passed. Ten event handler names were in no table, `onfullscreenchange` and `onbegin` among them, because no interface that the table was made from has them. `setAttribute('onbegin', '...')` was then written with Trusted Types not asked, on pages that demand it. WPT's trusted-types-event-handlers.html lost two subtests in the train's comparison.

**Fix**:
1. The one who asks holds the table to its names: `dom.trusted_types` collects the handler names of every element interface at compile time, and the build stops at one that has no static number.
2. The test starts from the interfaces' own members, and not from the table (tests/dom/ins653_direct_writers_test.zig, "every event handler's name is left alone, whichever interface has it").
3. For a new shortcut, write down each asker and how it names what it asks about. One that names it by a string at run time needs a check like the first.

**Takeaway**: **Silence is an answer only where something fails when a name is left out.**
