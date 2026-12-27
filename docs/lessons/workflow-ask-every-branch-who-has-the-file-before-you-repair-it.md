# Workflow: Ask every branch who has the file before you repair it

**Date**: 2026-12-27
**Lesson**: Two people who look for faults in the same new code find the same ones, and `git log --all` says so in a second.

**Why**: A finding goes to who found it, and an issue or a message about it comes later than the first commit. The branches are all in one repository, and nobody has to be asked.

**What Happened**: A font with optical sizes that came back kept the wrong width. It was found by random changes at 2:39 AM, its cause at 3:28 AM, and a repair with its test was written at 3:32 AM. A branch of the same repository had the same repair since 12:49 AM, down to the name of the field. The evening before two people had written `text-box-trim` for three hours, each without the other.

**Fix**: As soon as the file of a fault is known, before anything is written:

```bash
git log --all --since="3 days ago" --format='%h %ad %D %s' -- <file>
git log --all --since="3 days ago" --oneline --grep='#<issue>'
```

A commit there that is not in your tree: read it, and run your case on it first.

**Takeaway**: **The moment you know the file, ask all branches who touched it. Your test may still be new to them, and your repair is not.**
