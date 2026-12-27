# Performance: A collection that no longer comes did other work too: measure the page when it rests

**Date**: 2026-12-25
**Lesson**: Pages that drop their nodes had lost their full collections, which was the aim: half the instructions, and a fifth less memory while they worked. At rest they held more than before, for the full collections had also cleaned up when the page stopped.

**Why**: A costly step is seldom there for one reason, and only the reason that you looked at is in your count. A full collection was the price of finding dead nodes. It was also what starts V8's memory reducer, which collects once more when a page rests; what finds the few objects that a young collection has made old; what empties the lists and the spare places that save work; and what gives the young generation back its first size. None of that is in the instructions of a node, and none in the most that a page held.

**What Happened**: A page that makes and drops `div`s in tasks of 200,000 went from 51 MB at its most to 40, and from 1,085 instructions for each to 635 (GitHub #1417, #1382). The same table had two more columns, three seconds and thirty seconds after the page was done: 15 MB before, and 20 now; ten such tabs 97 and 145. What the last tasks dropped had no collection coming, for it was less than brings one. That got one when the page rests, and 16 MB were left. A full collection forced by hand left 8. Tasks of 60,000 nodes left nothing behind, and tasks of 200,000 left the more the longer the page had run: a young collection that comes in the middle of a task finds the node alive that script has in hand, which is old from there on, dies a moment later, and keeps a whole span of storage from being given back. Beside that waited 76,000 spare places for the next wrappers. So a page that has dropped much has a full collection now when it has rested for a second, and holds 9 MB, less than ever.

The first rule for "at rest" was wrong too. It read that nothing had changed from a number that was the same 100 ms later. A page that does the same in each of its tasks has the same number behind each of them, and got a collection in the middle of its work. A test that counts what the heap is asked for became unstable, and the verify caught it.

**Fix**:
1. When you take a step away, read what else runs in it and what runs only behind it, in the engine as well: who is told that it was there?
2. Measure a page at three moments: at its most, when it is done, and when it has rested. With one tab and with ten: 6 MB a tab is nothing you see in one.
3. Name what is left. The mappings by name and the heap's own figures say where it is; doing the old step once by hand (`HeapProfiler.collectGarbage`) says which part it would have taken.
4. Do that work when the page rests, not while it works, and once for what there is, so that a page at rest costs nothing.
5. "Nothing has changed" is a statement about what happened between two looks, not about two numbers that are equal.

**Takeaway**: **When you make a costly step go away, ask what else it did, and look at the page when it has nothing more to do.**
