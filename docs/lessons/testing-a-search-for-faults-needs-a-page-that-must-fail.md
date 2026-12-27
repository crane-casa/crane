# Testing: A search that finds nothing needs a page that must fail

**Date**: 2026-12-26
**Lesson**: A long random search reported "no finding" while its most important check was not in the program. Only a page that has to end the program showed it.

**Why**: A check that never runs and a check that never fails give the same report. The number of runs, pages and changes grows in both cases, and each clean run makes the claim look better proven.

**What Happened**: Random changes were made on 51 saved pages in a program that was optimized "with the checks of the Debug modules", and the reports said that each layout after a change had been compared with the whole one. It had not. Crane's modules are made with a build mode of their own (Debug), but the parts of the platform kit are made with none, and take that of the program that they are linked into. The program was `.safe`, so `builtin.mode == .debug` was false in the layout kit and true everywhere else. Four hunts of about 100 runs each ended without a word on the layout. Other checks did find faults in the meantime, which made the search look alive.

It came out when two new kinds of changes were added, and one of them was tried on a tree in which its fault was not repaired yet: 32 runs went through. The small page of that fault, which its issue says ends a checked program, went through as well.

**Fix**:

1. Before a search is believed, give the program one page for each check that the report will name, on which that check has to end it: the page of a fault that this tree still has, or a tree with the repair taken out.
2. Look for the check in the program too, where that can be done: a text that only the checked build has (`grep -a 'a loop from float to float goes' crane`). A check behind a field that can be set at run time leaves its text in every build and proves nothing.
3. Let the script refuse a program without it, so that the next one who runs it does not have to know.
4. Say in the report which checks were on, and by which page that was seen.

**Takeaway**: **"No finding" is a result only of a search that has been seen to find. Try each check on a page that must fail before you count the pages that did not.**
