# Performance: An area is at Chrome's level when saved public pages are, not when its rows are

**Date**: 2026-12-24
**Lesson**: A suite's page has the shape its author thought of. Before an area is called done, run its operation over a handful of saved public pages beside Chrome: what no row has shows there in minutes.

**Why**: A row compares two browsers on one shape. Where every page of the suite shares a shape - small sheets, elements that are nearly all alike, a doctype - a cost that depends on what they lack is in no row, however many rows there are, and each change is measured on the shape that it was written for.

**What Happened**: Every style row was at or below Chrome's. GitHub #731 asked for a page whose sheet looks like a real site's, and the counts for it were taken from eight saved public pages. The first run of the new page took 2.2 to 3.4 times Chrome's instructions, a restyle of the saved pages themselves 0.8 to 3.1 times, and one with a layout after it up to 6.3 times. The causes were six, and none was subtle: a page with no doctype tried every class rule for every element; `:lang()` walked to the root for every rule that asked; a rule under an @media that does not match was a candidate; a style that script reads by itself had no filter of what is above the element; two links of one list were matched one by one because their addresses differ; and a layout restyled the four elements of five that a side bar's closed parts hide.

**Fix**: `wpt-results/lanes/sel667/real-pages` has the pages without their scripts and loads (`make.py`), each with a script that runs one case n times, and `count.sh`, which counts a turn of a case on each page in a Crane and in the host's Chrome. A new question - a layout, a parse, a query - is one line in `make.py`. Save a page once (one load a site and a day), and keep it: the same text next month tells what changed here and not there.

**Takeaway**: **A row says how fast its page is. Ask real pages before you call the area finished, and make the row for what they show.**
