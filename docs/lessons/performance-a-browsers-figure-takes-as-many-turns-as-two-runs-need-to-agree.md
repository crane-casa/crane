# Performance: A browser's figure takes as many turns as two runs of it need to agree

**Date**: 2026-12-24
**Lesson**: The cost of one turn is the difference of a long and a short run over the turns between them, and a browser's noise is divided by those turns too. Take more of them until two runs of the same browser agree within a tenth, and write their number beside the figure.

**Why**: A run of Chrome retires some hundred million instructions more or fewer than the next, whatever the page does: its processes start, compile and collect at their own pace. Crane's runs of one page agree within a few thousand, so a figure of Crane's from 8 turns looks as settled as it is, and nothing says that Chrome's beside it, from the same 8, is not.

**What Happened**: GitHub #1086 began with a table of seven saved pages, a restyle of each, from runs of 4 and 12 turns. On the page where Chrome does least, a forum's of 790 elements, it gave 3.9 million instructions a restyle against Crane's 32.1, "eight times", and that went into the issue's title and into the plans of two people for an hour. The next count of the same page said 14.3 M, and one of a cheaper case was negative. Over 200 turns it is 10.3 M, twice in a row: three times and not eight. The other pages moved by less, those with the dearest turns least.

**Fix**: `wpt-results/lanes/sel667/real-pages/count.sh` begins with the turns it is given, takes three pairs of runs, and doubles the turns until the middle one has another within a tenth of it; it prints the turns of both browsers beside the figures, and a `~` at one that never agreed. A negative figure, or one that moves by a third from one count to the next, says the same of any other script: more turns, not another try.

**Takeaway**: **A ratio is as good as its worse half. Before a figure of another browser goes into a title or a plan, run it twice; if the two do not agree, neither of them is the figure.**
