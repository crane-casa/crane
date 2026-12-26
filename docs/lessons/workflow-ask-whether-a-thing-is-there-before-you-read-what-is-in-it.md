# Workflow: Ask whether a thing is there before you read what is in it

**Date**: 2026-12-25
**Lesson**: A question about the contents of something that does not exist can have the same answer as the good case. Ask for the thing itself first, and give "it is not there" a line of its own.

**Why**: A check is written for the case that its writer has before him, where the thing exists. The tool that it asks does not say that the name is unknown, or says it in the way it says everything else that goes wrong.

**What Happened**: The first step of a release (tools/release/steps.zig, #1506) is refused while an issue of the version is open. `gh issue list --milestone 9.9 --state open` was the question, as the page had it for people: "prints nothing". For a milestone that GitHub does not have it prints nothing too, and ends with status 0. A version whose milestone was misspelt or renamed would have been released with all its issues open. The last step failed the other way round. It asked whether the branch `0.2` is protected, and before the branch exists GitHub answers with an error. So a release that had just begun read "cannot tell: no answer", as if the network were down.

**Fix**: Both ask for the thing first. The milestone is looked up in the list of all milestones, which also says how many issues are open, and "GitHub has no milestone 9.9" is a refusal. The branch is looked up by its name, and "there is no branch 0.2" is what is said. The tests have a model of GitHub that answers as GitHub does: an empty list for a milestone that is not there, and an error for a branch.

**Takeaway**: **"Nothing found" is good news only about something that is there.** Before you trust an empty answer, ask what the same question says about a name that you made up.
