# Testing: "The frame is gone" is a state that a test asks for, not a line that it runs

**Date**: 2026-12-25
**Lesson**: Two tests of a crash passed on the program that crashes. The first removed a frame whose realm was then still there, the second read objects that never died, and neither said so. The third asks for each state before it goes on, and failed at its own assertion.

**Why**: What ends in Crane ends in steps. A frame's element leaves the document, and its realm is detached. A full collection finds the realm's global dead, and only when nothing holds it: a wrapper of any of the frame's nodes does. A task of the page's event loop then does the rest of the realm's end. What script reads after that has its wrapper in the reader's realm, and has to die itself before it leaves anything behind. A test that runs `f.remove()` and a collection has run two lines. Which of these states it is in is a question, and a test that does not ask it passes in any of them.

**What Happened**: Closing a tab ended the browser at a check of the storage that dead objects leave to their realm (GitHub #1545). Reading the code gave a cause soon: such storage was kept for a realm that had ended. The cause was right, but it was handed on before a run had shown it, and the test that was to show it passed without the repair. The frame's realm had only been detached, and still gave everything back. The second test waited until the realm was gone, passed too, and the first reason given for that was wrong as well. Meanwhile a batch waited for a red.

Two things ended the guessing. A debugger wrote down each making of such storage in 16 runs of the steps that sometimes crashed: for which realm, by whose cache, for which object. Of 8,471 makings two were for a realm that had ended, and those two runs were the two that crashed. That named the object (a list of a node that had come out of a frame), and a page of ten lines ended the released program each time. Then the test did what the page does.

**Fix**:
1. Write down the states between what the page does and the failure, in their order.
2. Have the test ask for each one before it goes on, from the object or the realm itself, and fail with an error that names the one that is missing:

   ```zig
   // counted wait: a round lets go of the wrapper, finds the frame's realm dead and runs the task that ends it.
   for (0..8) |_| {
       try page.run(young);
       try page.collect();
       _ = try page.browser.runEventLoopBlocking(20);
       const instance = (try page.node("document.getElementById('moved')")).instance();
       if (instance.ctx.engineGone() and instance.ctx.getV8WrapperCacheStorage() == null) break :moved instance;
   }
   return error.TheFramesRealmStands;
   ```

3. When a check at the end finds what somebody left long before, watch where it is made, not where it is found: a breakpoint that writes one line and goes on, through a run that crashes and through runs that do not.
4. Look for the page first. A page of ten lines that ends the program as it ships proves the cause, and a unit test then has steps to copy. A test made of the parts that you think matter proves what you think.
5. A cause that you have read is "read in the code" in every message until a run has shown it.

**Takeaway**: **A test of what comes after an end asks first that the end has come, and names the step that is missing.**
