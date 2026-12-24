# Testing: A script that makes the engine collect leaves the young generation at a level nobody chose

**Date**: 2026-12-23
**Lesson**: A round of 5,000 events was to be found dead by the first of several young collections after it. On a loaded host 4 of 200 runs met that first collection near the round's END, and the test failed with the product right.

**Why**: The test makes V8 collect by garbage: three million small arrays, many young generations' worth. How much of the last one is full when the script ends depends on how much the loop allocated, and that on when the optimizing compiler's code came, which a loaded host moves. The next script starts at that level, and its own first collection comes wherever the rest is used up.

**What Happened**: What is made after a collection and dies is storage for the next objects only when it is more than the newest 512, which are never issued. With the collection after 4,999, 4,900 or 4,500 of the 5,000 events nothing rested, after 4,300 64 did, after 2,500 960. The test expected 64 at the least, passed on every quiet host and failed once in a whole run of the joined train. The log named no line, because the helper that runs the body on a thread of its own dropped that thread's trace. 480 runs under the debugger passed: it changes the timing too.

**Fix**: A requested collection before the round: the young generation is empty then, and the round is far smaller than it. The cause was shown by putting a collection at chosen places in the round, and the repair by 200 runs, sixteen at once, beside 200 of the old test in the same program: 4 failed of the old, none of the new.

**Takeaway**: **Begin what a test counts with a requested collection when a script before it made the engine collect, and prove a repair of a rare failure on a loaded host beside the old test, in one program.**
