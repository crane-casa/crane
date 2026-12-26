# Testing: A page test that writes what it finds is a console that you need not wait for

**Date**: 2026-12-25
**Lesson**: To compare a layout with the browsers, let a test of the Debug build run the page of the comparison and write what it says into a file. It is there as soon as one test program is compiled, while a release console stands in a queue.

**Why**: A release console takes 20 GB for half an hour, and a shared host builds one or two at once. Where a box is does not depend on the build: the platform of the tests measures the letters as Linux does. And a Debug build compares each change of a page with the whole layout while it is at it.

**What Happened**: 900 random tables and 160 written ones were to be as in Chrome 160 and Firefox 162 (GitHub #512). The browsers were asked once, and their lines kept: they do not change with Crane. The console that was to say Crane's had waited an hour in the queue and was of a commit
that had been repaired since. A test that is in no branch, of ten lines (`page.run(@embedFile("tables.js"))`, `page.evaluate("randomTables(1000, 300, 1)")`, `writeFile`), said them eight minutes after each repair: 0, then 277 and then 865 of 900 as in Chrome, before the console came.

**Fix**: Keep the browsers' answers in files, one line for each page. Make the test in a commit of its own beside the branch, never on it. Count the rows in which Crane has neither browser's answer and the two agree: that is the number to bring to 0, and the others are read one by one.

**Takeaway**: **A console is for what only a release build can say: the web tests, instructions, memory. What a page answers, ask of a test.**
