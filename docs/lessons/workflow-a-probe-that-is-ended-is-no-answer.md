# Workflow: A probe that is ended is no answer

**Date**: 2026-12-29
**Lesson**: A program that is being ended sees its children go first, and takes a step or two more. What it writes for others in those steps must rest on what the child said, not on its silence.

**Why**: Whoever ends a tree of processes ends the children before the parent. The parent's `output=$(probe) || true` comes back empty, exactly as it does when the other machine does not answer, and the next line runs.

**What Happened**: The scripts that place builds ask each machine with a probe over ssh. No line of answer meant "this machine is down", and a mark in a file kept everybody off it for two minutes. When a waiting job was cancelled in the middle of its probe, it wrote that mark about a healthy machine. For two minutes no build was placed there, and the relay left that machine's window queue out, so its keeper did not hear which builds waited. The queue's self-test failed in eight checks at once, only on a loaded Mac, and never when it ran again. The checks looked as if their clocks were too short. They were right.

**Fix**:
1. Tell the three cases apart by what ssh says. A machine that cannot be reached: status 255, and the reason on stderr. An ssh that was ended: 143 or 255, and nothing on stderr. A probe that broke on the machine: its own status.
2. Only the first one writes the mark.
3. The check ends the probe alone and lets its parent go on, so that the moment is always there. Before that, ending both showed the fault in two tries of three.

**Takeaway**: **When several checks fail together under load and pass alone, look for one shared file that somebody wrote just before the first of them. And before a program writes "it does not answer" where others read it, ask whether that is what it heard, or whether it was only cut off.** The same mistake in a verdict: [a question that was not answered is taken for a no](testing-a-question-that-was-not-answered-is-taken-for-a-no.md).
