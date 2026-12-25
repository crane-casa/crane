# Workflow: An item is done when its own measure says so, not the merge message

**Date**: 2026-12-25 (it tells of 2026-11-26 and 2026-11-27)
**Lesson**: Before an item of the roadmap or an issue is marked done, hold each part of its "done when" against main, and write down what shows it: the published table, the journal, the name of the test. A merge message and a lane's report are claims.

**Why**: Whoever marks an item is mostly the one who worked on it, and knows what was meant to be there. What is missing shows only where somebody reads the "done when" part by part and looks for each part in the tree. The roadmap is also what the next plan is made from, so a wrong "done" takes the missing piece out of every later list.

**What Happened**: In the last week before 0.1 the item of the built-in MCP server was set to done. Its HTTP transport, its start and stop in the C interface and two of its tools did not exist. The merge said that 35 of 39 cases were the same as Chrome's server and that none differed unexpectedly; the page that was published in the same night said 34, and one. "All 39 merges are shipped and verified" was the report, and nine audits of the same tree then found about twenty gaps. Two files had an exemption at the web test gate as "follows the majority" while two of the three browsers pass them. They are all repaired or have an issue since.

In the same days one commit set nine lanes of the roadmap to done, with no word of what showed it. A look at it a month later (#15) needed a quarter of an hour, and all nine were right: their merges are in main, the engine boundary's baseline is 0, `html/dom/reflection` has 61,302 passes and no failure, every worklet file of the three generated suites passes. The commit could have said so.

**Fix**:
1. Copy the "done when" into the message or the closing comment and put behind each part what shows it on main, with the commit it was measured at.
2. Take the figures from what is published or from the journal, never from an earlier message.
3. A part that is not there stays an item of its own with its issue, and the rest is marked done.
4. An exemption of a gate names what each browser does with the file. If most of them pass it, it is a bug of ours.

**Takeaway**: **"Done" is a sentence with a source. Where the source is only the merge that says it, ask for the measure.**
