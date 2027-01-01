# MCP for AI agents

Crane's MCP server matches `chrome-devtools-mcp`'s tools, in the browser's own process - no Node.js and no separate Chrome. Its parity with `chrome-devtools-mcp`, case by case, is published at [crane-casa.github.io/crane/mcp](https://crane-casa.github.io/crane/mcp/). The 2026-12-14 run against `chrome-devtools-mcp` 1.13.0: 107 of 121 cases equal and 14 differing only where expected, each expected difference naming the lines it hides and why - 60 of its 61 cases run a second time with `--experimentalStructuredContent`, comparing each answer's `structuredContent` too, the heap snapshot tools' `heapSnapshot*` members included; `--blockedUrlPattern` and `--allowedUrlPattern` restrict pages' and their workers' requests as Puppeteer does; `navigate_page` and `new_page` keep their timeout; 2 of its 66 tools are not implemented yet (`list_webmcp_tools`, `execute_webmcp_tool`: WebMCP, planned for 0.5).

## Over stdio: one agent

The agent starts Crane itself and talks to it over stdin and stdout, as `chrome-devtools-mcp` is used: no port is opened, no token is needed, and the browser ends with the agent's session. A client that does not search your PATH needs the binary's absolute path, written out in full - for the installer's link, `/Users/<you>/.local/bin/crane` on macOS or `/home/<you>/.local/bin/crane` on Linux (a nightly: `crane-nightly`). Every other switch goes after `--mcp` (`--slim`, `--isolated`, `--user-data-dir=<dir>`, ...).

[Claude Code](https://code.claude.com/docs/en/mcp):

```bash
claude mcp add crane -- crane --mcp
claude mcp add --scope user crane -- /Users/<you>/.local/bin/crane --mcp    # every project, absolute path
```

[Codex](https://developers.openai.com/codex/mcp) - `codex mcp add crane -- crane --mcp`, or in `~/.codex/config.toml`:

```toml
[mcp_servers.crane]
command = "crane"        # or "/Users/<you>/.local/bin/crane"
args = ["--mcp"]
```

[Cursor](https://cursor.com/docs/context/mcp) - `.cursor/mcp.json` in a project, `~/.cursor/mcp.json` for every project; with an absolute path, `"command": "/Users/<you>/.local/bin/crane"`:

```json
{ "mcpServers": { "crane": { "command": "crane", "args": ["--mcp"] } } }
```

[VS Code](https://code.visualstudio.com/docs/agents/reference/mcp-configuration) - `.vscode/mcp.json` in a workspace, or `code --add-mcp '{"name":"crane","type":"stdio","command":"crane","args":["--mcp"]}'` for your user profile; with an absolute path, `"command": "/Users/<you>/.local/bin/crane"`:

```json
{ "servers": { "crane": { "type": "stdio", "command": "crane", "args": ["--mcp"] } } }
```

Any client that reads the common `mcpServers` JSON:

```json
{ "mcpServers": { "crane": { "command": "/Users/<you>/.local/bin/crane", "args": ["--mcp"] } } }
```

An address after `--mcp` is the first page: `crane --mcp https://app.example/`. The server answers its client at once; a tool that comes before that page has loaded waits for it, as `navigate_page` waits for the one that it goes to (10 seconds, or the tool's own `timeout`). `navigate_page` itself waits for nothing and goes elsewhere.

### Watching what the agent does

Add `--remote-debugging-port=9222` to the arguments (`"args": ["--mcp", "--remote-debugging-port=9222"]`). MCP and CDP then share one browser, so the pages the agent opens are listed in Chrome's `chrome://inspect` (which looks at `localhost:9222` by default; `http://127.0.0.1:9222/json/list` lists them too), and Chrome's DevTools attaches to the page the agent is driving.

In stdio mode stdout carries the protocol and nothing else; the page's console output and Crane's warnings go to stderr. To keep them, start Crane through a shell that appends stderr to a file, and follow the file:

```json
{ "mcpServers": { "crane": { "command": "sh", "args": ["-c", "exec crane --mcp 2>>\"$HOME/crane-mcp.log\""] } } }
```

```bash
tail -f ~/crane-mcp.log
```

## Over HTTP: several agents, one browser

The daemon (`crane` without `--mcp`) serves MCP at `http://127.0.0.1:9223/mcp` beside CDP, so several agents - or an agent and Playwright - can share one browser. Every request carries the bearer token the daemon prints on start (`Authorization: Bearer <token>`): any program on the machine can reach a loopback port, and a web page can reach it through DNS rebinding, so the token is what keeps them from driving your browser.

Crane attaches to the browser's pages when the first client comes, and lets go of them when the last one has gone: when it has ended its session, or has asked for nothing for 30 minutes. While nobody uses it over MCP, a browser is what it is with `--mcp-port=off`. (Not with `--blockedUrlPattern` or `--allowedUrlPattern`: those hold from the start on.) A page has the same number for the next client.

- **Each client's tools run beside the others'.** A tool waits for one of another client's only where both work on the same page. One client's tools run one after the other, in the order in which it called them.
- **A client that comes to a page that is already open** finds what the page has written to its console, and its requests from then on. To see all of them, reload the page.
- **What a page does while its client is silent** is read as it happens and kept for the next call: the last 10,000 messages and 1,000 requests of each of the last three documents, and 16 MB of either. A list says how many older ones are gone. The bodies of the answers are kept beside them, up to 200 MB for each page.

In Claude Code:

```bash
claude mcp add --transport http crane http://127.0.0.1:9223/mcp --header "Authorization: Bearer <token>"
```

`--mcp-port=<n>` (0: any free port), `--mcp-tls` (TLS on loopback too), `--mcp-host=<addr>` (a non-loopback address always uses TLS) and `--mcp-cert`/`--mcp-key` configure it.

### Keeping the token across restarts

By default each start makes a new token, which every agent then needs again. To keep one, give Crane either a file or the token itself:

- `--mcp-token-file=<path>`: the first start writes a new 256-bit token to the file, readable and writable by you only; every later start reads it from there. Crane refuses a token file that other users can read or write (`chmod 600` it) or that another user owns, and never creates the file's directory.
- `CRANE_MCP_TOKEN=<token>`: the token itself, 32 to 512 characters of `A-Z a-z 0-9 - . _ ~ + /` (then `=` padding).

Giving both is an error. The startup banner then says where the token came from (`MCP bearer token: read from <path>`, `new, written to <path>`, `from CRANE_MCP_TOKEN`) and does not print it. Over stdio there is no token, and `--mcp-token-file` with `--mcp` is an error.

```bash
crane --mcp-token-file="$HOME/.config/crane/mcp-token"
```

An agent then reads the token from the same file, or from the variable:

```bash
# Claude Code: the header is written into its configuration when you add the server
claude mcp add --transport http crane http://127.0.0.1:9223/mcp \
  --header "Authorization: Bearer $(cat "$HOME/.config/crane/mcp-token")"
```

```json
{ "mcpServers": { "crane": { "type": "http", "url": "http://127.0.0.1:9223/mcp", "headers": { "Authorization": "Bearer ${CRANE_MCP_TOKEN}" } } } }
```

(a project's `.mcp.json` for Claude Code, which expands `${CRANE_MCP_TOKEN}` from its environment), or in Codex's `~/.codex/config.toml`:

```toml
[mcp_servers.crane]
url = "http://127.0.0.1:9223/mcp"
bearer_token_env_var = "CRANE_MCP_TOKEN"
```

## Crane's own tools: page content as Markdown

`get_page_markdown` and `list_page_links` are Crane additions (chrome-devtools-mcp has no tool that returns a page's content or its links). Both are in Crane's own `content` category with [`list_downloads`](#what-a-page-downloads), on by default; `--no-category-content` turns them off.

- **`get_page_markdown`:** the selected page, or `pageId`'s, as Markdown, read from the live DOM at the moment of the call - the same Markdown `--html-dump=markdown` prints for the page and mode ([the CLI](cli.md#the-markdown)). `mode` is `content` (default: the main content, as `--html-markdown-mode=fit`) or `full` (everything a reader sees, as `raw`); `uid` (from `take_snapshot`) or `selector` scope it to one element; `maxBytes` (default 100000) cuts it with a `[truncated]` line; `includeFrames` adds the page's iframes' documents. The answer is the Markdown and nothing else; `url`, `title`, `bytes`, `truncated` and `mode` are in the result's `_meta`, under `io.github.crane-casa/page`.
- **`list_page_links`:** every link of the page, navigation and footers included, as the same JSON lines `--html-dump=links` prints, with the page's signals and the links as `structuredContent` too; it takes `includeFrames` and `maxBytes` too.

**What a result carries.** The text is the whole answer. MCP lets a result have a second part, `structuredContent`, and lets a client show its model either one (Claude Code shows that part alone). So Crane sends it only where the two say the same: `list_page_links` and `list_downloads` always have it, record by record what their text says, and list its form as their `outputSchema`. `get_page_markdown`, `wait_for_event` and every other tool have it with `--experimentalStructuredContent` alone; the text is then its `message`. A failure of a tool with an `outputSchema` is told in the text alone.

## Keeping the browser away from addresses

`--blockedUrlPattern=<pattern>` refuses what matches; `--allowedUrlPattern=<pattern>` refuses everything else. Give the one or the other, as often as you need, over stdio and over HTTP. Whatever a page asks for is held to them from its first request on: its own requests and its frames', the pages that it opens, its workers and service workers, its WebSockets, its reports and its downloads.

A pattern is a [URLPattern](https://developer.mozilla.org/docs/Web/API/URL_Pattern_API) with a scheme, and one for `https:` says nothing of a WebSocket's `wss:`. To keep an agent to one site, allow both:

```bash
crane --mcp --allowedUrlPattern='https://app.example/*' --allowedUrlPattern='wss://app.example/*'
```

## Waiting for what a page does

**`wait_for_event`**, a Crane addition, waits for the first of several things on a page and tells which. An agent that sends a message in a chat, or starts a job, calls it once and need not ask for the answer again and again:

```json
{ "pageId": 1, "timeout": 60000, "events": [
  { "type": "request", "url": "/api/answer" },
  { "type": "websocket", "text": "\"done\"" },
  { "type": "console", "level": "error" } ] }
```

```
events[0] (request) came after 2140 ms:
reqid=12 GET https://app.example/api/answer [200]
```

| `type` | what ends the wait | narrowed by |
|---|---|---|
| `console` | a message in the console, or an uncaught error | `text`, `level` |
| `request` | a request that has its whole answer, or has failed | `url` |
| `websocket`, `eventsource` | a message that came in | `url`, `text` |
| `text`, `textGone` | a text that the page has, or has no more | `text` |
| `element`, `elementGone` | the same for a CSS selector, in the page or in a frame of it | `selector` |
| `navigation` | the page went to another URL | `url` |
| `dialog` | an alert, a confirm, a prompt or a beforeunload dialog | |
| `download` | a download that ended ([below](#what-a-page-downloads)) | `url` |
| `page` | a page that this one opened | `url` |

- **What has already happened counts**, from the start of the last tool that acted on the page (a click, a script, a navigation): nothing is missed between that and the wait, and the answer then says `had already come`. The next wait goes on after the event that this one told. Of a page that does more than 1,000 things in between, the newest count.
- **Nothing in time is no error:** the answer says so, and what the page did meanwhile. Call the tool again to keep waiting. `timeout` is 30 seconds when you leave it out, and 5 minutes at most.
- **Others are served meanwhile**, and so is the same client: over stdio up to eight waits at a time. `notifications/cancelled` ends a wait. Over HTTP a wait answers as an event stream with a word every 15 seconds, so one whose client has gone ends too.

## Being told of a change

What a page has to say is there as resources too, beside the tools, for a client that can subscribe:

| resource | what it has |
|---|---|
| `crane://pages` | the open pages |
| `crane://pages/{pageId}/console` | the console, as `list_console_messages` has it |
| `crane://pages/{pageId}/network` | the requests, as `list_network_requests` has them |
| `crane://pages/{pageId}/document` | the content as Markdown, as `get_page_markdown` has it |

`?after=<id>` behind the console's and the requests' leaves out what you have read (`msgid`, `reqid`).

A client that subscribes gets `notifications/resources/updated` when a read would give something else: by `resources/subscribe`, over stdio or on the stream of the session's `GET /mcp`, or in the version 2026-07-28 by `subscriptions/listen`, over either transport. Whether the agent then starts to work is its host's decision; one that does not has [`wait_for_event`](#waiting-for-what-a-page-does).

- **An update comes at most once a second for each resource**, and the last change is always told. The document's comes when its Markdown is another one, and not for each class that a script sets.
- **Nothing piles up for a client that does not read.** What waits for it is one word for each resource, 100 at most; an HTTP connection on which a write does not go on for 30 seconds is closed.
- **A page's resources go with the page.** A client that has asked for the list then hears `notifications/resources/list_changed`.
- A category that is switched off (`--no-category-debugging`, `-network`, `-content`) takes its resource with it, and `--slim` has none.

## Why a page is slow

`performance_start_trace` records what a page does while it loads, and says it in text: when its first byte came, when the first of its content was seen and when the largest, when its document and all of it were there, and what its thread was busy with in between. `performance_analyze_insight` has more of each of these, by its name:

| Insight | What it lists |
|---|---|
| `DocumentLatency` | how long the page's document took to come, with redirects |
| `MainThread` | the time of the page's thread, by scripts, styles, layout, parsing and garbage collection |
| `LongTasks` | each task of more than 50 ms: when, for how long, what was in it |
| `Functions` | the functions that took the most time by themselves, with file and line |
| `ForcedReflow` | the styles and layouts that a script had made in its middle, by script |
| `Requests` | the requests that took the longest |

By itself the trace loads the page anew and ends five seconds after the load. For what a page does on a click, begin with `reload: false` and `autoStop: false`, do it, and call `performance_stop_trace`. With `filePath` the whole trace is a file (`trace.json`, or `trace.json.gz`) that Chrome DevTools' Performance panel and Perfetto open.

The names of the insights are Crane's, but for `DocumentLatency` and `ForcedReflow`. chrome-devtools-mcp's others, and INP and CLS, are about frames that a person sees: Crane shows none and does not guess them.

## What a page downloads

A page may download at any moment: a click on a link to an archive, a button that makes a report, a script of its own. Crane saves it without asking, and the next tool's answer says so in a line of its own:

```
Downloaded report.pdf to /tmp/crane-downloads-5b1f.../report.pdf (48210 bytes).
```

**`list_downloads`**, a Crane addition too, lists them all, those still on their way among them, with the path, the size and the URL of each; its result carries `structuredContent` with the same.

- **Where:** a new folder in the temporary directory, which only you can read, one for each browser context (the default one, and each `isolatedContext` of `new_page`), or `--download-path=<dir>`. Crane keeps the files when it ends.
- **Names:** the server's (`Content-Disposition`), else the link's `download` attribute, else the URL's, without what could leave the folder, hide the file or make it read as another type. A file that is there is never overwritten: the next one is `report (1).pdf`.
- **How much:** 100 downloads and 1 GiB for each context, for a page can start downloads without end; `--max-downloads=<n>` and `--max-download-bytes=<n>` change that. One that does not fit is not saved, and the answer says why. Files that you take out of the folder make room again.

## Element input

`click`, `hover`, `drag`, `fill` and `fill_form` act on the element a snapshot uid names, through Crane's own trusted input pipeline (WebDriver's element origin): the events of a person's hand in their order, `isTrusted`, with the focus, `:hover` and `:active` that follow from them.

What Puppeteer's locator waits for, Crane waits for the same way: an element with no box (`display: none`) is acted on once it has one, a form control with a `disabled` attribute once it loses it, and a fill that cannot be made yet (a read-only field, a value the field does not take, no such option) is tried again every 100 ms; after the locator's timeout (5 s, times the CPU throttling rate) the answer is Chrome's "The element did not become interactive within the configured timeout."

The events of a click are at the centre of what the viewport shows of the element, from the boxes that Crane estimates. Where Chrome works from geometry the rest differs, as listed in the [MCP differential](https://crane-casa.github.io/crane/mcp/): nothing is scrolled into view first, an overlay never takes the click (the element is the target), and an element that hit testing would pass over (`pointer-events: none`, `visibility: hidden`, `inert`) is refused with the reason, where Chrome clicks whatever lies under the element's centre.
