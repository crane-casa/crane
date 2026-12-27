# GitHub issues: the details

AGENTS.md ("GitHub issues") has the rules. This file has the forms, the commands and the reasons. The general how-to is the `github-issues` skill; where the two differ, this file holds for crane-casa/crane.

## Filing one

1. **Search first**, open and closed: `gh issue list --state all --search '<two or three words> in:title,body'`. If one matches, add what you know there.
2. **Write the title:** what is wrong or wanted, at most 72 characters. "img.width answers the size from before a style change", not "Perf: 3.2x on ...".
3. **Write the body** in one of the forms below.
4. **Create it with everything in one call**, then set Priority. `gh issue create` cannot set a type, so the call is `gh api`:

```bash
gh api repos/crane-casa/crane/issues -X POST \
  -f title='img.width answers the size from before a style change' \
  -F body=@body.md -f type=Bug -F milestone=<number> \
  -f 'labels[]=conformance' -f 'labels[]=geometry' --jq '.number'
echo '{"issue_field_values":[{"field_id":37195766,"value":"High"}]}' |
  gh api repos/crane-casa/crane/issues/<n>/issue-field-values -X POST --input -
```

`milestone` is the milestone's number (`gh api 'repos/crane-casa/crane/milestones?state=open' --jq '.[]|"\(.number) \(.title)"'`), field 37195766 is Priority. Quote `'labels[]=...'`: zsh reads the brackets as a pattern.

Done when the issue has a type, a kind label where the type alone does not say it, an area label, a Priority and, where the table below gives it one, an open milestone.

## Which milestone

**None, for most** (the user, 2026-12-27: "I think our milestones should be focused around features ... there should be a backlog of issues not always tied to a milestone"). Version 0.3 had 441 open issues that day, 82 of them features, and said nothing about what comes first.

| What it is | Milestone |
|---|---|
| A piece of one of the version's goals: its parent is one of them | that version's |
| Critical: a page or a client can crash or end the browser, data is lost, a security hole, or it worked in the last release and does not now | the current version's, and it is repaired at once |
| A feature that a version is to be known for | that version's, as a goal of its own; five at most |
| Everything else, bugs, speed and tooling too | none: the backlog |

- **The goals of 0.3** (January 27, 2027): each page in a process of its own (#691), screenshots and PDF (#717), speed: ahead of Chrome, Firefox and Safari in Speedometer 3.1 (#1965), and small jobs.
- **When it is fixed** an issue gets the milestone of the version that it ships in, whatever it had before. So a version's closed issues are what it brought, and the release notes are made of them.
- **The backlog** is `is:open no:milestone -label:upstream`, by Priority. Three lanes of ten work on it at all times.
- **0.2 is frozen** (the user, 2026-12-25: "freeze"): what crashes, loses data or got worse goes in, and nothing else, until it is out.

## Is it an issue?

A **bug** is filed when somebody or something meets it, and the body says who: a real page, a failing web test, a crash, a leak or a flake that was seen, a client or an agent, a slowdown that was measured, a security hole, a user. In the week before December 27, 2026 this project opened 1,302 issues and closed 1,000; of 100 that were fixed, 11 named a page or a person. What was only read in the code or in a specification is one line in the integrator's notes, with the file; it becomes an issue when somebody meets it.

Work that a lane begins still has its issue first (AGENTS.md).

## The body forms

**A body that names one browser names all three** (the user, 2026-12-26): Chrome, Firefox and Safari with their versions and what each does, or "not asked". The reason to repair is what a page, an agent or a client meets, never "Chrome does it".

**Bug**

```markdown
<One or two sentences: what happens, and to whom.>

<The smallest page, command or client message that shows it.>

| | Crane | Chrome <version> | Firefox <version> | Safari <version> |     (a browser that was not asked says so)

**Why** (reproduced | read in the code, not yet reproduced): <the cause, if known, and where.>
**The specification:** <section, and what it asks>

**Done when**
- <what the page answers>
- <the test that shows it>
```

**Task: speed**

```markdown
<What a page does that costs too much.>

| Operation | Crane, instructions | Chrome <version> | Firefox <version> | Safari <version> |     (release builds, the same host, the same page; Safari on a Mac)

<Where the instructions go, if a profile says it.>

**Done when**
- each line above is at or below Chrome in instructions and cycles
- the suite has a row for it, or the body says why not
```

**Feature:** what a page or an agent cannot do today; the specification; whether each of Chrome, Firefox and Safari ships it; Done when.

## Parents and blockers

A large area (one benchmark area, one API, one refactoring in steps) is a parent issue. Its body says what the area is and when it is done; each piece that can land by itself is a sub-issue with a body of its own. A finding made while working on the area is filed as its sub-issue. The parent closes when its last piece and its own Done-when are met.

```bash
ID=$(gh api repos/crane-casa/crane/issues/<child> --jq .id)
echo "{\"sub_issue_id\": $ID}" | gh api repos/crane-casa/crane/issues/<parent>/sub_issues -X POST --input -
echo "{\"issue_id\": $BLOCKER_ID}" | gh api repos/crane-casa/crane/issues/<blocked>/dependencies/blocked_by -X POST --input -
```

An issue with an open blocker is not startable. The next piece of work is the one with the highest Priority that has none.

## From start to closed

| Moment | What the integrator does, in the same turn |
|---|---|
| A lane reports a finding, or a comparison or an audit shows one | files it; the lane's brief and commits then name its number |
| A lane starts on it | Status: In progress |
| A decision changes what it asks for | a comment with the decision and its reason |
| A part of it lands | `Refs #N` in the merge commit, and the body's list is brought up to date |
| It lands | `Fixes #N` in the merge commit; after the push, look that it is closed |
| It turns out to be wrong, or another one | closed as "not planned" with one sentence that says why, or as a duplicate with the link |

A release note names an issue by its number only (docs/releasing.md).

## Labels

One kind label: `crash`, `leak`, `flake` (with `flake:checks-time` or `flake:product`), `conformance`, `perf`, `refactor`, `tooling`, `docs`. A plain Bug or Feature needs none.

Area labels, at least one (an issue about the project's own `tooling` or `docs` needs none): `dom`, `html`, `css`, `geometry`, `fetch`, `network`, `heap`, `runtime`, `devtools`, `editing`, `media`, `storage`, `workers`, `platform`, `build`, `wpt-runner`.

`os:macos`, `os:linux`, `os:windows`: the problem or its fix belongs to that system. One that was only seen on it does not get the label.

`upstream`: tracks a filing with another project. Title `Upstream: <repo>#<n> - <its title>`, no milestone, the link, what it means for Crane and what to do when it is resolved; closed when Crane has picked the result up.

`needs-decision`: waits for the maintainer; removed when the answer is a comment on the issue.

## Why these rules

- **An issue before the work** (2026-12-15): eight repairs had existed only in a lane's table, so nobody outside could see them.
- **Complete at once** (2026-12-17): ninety issues had been filed without a label, because labelling was a later step.
- **Never a closed milestone** (2026-12-19): a version that has shipped takes nothing more; a fix belongs to the version being worked on.
- **Priority, parents, blockers and types** (2026-12-22): 359 issues were open, 325 of them in Backlog with nothing to say which comes next, no parent, no blocker and no type, and only 35 of the 251 in 0.2 were defects. The count alone said that the project was falling behind.
- **At most 72 characters** (2026-12-22): 259 of those titles were longer, half of them with the figures in it.
- **Milestones for features, a backlog for the rest** (2026-12-27): a milestone of hundreds of issues sets no order. A fixed share for the backlog, because "when there is time left" is never.
