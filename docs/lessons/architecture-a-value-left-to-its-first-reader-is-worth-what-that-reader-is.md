# Architecture: A value left to its first reader is worth what that reader is

**Date**: 2026-12-22
**Lesson**: Work that is put off until somebody asks for its result saves nothing if a later step of the same operation asks for it without needing it. Find that step before the count does: run the loop a page runs, with everything that follows the write in it, and ask afterwards whether the value is still unmade.

**Why**: A list hands out whole entries. A loop that wants the names takes each entry with its value, because that was free while the value was a stored string. When one value becomes work, every such loop does the work, and nothing in its text says so.

**What Happened**: GitHub #766 leaves the text of a `style` attribute that CSSOM changed to its first reader. The readers were listed and each has a test; a loop of 2,000 writes allocated nothing, and that test was green. Then a DevTools test asked whether the text still waited after a style update, and it did not. The rule match walks an element's attributes to know which attribute rules to look at (`collectMatchedWith`), and its iterator answered each with its value. So the next style resolution made the text, and a page that writes a style and then reads a position or a computed style, which is what pages do, would have saved nothing. Seven more loops walked values for names: `attr()`, SVG's presentation attributes, `[*|name]`, `getAttributeNames()`, `dataset`'s names and a Debug check.

**Fix**:

1. The iterator gives names (`AttributeIterator.nextName`) and a value when it is asked for one (`value`). The match asks for the values of an element's hint attributes alone.
2. The test runs the whole operation, for nine kinds of element and five things a page does after a write: resolve the style, lay out, change another attribute, query, ask for the names. After each it asks whether the text is still unmade.
3. The Debug check that walks the attributes changed too: a check that makes the value hides the fault it is run beside.

**Takeaway**: **List the readers of a value you leave unmade by what touches it, not by what needs it, and test the operation a page does, not the write alone.**
