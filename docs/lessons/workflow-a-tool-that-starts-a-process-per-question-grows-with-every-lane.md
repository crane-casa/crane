# Workflow: A tool that starts a process per question grows with every lane - ask once, and test the count

**Date**: 2026-12-21
**Lesson**: merge_gate had grown to 3 to 30 minutes a check. Almost none of it was work: it was about 1,000 `git` processes, most of them asking a question already answered.

**Why**: Each rule in merge_gate was written as a function that asks git what it needs. That is clear and correct. But the rules run once per file, per ruling, per evidence log and per floor candidate, and each of those lists grows as lanes land. A question about this repository's history costs `git` up to half a second, and it starts from nothing each time. No single change made the tool slow, so no review caught it.

**What Happened**: Lane mg733 (GitHub #733) put a counting `git` in front of the real one and replayed twelve checks of real lanes. A check started 700 to 1,150 processes. In one of them, the same `rev-parse` was asked 40 times and the same `diff --name-only` of two trees 26 times. A pair of commits was asked "is this an ancestor" and "when was it made" once for each floor candidate. The held-files log, 29,000 lines, was scanned from the top for every ruling id. After the fix, the same checks start 38 to 65 processes and take 7 to 27 seconds, with the same answers.

**Fix**:

1. Answer each git question once per check. A commit's name fixes the answer, so a memo keyed by the arguments is always right (`GitMemo`). Resolve a moving name such as `main` once, at the first question.
2. Ask one question for the whole list: one `git log` gives every commit's parents and time (`History`), and one `git grep` gives every test declaration (`Context.tipTests`).
3. Index a log that is searched by key (`HeldLog`).
4. Test the number of processes, not the time. The tests' `FakeGit` counts what it starts, and a check with many floor candidates must start as many processes as a check with few. That test does not depend on the machine.
5. Prove the answers did not change: replay real, finished checks with the old binary and the new one, and compare the whole output.

**Takeaway**: **When a tool shells out, the number of processes is its cost. Pin that number in a test, and make sure it does not grow with the input.**
