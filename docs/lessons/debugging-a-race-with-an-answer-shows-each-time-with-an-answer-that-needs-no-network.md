# Debugging: A race with an answer shows each time with an answer that needs no network

**Date**: 2026-12-23
**Lesson**: When something loses to an answer from the network once in hundreds of runs, do not repeat it. Ask for the same with an address whose answer is there already (`blob:`, `about:blank`, srcdoc), and give the queue that it races with something that waits. If the order is the cause, it shows each time.

**Why**: A slow answer and a short queue leave a window of microseconds, which only a stalled process meets. An answer that is made in the same task, or a queue that another frame holds, makes the window as wide as you like.

**What Happened**: A frame that a script sent to another page and reloaded at once ended at the other page, once in a run of 17,737 files, and never in 384 repeats after it (GitHub #942). The reload waits for its turn in the tab's history queue, and only there did it end the navigation; an answer read before that turn was lined up behind the reload and shown after it. With `location.href = blobURL; location.reload()` it failed each time, and so it did with a slow page while another frame's Back waited for its own: `Server.release` held the one, and the order was fixed. The same table of pairs then showed the reverse order wrong, too (#955), and the links and forms of #954: faults that nobody had seen as a flake because they failed always.

**Fix**:
1. Write down the two things that race, and what each waits for.
2. Take the wait away from the one that must come first (an answer without network), or put one before the other (a held answer, a queue with an item in it).
3. Then ask for every pair in both orders, in the browsers beside ours. The flake is one cell of that table.

**Takeaway**: **A flake is an order. Build the order; do not wait for it.**
