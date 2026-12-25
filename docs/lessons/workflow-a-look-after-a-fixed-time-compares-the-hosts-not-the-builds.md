# Workflow: A look after a fixed time compares the hosts, not the builds

**Date**: 2026-12-25
**Lesson**: A recorded page was read 16 seconds after its load in every run. The newer build's two runs had 106 elements and 18 buttons fewer than the older one's, in both runs alike, and nothing was lost.

**Why**: The page starts its scripts ten seconds after its load and fills one row of cards last. What a run finds there depends on whether the last script had ended when it looked, and that on how busy the host was: the older build's runs had been made at a quiet hour, the newer one's while forty builds ran beside them. Two equal runs prove little when the same thing made both slow.

**What Happened**: The difference was in every run of the new console and in none of the old one's, which is what the comparing tool calls worse. It was reported as a loss that a join had brought in, an hour before a hand-in. Fourteen runs made in turn, the builds and the other browser one after another, had the cards in 4 of 4 of the newer build and in 3 of 4 of the older. In every run whose last script came by 16.4 seconds they were there, and in none whose last came at 17 or later, whatever the build.

**Fix**:

1. Write down with each run when the last thing happened on the page (a request, a script's line in the log), and print it beside the count. A look that came before that is not compared.
2. Run the builds in turn on one host, not one build today and the other in the evening.
3. Give a page that begins late a later look, for each browser alike.

**Takeaway**: **Before you call a smaller count a loss, run both builds in turn, and ask what had happened by the time you looked.**
