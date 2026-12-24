# Performance: A change of one thing in a list asks that thing, not the list

**Date**: 2026-12-23
**Lesson**: A listener that hears only "the sheet changed" reads the whole sheet to learn what that means to it. Tell it what changed, and keep the
answer for the rest.

**Why**: Each listener is written against a small list, where reading all of it is cheap and always right. What calls it grows the list one entry at a
time, so the whole of it is read once for each entry: work that grows with the square of the list. A benchmark row whose list stays small says nothing
of it.

**What Happened**: `insertRule()` was being made cheaper for a rule of one declaration in an empty sheet (GitHub #1011). A case that a style library
makes, the last rule of a sheet of 500, cost 168,447 instructions beside 24,858. Two listeners of the sheet's change, the one for what a rule loads
and the one for animations, each walked every rule and every declaration at each insertion, change and deletion.

**Fix**:
1. The sheet keeps what each listener wants to know of all its rules: `loads_nothing` and `animates_nothing` (src/dom/style/sheet.zig).
2. A change says which rule came or was changed (`ruleChanged`), and only that one is asked. A rule that goes can take nothing from the answer
   (`ruleWent`).
3. Debug builds ask every rule of a small sheet too and compare.
4. The test counts the instructions of one insertion, change and deletion beside 100 rules and beside 1,000, and allows half as much again.

**Takeaway**: **When a change is announced as "it changed", read what each listener does to find out what: hand it the part that changed, and count the
same change in a list of a hundred and of a thousand.**
