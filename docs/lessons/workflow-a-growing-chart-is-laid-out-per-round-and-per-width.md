# Workflow: A growing chart is laid out per round and per width, and a report answers before it explains

**Date**: 2026-12-19
**Lesson**: A chart whose series grows every day crams unless its x axis is the round's index, its labels are placed by measured boxes (only the first, the best and the latest values), and it is drawn at the widths it is shown at; and a generated report reads only when its answer comes first and everything else sits behind a summary.

**Status**: 2026-12-24: these charts are the archived macOS page's. The live page's series is a bar a day over the last twelve days at most (GitHub #1057), so it does not grow, and its x axis is the calendar: a day without a round is a blank slot. The rest holds: boxes measured, few values, the answer first.

**Why**: A layout chosen when the series had 8 points stops working at 30. A date scale gave the 2026-11 macOS rounds (days apart) most of the width and put the daily Linux rounds into a few pixels. A thinning stride computed from the narrowest spacing wrote "17.7%" over "18.8%", because the two were placed by stride, not by box. Labels stacked by row crossed their neighbour's marker line. And one SVG scaled to its column draws its text at a different size at every width: a 760-unit viewBox shown at 368 px draws 12 px text at 6 px. The page's prose grew by the same accretion as its charts. Each section gained its method paragraph, and each round note listed every merge, until 13,400 words were in view before a reader opened anything.

**What Happened**: The user, 2026-12-19, on /performance/ at round 23L: "the graphs on the progress report are getting to crammed and are impossible to read", then "calm your tits on the amount of fucking text you generate. Focus on the important things people will give a fuck about" (GitHub #646, lane chart1). The fix:
- x by index, each era of measurement a named band (no dashed marker lines with stacked labels);
- three values written, each at the first measured box clear of the others and of the line;
- x labels thinned greedily from the latest;
- the chart drawn at six widths, a container query picking the widest one the column holds, so the plot fills the column and its text keeps its size;
- the page in five sections, each with one sentence in view, and the rest behind `<details>`: 427 words in view, every number kept.
One question about "this round" had two different answers on the page, -9.6% and 18%. They came from two workload sets, the 104 rows the chain follows and all 218 rows side by side, and the page now says which is which. The 317x win on `dom.document-read` looked like an artifact. It was real (merge e23fab0d3: every `document` read went through the bindings and the named-item lookup before it). It still needed a stated filter (same ops, runs within 10%, at least 15 M instructions a run, at least 1% change) before it was listed.

**Fix**:
1. Plot rounds by index; put dates in the tooltip and the readout.
2. Write only the values that answer the question (first, best, latest). Place each one by its measured box against every placed label and the line itself. Test the boxes, never a stride.
3. Draw a fixed-text chart at the widths it is shown at, and let CSS pick one.
4. A generated page gets one sentence per section in view. Method, notes and per-row tables go behind summaries, and a test counts the words in view.
5. When one page gives two figures for one question, find the set each covers and label both.

**Takeaway**: **Lay out a growing chart by round and by display width, write only the values that answer the question, and make a generated report answer first: one sentence in view per section, every number behind a summary.**
