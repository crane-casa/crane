# Performance: Build the page where every object is the exception

**Date**: 2026-12-22
**Lesson**: A short way has a condition, and an object that fails it takes the long way. Before the work is called done, count a page in which every object fails it: there is usually a common one.

**Why**: The exception is measured, if at all, as one object among many that pass. Then the long way's cost hides in the average, and its growth is not seen at all: one object that walks the page is a walk, a thousand of them are a thousand walks.

**What Happened**: What a form holds is below it, unless a control elsewhere names it or the parser gave it one. Lane bind621 walked such a form with its whole document and every other form alone. The tests had a page with one such form in sixty, and the counts were at the browser's. But a table with a form for each row, a layout of twenty years of admin pages, is a page where all of them are: no form can hold cells, so the parser puts the form beside the cells and gives it their controls. 400 rows took 0.2 to 1.4 seconds for one question of each form, where Chrome 160 takes half a millisecond, and "forms are fast in large pages" was already written in the merge text.

**Fix**:
1. Write down the condition of the short way, then ask which page makes it false for every object. Ask it of the HTML parser too: what it does with markup nobody would write is what old pages rely on.
2. Count that page in two sizes, as the ordinary one.
3. If the long way costs what the page holds, make it once for all the objects (one walk that lists what each form has elsewhere) and not once for each.

**Takeaway**: **Count a short way on the page that switches it off for everything, not on the page that has one exception.**
