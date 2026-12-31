# Testing: A question that was not answered is taken for a no

**Date**: 2026-12-29
**Lesson**: A program that asks a job "does this test fail there too?" has three answers to read: it fails, it passes, and the job does not say. Read as two, the third one becomes whichever the code tests for last, and that is how a wrong change landed.

**Why**: `zig build` answers a test step from its cache when the program and its arguments are the ones of an earlier run. The step succeeds and prints nothing. A test launched three times with one fixed seed runs once, and the log has the launcher's line once.

**What Happened**: At 1:12 PM ET the landing program (tools/lander/) landed a change with a wrong byte in the signature of gzip. It was a rehearsal: the change was made to go back. The check of all tests found it, and the test failed alone three times of three at the round's commit. Then the program asked the same of main's commit, to know whether the failure was an old one. The test passed there. The end of that log:

```
test_launcher: tests-mimesniff: filter pattern_matching_test.test.matchArchiveTypePattern - GZIP: 1 of 94 tests; seed 0x49a076f6af7344f8, batch 1: PASS 1 SKIP 0 FAIL 0 ...
Build Summary: 48/48 steps succeeded; 1/1 tests passed
Build Summary: 48/48 steps succeeded
Build Summary: 48/48 steps succeeded
crane-remote: exit 0
```

The code wanted three passes, so that a run in which no test had the name would not count as one. It found one, and "fewer than three" was its word for "it fails". So the failure was noted as "it failed before this round too", the round was green, and main moved. The rule was right for the round's own commit, where doubt has to count against the change. The same function answered for main's commit, where doubt has to count against the change as well, and there that means the opposite answer. The unit tests did not see it, because their made-up log said `PASS 3` in one line, which no real job prints for one test.

**Fix** (tools/lander/round.zig `answerOf`, results.zig `runsOf`):
1. An answer is one of `passes`, `fails` and `nothing`. A test passes when the launcher's own lines show three runs and its name is among no failures. It fails when its name is there. Everything else is `nothing`.
2. Whoever asks says what `nothing` means there, and it never lets a change through.
3. The three runs differ in an argument that does not matter (the limit), so the build runs each of them. A fixed seed has to stay: a random test that fails for its seed has to fail again.
4. What fails at the round's commit and at main's is no reason to go on by itself. The program runs the tests of that file with another seed: when the launcher says that they ran and passed, it is a bug that main has had, with a paper for its issue, and the round goes on. Whatever else comes, or a second test of that kind, stops it (`withAnotherSeed`).
5. The same question was put to every place that reads "no line" as an answer: `git merge-base --is-ancestor` that ends with 128, `git show` of a file that git could not read, an issue's labels when nobody answered, an empty list of files.

**Takeaway**: **Before a program acts on "it failed there too", ask what the log looks like when the job did not run at all. If the code reads that the same way, the code has two answers for a question that has three. And make up the log of a unit test from a real one.**
