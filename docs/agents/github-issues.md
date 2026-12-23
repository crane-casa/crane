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
  -F body=@body.md -f type=Bug -F milestone=2 \
  -f 'labels[]=conformance' -f 'labels[]=geometry' --jq '.number'
echo '{"issue_field_values":[{"field_id":37195766,"value":"High"}]}' |
  gh api repos/crane-casa/crane/issues/<n>/issue-field-values -X POST --input -
```

`milestone` is the milestone's number (`gh api 'repos/crane-casa/crane/milestones?state=open' --jq '.[]|"\(.number) \(.title)"'`), field 37195766 is Priority. Quote `'labels[]=...'`: zsh reads the brackets as a pattern.

Done when the issue has a type, a kind label where the type alone does not say it, an area label, a Priority and, unless it is `upstream`, an open milestone.

## The body forms

**Bug**

```markdown
<One or two sentences: what happens, and to whom.>

<The smallest page, command or client message that shows it.>

| | Crane | Chrome <version> | Firefox <version> | Safari <version> |     (where the browsers were asked)

**Why** (reproduced | read in the code, not yet reproduced): <the cause, if known, and where.>
**The specification:** <section, and what it asks>

**Done when**
- <what the page answers>
- <the test that shows it>
```

**Task: speed**

```markdown
<What a page does that costs too much.>

| Operation | Crane, instructions | Chrome <version> | |     (release builds, the same host, the same page)

<Where the instructions go, if a profile says it.>

**Done when**
- each line above is at or below Chrome in instructions and cycles
- the suite has a row for it, or the body says why not
```

**Feature:** what a page or an agent cannot do today; the specification and which browsers ship it; Done when.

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
