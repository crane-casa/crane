# Workflow: Run a page test's own cases in the browsers before you change its numbers

**Date**: 2026-12-25
**Lesson**: When a change moves the numbers of a page test that another lane wrote, make a page of that test's own cases, run it in Chrome and Firefox, and take their answers. Do not add the difference that you expect.

**Why**: The numbers of such a test have a reason that is not in the test: a browser's answer, or an answer of the day with a difference that was known and let stand. A new rule explains most of them. The few that it does not explain are where the browsers do something else, and with the expected difference written in they would pass while they are wrong.

**What Happened**: The letters of a line were put on whole pixels of it, as in Chrome (GitHub #1235). tests/html/bugs808_controls_on_a_line_test.zig failed in 46 numbers, all of them off by half a pixel, and to write the half pixel in would have made it pass. Its 68 cases were run in Chrome 160 instead. 44 of the 46 were the new rule. The other two were not: a text field whose own height is more than its line height keeps its letters in the middle to half a pixel, because Blink takes the line height from the text in it (`TextControlInnerEditorElement::CreateInnerEditorStyle`). A probe of the heights from there showed a third: a drop-down box that is lower than its label had the label above its top, and no browser has.

**Fix**:
1. Read the cases out of the test as text (the `.{ "source", "expected" }` pairs and the script before them) and write a page that evaluates each and lists its answer. A dozen lines of a scratch script do it; the test stays the only copy of the cases.
2. Run it in Chrome, in Firefox and in the console from before the change, with the font that the test's platform measures with, and print the rows that differ.
3. Take the browser's number where the change is meant to follow that browser, and leave the ones alone that are no browser's on purpose.
4. Look at each row that the new rule does not explain before anything is committed. Vary one thing in it until you can say the rule.

**Takeaway**: **A test that fails in many numbers for one reason has a few that fail for another. Ask the browsers its own cases, and the few stand out.**
