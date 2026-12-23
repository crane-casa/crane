# Testing: A random walk, taken with collections and beside a browser, names a lifetime fault in a minute

**Date**: 2026-12-23
**Lesson**: For a change of who frees what, write a page that takes a few hundred random steps over the things the change is about and says after each what script sees. Take it from the same seed with collections and without, and in a browser. It needs no expected value written by hand, it finds the combination nobody thought of, and the browser says which of two answers is right.

**Why**: A written test gives a case its author thought of. A lifetime fault is a combination: what a node holds, who holds it, and which of its wrappers a collection finds dead first. And it shows itself late, as a count that is ten too high or as another node in a place that was freed.

**What Happened**: Lane ins653 (GitHub #653, #758, #921) let a dropped component go in one step. A shadow root that had its host was given flags that let it go "the plain way", for its host's end to ask; the code that frees a node by itself asked with the same flags. So an empty shadow root whose wrapper alone died was freed while its host stood. Sixteen written tests failed for it: "live 22 -> 32", "14 nodes alive at the agent's end", an audit's panic about adopted style sheets. Their run took three quarters of an hour, and none of them said what was wrong. The walk ran in a console of the same tree in a second, and in three of its first forty seeds it said `<p{}<h2>>` in Chrome and `<p<h2>>` in Crane: a host had lost its shadow root.

The comparison told more than that. Of 800 walks on main's own console 794 are Chrome's to the character. Six are one fault of the style engine, older than the change, that nobody had met (GitHub #924). And eight times the two browsers parted where Chrome departs from the standard and Crane follows it: each looked like a fault until the step of the standard was read.

The written runs had a second thing to say that was read past. "compile test ... 602 errors: undefined symbol" stood in three logs in a row, between the lines of thirty programs that had no test for the filter: the test programs of `src/dom` and `src/html_core`, which are built without the engine, no longer linked. One comparison with the address of an interface's vtable had brought the whole generated layer into the counts. It was found when somebody asked why "html-rc=1" stood beside a list of failures that was already explained.

**Fix**:
1. Write the walk as one script (tests/html/component_walk.js): a small generator of random numbers, a few nodes that "script keeps", thirty kinds of steps, each in a try. It names nodes by what it gave them (an attribute, a text), never by identity, and says after each step what one kept node sees (its place, its root, its slot, its color), and after each round the whole trees.
2. Draw the same numbers whether the walk collects or not, and collect between two steps. Then the two texts have to be equal.
3. Let the steps throw, and write down the name of the error. A refusal that changed something first is a difference too.
4. Run it in a browser on a few hundred seeds before the tests are built. Read each difference to its first step with the nodes that step had. Where the browser departs from the standard, leave that step out of the compared walk and write down in the script which step of the standard it is.
5. Whatever a run of written tests says beside its failures is read too: a program that did not link has no failing test, only an exit code. Every exit code that is not zero needs a cause of its own.
6. Keep it: the numbers of the browser's rounds are a fixture of four kilobytes, and the test takes the same walks with collections, in a Debug build with its audits.

**Takeaway**: **Let a page draw its own cases and let a browser answer them: the first forty walks said in words what sixteen failing tests said in counts.**
