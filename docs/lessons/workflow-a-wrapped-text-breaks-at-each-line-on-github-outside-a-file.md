# Workflow: A wrapped text breaks at each line on GitHub, outside a file

**Date**: 2026-12-25
**Lesson**: In a Markdown file GitHub shows a line end inside a paragraph as a space. In the notes of a release, an issue, a discussion or a comment it shows a line break. A text that goes from a file to one of those has to have its paragraphs on one line each.

**Why**: The two are rendered by two sets of rules, and nothing says so where the text is written. A preview of the file looks right.

**What Happened**: The page of a release was to be the version's section of CHANGELOG.md (#1500), which is wrapped at eighty characters. The tool's tests compared the text with the text, wrapped lines and all, and were green. What the page would look like showed only in the pages of others: a search over the releases of fifteen projects found five whose notes break off in the middle of each sentence, `bug fixes,<br>` and the like, because somebody had pasted a wrapped file.

**Fix**: `unwrapped` in tools/release/changes.zig joins the lines of a paragraph and of a list item, and leaves alone what is no running text: code, tables, HTML, quotations, and a line break that was meant.

**Takeaway**: **Look at how the place shows the text, not at the text.** GitHub gives it as `body_html`: `gh api -H 'Accept: application/vnd.github.full+json' repos/<owner>/<repo>/releases/tags/<tag> -q .body_html`.
