# Debugging: What is noted in a copy of a struct goes with the copy

**Date**: 2026-12-27
**Lesson**: A helper that is copied for one job (`var builder = self.builder;`) may set a flag that somebody asks for after the job. Take it over from the copy, or keep it behind a pointer.

**Why**: The copy is there so that the job's own settings do not stay behind. That is right for what goes in. What comes out is lost with it, without an error: the flag of the original still has its default, which is also what "nothing happened" looks like.

**What Happened**: The layout's builder leaves a foreignObject out of a drawing while an element around it still has a box elsewhere, and notes `unreached`; the pass asks the drawings again as long as one was left out (GitHub #1482). `regenerateLevel` works with a copy of the builder. Where the drawing's boxes were made again for another reason, the note was made in the copy, and the pass read "nothing left out" and stopped. The test written for such a move passed all the same: there the drawing was empty, and another function made the note in the original. Random changes found it, in two of some hundred thousand rounds.

**Fix**:
1. At the copy: `defer self.builder.unreached = builder.unreached;`.
2. Look at every field of such a struct that is written during the job, and say for each whether it is a setting or a result. Pointers to shared sets (`read`, `seen`) come out by themselves; values do not.
3. When a loop ends too early though the reason to go on was seen, print the reason where it is noted and where it is asked. Two lines of output showed it here: three things left out, and `unreached false` right behind them.

**Takeaway**: **A copied struct carries settings in and loses results on the way out: hand each result back by name.**
