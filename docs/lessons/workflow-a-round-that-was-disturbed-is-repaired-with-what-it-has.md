# Workflow: A round that was disturbed is repaired with what it has

**Date**: 2026-12-25
**Lesson**: Before you ask for a quiet host to measure again, look whether the undisturbed part of what you have is enough, and find that part by a count that is not the figure itself.

**Why**: A round has several runs of everything so that one of them may go wrong. And what ran beside it leaves a trace that nobody has to set up before: the kernel numbers processes one by one, and any program that writes its own process number into a log reads that counter.

**What Happened**: Web tests ran on the measuring host in the first ten minutes of a daily performance round (GitHub #1503). They touched one of three runs of the first pages. The lane asked for a short window to run these pages a third time again. The window waited seven hours behind builds and gates and was dropped, with the day's page unpublished; two clean runs of each test had been there all the time. Asked for a criterion that is not the figure, the lane first took the clock, and that was wrong for one page of twenty: it had begun after the web tests ended. The host's own record has one number for ten minutes. The process numbers in the logs of Firefox and Ladybird gave the count of new processes for every page: 112 to 810 foreign ones a second beside the nineteen pages, 79 at most beside all the others.

**Fix**: Leave out what lies over one bar of that count, the same runs for every browser, keep the whole record beside the rest, and say it on the page (docs/performance.md, "When other work ran beside a round").

**Takeaway**: **Repair a disturbed measurement by leaving out what was disturbed, judged by a count that knows nothing of the result. Ask for a window only when too little is left.**
