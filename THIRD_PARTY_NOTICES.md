# Third-party notices

Crane is MIT-licensed (see `LICENSE`). This file ships beside `LICENSE` in every release archive, the program's and the library's alike. It lists the files of Crane's own source that derive from other projects ("Code translated from other engines"), everything a release compiles in or links ("Compiled into Crane"), and the full text of every license they are under ("License texts").

## Code translated from other engines

### `src/html/execcommand/visible_position.zig`

- Upstream project: Chromium (Blink), https://github.com/chromium/chromium
- Revision: `a7b97d6a9a7f7f897c77e2a6218e4cdcb136a099`
- Upstream files:
  - `third_party/blink/renderer/core/editing/visible_units.cc`
  - `third_party/blink/renderer/core/editing/editing_utilities.cc`
  - `third_party/blink/renderer/core/editing/position_units.cc`
- What was derived: the candidate and editing-boundary functions, `mostBackwardCaretPosition` through `previousPositionOf`. Each one names the Blink function it follows.
- License: BSD-2-Clause (Apple), text A below. Copyright lines:
  - `visible_units.cc`, `position_units.cc`: Copyright (C) 2004, 2005, 2006, 2007, 2008, 2009 Apple Inc. All rights reserved.
  - `editing_utilities.cc`: Copyright (C) 2004, 2005, 2006, 2007 Apple Inc. All rights reserved.

### `src/html/user_input.zig` (`filterNumberText`)

- Upstream project: Chromium (Blink), https://github.com/chromium/chromium
- Revision: `a7b97d6a9a7f7f897c77e2a6218e4cdcb136a099`
- Upstream file: `third_party/blink/renderer/core/html/forms/number_input_type.cc`, `NumberInputType::FilterBeforeTextInserted`
- License: BSD-3-Clause (Google), text B below. Copyright lines:
  - Copyright (C) 2010 Google Inc. All rights reserved.
  - Copyright (C) 2011 Apple Inc. All rights reserved.

### `src/runtime/engines/v8/cross_origin.zig` (`securityErrorMessage`)

- Upstream project: Chromium (Blink), https://github.com/chromium/chromium
- Revision: `671d6af90da4ab79e89cabbd7220cae70025cc11`
- Upstream files:
  - `third_party/blink/renderer/platform/bindings/exception_messages.cc`: `ExceptionMessages::AddContextToMessage`, `FailedToGetNamed`, `FailedToSetNamed`, `FailedToDeleteNamed`, `FailedToGetIndexed`, `FailedToSetIndexed`, `FailedToDeleteIndexed`, `OptionalNameProperty`, `OptionalIndexProperty`
  - `third_party/blink/renderer/core/frame/dom_window.cc`: `DOMWindow::SanitizedCrossDomainAccessErrorMessage`
- What was derived: the text of a cross-origin SecurityError's message - the access's context ("Failed to read a named property '<name>' from '<interface>': ") and the detail ("Blocked a frame with origin "<origin>" from accessing a cross-origin frame."), as message strings only.
- License: BSD-3-Clause. `exception_messages.cc`: text B below, with its own copyright line, Copyright (C) 2013 Google Inc. All rights reserved. `dom_window.cc`: Chromium's `LICENSE`, text C below (Copyright 2014 The Chromium Authors).

### `src/dom/history_traversal.zig` (`isBringingBack`)

- Upstream project: Chromium (Blink), https://github.com/chromium/chromium
- Revision: tag `160.0.8195.19`
- Upstream file: `third_party/blink/renderer/core/loader/frame_fetch_context.cc`: `DetermineFrameCacheMode`, `FrameFetchContext::ResourceRequestCachePolicy`
- What was derived: the rule by which what a page asks for while a step through the history brings it back is answered from the HTTP cache, a document's own load first and then those around it. No text of it.
- License: BSD-3-Clause (Google), text B below. Copyright line: Copyright (C) 2013 Google Inc. All rights reserved.

### `src/devtools/dom_editor.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `third_party/blink/renderer/core/inspector/dom_editor.cc`: `DOMEditor` and its actions (`RemoveChildAction`, `InsertBeforeAction`, `RemoveAttributeAction`, `SetAttributeAction`, `SetOuterHTMLAction`, `ReplaceChildNodeAction`, `SetNodeValueAction`)
  - `third_party/blink/renderer/core/inspector/inspector_history.cc`: `InspectorHistory` (`Perform`, `AppendPerformedAction`, `MarkUndoableState`, `Undo`, `Redo`, `Reset`) and `UndoableStateMark`
- What was derived: the DOM agent's undoable edits and their history, translated action by action.
- License: BSD-3-Clause (Google), text B below. Copyright line (both files): Copyright (C) 2012 Google Inc. All rights reserved.

### `src/devtools/dom_patch.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`; Chrome for Testing 157, the CDP pin's Chrome)
- Upstream file: `third_party/blink/renderer/core/inspector/dom_patch_support.cc`: `DOMPatchSupport::PatchDocument`, `PatchNode`, `InnerPatchNode`, `Diff`, `InnerPatchChildren`, `CreateDigest`, `InsertBeforeAndMarkAsUsed`, `RemoveChildAndMoveToNew`, `MarkNodeAsUsed`
- What was derived: DOM.setOuterHTML's digest-based patch (the diff of old and new children, the merges, the moves), translated function by function.
- License: BSD-3-Clause (Google), text B below. Copyright line: Copyright (C) 2012 Google Inc. All rights reserved.

### `src/html/file_selection.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream file: `net/base/mime_util.cc`: the tables `kPrimaryMappings` and `kSecondaryMappings` (the MIME type for a file extension that `GetWellKnownMimeTypeFromExtension` reads, and so Blink's `File::CreateForUserProvidedFile`)
- What was derived: the two tables' entries, in their order, as data.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2012 The Chromium Authors.

### `src/csp/violation_text.zig`, `src/devtools/refusals.zig` and `src/html/navigation/security_policies.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19`
- Upstream files:
  - `third_party/blink/renderer/core/frame/csp/csp_directive_list.cc` and `content_security_policy.cc`, and `services/network/public/cpp/content_security_policy/content_security_policy.cc`: what the console says of a violation (`src/csp/violation_text.zig`)
  - `third_party/blink/renderer/platform/loader/cors/cors_error_string.cc`, `third_party/blink/renderer/core/fetch/fetch_manager.cc` and `third_party/blink/renderer/core/loader/mixed_content_checker.cc`: what it says of a request that CORS or the rule of mixed content refused (`src/devtools/refusals.zig`)
  - `content/browser/renderer_host/ancestor_throttle.cc`: what it says of `X-Frame-Options` (`adherenceText` in `src/html/navigation/security_policies.zig`)
- What was derived: the texts of the messages, and which of them is for what.
- License: BSD-3-Clause. `content_security_policy.cc` in Blink and `mixed_content_checker.cc`: text B below, with their own copyright lines, Copyright (C) 2011 Google, Inc. All rights reserved. and Copyright (C) 2012 Google Inc. All rights reserved. The others: Chromium's `LICENSE`, text C below (Copyright 2014, 2016, 2018 and 2019 The Chromium Authors).

### `src/browser/beside_scripts.zig`, and the messages of a worker in `src/devtools/worker_relay.zig` and `src/devtools/domains/worker_runtime.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19`
- Upstream files, in `third_party/blink/renderer/core/inspector/`: `inspector_task_runner.cc`, `worker_thread_debugger.cc` and `worker_inspector_controller.cc`
- What was derived: the design. A client's message interrupts the script that runs on the thread it is for; while the debugger has a script paused, the thread runs such messages and nothing else; a worker's session has an inspector session of the worker's own thread, whose context is made known to it as the worker's realm is made.
- License: BSD-3-Clause. `worker_thread_debugger.cc` and `worker_inspector_controller.cc`: text B below, with their own copyright lines, Copyright (c) 2011 Google Inc. All rights reserved. and Copyright (C) 2011 Google Inc. All rights reserved. `inspector_task_runner.cc`: Chromium's `LICENSE`, text C below (Copyright 2015 The Chromium Authors).

### `src/webdriver/input.zig` (`countPress`)

- Upstream project: Chromium (ChromeDriver), https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19`
- Upstream file: `chrome/test/chromedriver/window_commands.cc` (`GetMouseClickCount`)
- What was derived: which presses are counted as one click after the other: the same button, 2 pixels away and 500 ms later at most.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2013 The Chromium Authors.

### `src/webdriver/element_state.zig` (`textOf`, `Lines`)

- Upstream project: Selenium, https://github.com/SeleniumHQ/selenium
- Revision: `5d90b1dce34154446da111e0c510d4c7e13f18ca`
- Upstream file: `javascript/atoms/dom.js` (`bot.dom.getVisibleText` and the functions that it takes its lines from)
- What was derived: the steps by which the text of an element is made: where a line begins and ends, what is shown, which white space stays. The W3C WebDriver standard names that function for "Get Element Text" (12.4.5).
- License: Apache-2.0, text G below. From the project's NOTICE file: Copyright 2011-2026 Software Freedom Conservancy, Copyright 2004-2011 Selenium committers.

### `src/dom/accessibility_roles.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`; Chrome for Testing 157, the CDP pin's Chrome)
- Upstream files:
  - `ui/accessibility/ax_enums.mojom`: `enum Role`, every name and its integer value (CDP's `chromeRole`)
  - `third_party/blink/renderer/core/html/aria_properties.json5`: each ARIA role's `internalRoles`, which `third_party/blink/renderer/build/scripts/make_ax_utilities.py` turns into `InternalRoleToAriaRole` (the ARIA name CDP sends as an AXNode's `role`)
- What was derived: the role enumeration with its values, and the internal-role-to-ARIA-name table, as data.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2018 The Chromium Authors (`ax_enums.mojom`); `aria_properties.json5` carries no header of its own and is under Chromium's `LICENSE` (Copyright The Chromium Authors).

### `src/devtools/mcp/schemas/tools.json`, `src/devtools/mcp/schemas/slim.json`

- Upstream project: chrome-devtools-mcp, https://github.com/ChromeDevTools/chrome-devtools-mcp
- Revision: tag `chrome-devtools-mcp-v1.13.0` (commit `b1e35e3ab1774664dfc66a2cb813a392535fe160`)
- Upstream files: `src/tools/*.ts` (the tool definitions: names, descriptions, input schemas, annotations; `slim.json`: those of `src/tools/slim/tools.ts`), as its own server serializes them in its `tools/list` answer
- What was derived: the definitions, copied without change, so Crane's built-in MCP server offers the same tools with the same schemas (lane mcp1; design `tmp/plans/mcp1-design.md` 2.3).
- License: Apache-2.0. Copyright lines: Copyright 2025 Google LLC, Copyright 2026 Google LLC. The license text is text G below, the Apache License 2.0 (and is kept beside the file in the source tree: `src/devtools/mcp/schemas/LICENSE`); the project has no NOTICE file.

### `src/devtools/mcp/*.zig`, `src/devtools/mcp/tools/*.zig` (translated)

- Upstream project: chrome-devtools-mcp, https://github.com/ChromeDevTools/chrome-devtools-mcp, tag `chrome-devtools-mcp-v1.13.0` (commit `b1e35e3ab1774664dfc66a2cb813a392535fe160`)
- Upstream files: `src/McpResponse.ts` (format, pagination, heap snapshot formatting, css styles formatting), `src/McpContext.ts`, `src/McpPage.ts` (getElementByUid, waitForTextOnPage, getMatchedStylesForUid), `src/ToolHandler.ts`, `src/tools/pages.ts`, `src/tools/console.ts`, `src/tools/script.ts`, `src/tools/network.ts`, `src/tools/snapshot.ts`, `src/tools/css.ts`, `src/TextSnapshot.ts`, `src/formatters/SnapshotFormatter.ts`, `src/formatters/CssFormatter.ts`, `src/collectors/PageCollector.ts`, `src/formatters/ConsoleFormatter.ts`, `src/formatters/RemoteObjectFormatter.ts`, `src/formatters/NetworkFormatter.ts`, `src/formatters/HeapSnapshotFormatter.ts`, `src/processors/HeapSnapshotManager.ts`, `src/utils/bytes.ts`, `src/devtools/DevtoolsUtils.ts` (SymbolizedError, waitForSourceMaps), `src/utils/WaitForHelper.ts`, `src/utils/url.ts`, `src/utils/text.ts`, `src/utils/pagination.ts`, `src/utils/resourceType.ts`, `src/utils/files.ts` (resolveCanonicalPath), `src/utils/logger.ts` (escapeForLog), `src/index.ts` (the roots: #combinedRoots, #updateRoots, #getContext), `src/tools/input.ts` (upload_file), `src/tools/emulation.ts` and `src/McpPage.ts` (emulate, emulationSettings), `src/McpResponse.ts` (the emulation lines), `src/tools/pages.ts` (resize_page), `src/LogpointManager.ts`, `src/formatters/LogpointFormatter.ts`, `src/tools/logpoints.ts` (set_logpoints), `src/devtools/DevtoolsUtils.ts` (createTargetUniverse), `src/tools/memory.ts` (takeHeapSnapshot, heap snapshot analysis tools), `src/utils/url.ts` (validateUrlPatterns, hasNamedGroup, hasPartialIpv4Hostname), `src/utils/network.ts` (validateUrlNotBlocked, validateNetworkUrl, fetchWithValidatedRedirects), `src/utils/logger.ts` (redactUrlForLogging), `src/McpPage.ts` (emulate's refusal under network blocking), `src/config/puppeteer-options.ts` (--blockedUrlPattern, --allowedUrlPattern)
- What was derived: the tools' behaviour and answer formats, translated statement by statement into Zig where the output must match (the differential suite compares the two servers); the evaluate_script wrapper function's JavaScript is copied; the path policy (paths.zig: validatePath, saveFile, ensureExtension, loadResource, validateAndResolvePathOrUrl) translated the same way.
- License: Apache-2.0, text G below. Copyright line: Copyright 2025 Google LLC, Copyright 2026 Google LLC.

### `src/devtools/mcp/tools/performance.zig`, `src/devtools/mcp/trace_report.zig`

- Upstream project: chrome-devtools-mcp, https://github.com/ChromeDevTools/chrome-devtools-mcp, tag `chrome-devtools-mcp-v1.17.0` (commit `926947a31681`)
- Upstream files: `src/tools/performance.ts` (`startTrace`, `stopTrace`, `analyzeInsight`, `stopTracingAndAppendOutput`), `src/processors/PerformanceTrace.ts` (`getTraceSummary`, `getInsightOutput`)
- What was derived: the steps of the three tools, their sentences, and the headings of a trace's summary. What an insight says is Crane's own.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2025 The Chromium Authors.

### `src/devtools/mcp/source_map.zig`, `src/devtools/mcp/js_scopes.zig`, `src/devtools/mcp/logpoints.zig`, `src/devtools/mcp/heap_snapshot.zig`, `src/devtools/mcp/heap_formatter.zig`, `src/devtools/mcp/css_styles.zig` (reproduced)

- Upstream project: Chrome DevTools Frontend (`devtools-frontend`, bundled in `chrome-devtools-mcp` v1.13.0), https://chromium.googlesource.com/devtools/devtools-frontend
- Upstream files: `front_end/core/sdk/SourceMap.ts` (`parseSourceMap`, `SourceMap`, `SourceMapEntry`, `TokenIterator`, `findEntry`, `findEntryRanges`, `sourceLineMapping`, `findReverseEntries`, `compatibleForURL`), `front_end/core/sdk/SourceMapRangeMappings.ts` (`decodeRangeMappings`, `interpolateOriginalPosition`), `front_end/core/common/ParsedURL.ts` (`ParsedURL.completeURL`, `ParsedURL.isRelativeURL`, `normalizePath`), `front_end/core/sdk/SourceMapManager.ts`, `front_end/core/sdk/Script.ts` (`isInlineScript`, `rawLocationToRelativeLocation`, `relativeLocationToRawLocation`), `front_end/models/bindings/CompilerScriptMapping.ts`, `front_end/models/bindings/DebuggerWorkspaceBinding.ts` (`normalizeUILocation`), `front_end/models/breakpoints/BreakpointManager.ts` (`Breakpoint`, `ModelBreakpoint`, `Storage.computeId`, `backendCondition`), `front_end/models/source_map_scopes/NamesResolver.ts` (`findScopeChain`, `scopeIdentifiers`, `resolveScope`, `resolveSourceName`, `extractIdentifier`, `toScopeVariableMapping`, `allVariablesAtPosition`), `front_end/entrypoints/formatter_worker/ScopeParser.ts` (lexical scope tree and binding analysis), `front_end/entrypoints/formatter_worker/Substitute.ts` (`computeSubstitutionMap`, `substituteExpression`), `front_end/models/heap_snapshot/HeapSnapshotModel.ts` (`Node`, `Edge`, `StaticData`: the serialized items' shapes), `front_end/entrypoints/heap_snapshot_worker/HeapSnapshot.ts`, `front_end/entrypoints/heap_snapshot_worker/JSHeapSnapshot.ts`, and `front_end/entrypoints/heap_snapshot_worker/ContextAnalyzer.ts` (V8 heap snapshot graph, retainers, DOM detachedness propagation, shallow size transfer, Lengauer-Tarjan dominators and retained sizes, BFS distances, interface inference, native context attribution, statistics, aggregates, filters, edge/retainer providers, retaining paths, duplicate strings, object queries, cross-snapshot diff, closure context dead-field analysis), `front_end/core/sdk/CSSMatchedStyles.ts` (`cleanUserAgentPayload`, `NodeCascade`, `DOMInheritanceCascade`, property overload state), `front_end/core/sdk/DOMModel.ts` (`DOMNode.simpleSelector`), `front_end/core/i18n/ByteUtilities.ts` and `front_end/core/i18n/NumberFormatter.ts` (`formatBytesToKb`)
- What was derived: Source Map V3 parsing, URL completion, forward/reverse lookup, workspace normalization, breakpoint state management, minified variable name resolution and expression substitution, and V8 heap snapshot analysis and byte formatting reproduced in Zig.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright The Chromium Authors.

### `src/devtools/mcp/network.zig` `allowed_headers` (copied)

- Upstream project: Chrome DevTools Frontend (`devtools-frontend`), https://chromium.googlesource.com/devtools/devtools-frontend, commit `9ce9e7a16f1910fdf263b030fbc6521b833fb48d` (the `third_party/devtools-frontend` submodule of `chrome-devtools-mcp` v1.13.0)
- Upstream file: `front_end/models/ai_assistance/data_formatters/NetworkRequestFormatter.ts` (`allowedHeaders`, `allowHeader`, `sanitizeHeaders`)
- What was derived: the allowlist of header names whose values `--redactNetworkHeaders` keeps (copied, as data), and the rule that every other header's value reads `<redacted>` (reproduced).
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2025 The Chromium Authors.

### `src/devtools/mcp/console.zig`, `src/devtools/mcp/network.zig`, `src/devtools/mcp/tools/script.zig`, `src/devtools/mcp/snapshot.zig`, `src/devtools/mcp/elements.zig`, `src/devtools/mcp/query.zig`, `src/devtools/mcp/tools/snapshot.zig`, `src/devtools/mcp/tools/input.zig`, `src/devtools/mcp/tools/emulation.zig` (translated)

- Upstream project: Puppeteer, https://github.com/puppeteer/puppeteer, npm `puppeteer-core` 25.17.0
- Upstream files: `src/cdp/utils.ts` (createConsoleMessage, valueFromJSHandle, valueFromRemoteObjectReference, valueFromPrimitiveRemoteObject, createEvaluationError, getErrorDetails), `src/cdp/Page.ts` (#onConsoleAPI, #onLogEntryAdded, captureHeapSnapshot), `src/cdp/ExecutionContext.ts` (#evaluate, rewriteError), `src/cdp/HTTPRequest.ts`, `src/cdp/HTTPResponse.ts`, `src/cdp/NetworkManager.ts` (setUserAgent, setExtraHTTPHeaders, emulateNetworkConditions), `src/cdp/PredefinedNetworkConditions.ts`, `src/cdp/EmulationManager.ts` (emulateViewport, emulateCPUThrottling, setGeolocation, emulateMediaFeatures), `src/util/httpUtils.ts` (normalizeHeaderValue), `src/cdp/Accessibility.ts` (snapshot, AXNode: isInteresting, isLeafNode, serialize), `src/cdp/ElementHandle.ts` (queryAXTree, contentFrame, uploadFile - its two evaluated callbacks copied from `lib/puppeteer/cdp/ElementHandle.js`), `src/cdp/IsolatedWorld.ts` (adoptBackendNode), `src/cdp/FrameManager.ts` (the worlds of a frame's contexts), `src/common/AriaQueryHandler.ts` (parseARIASelector), `src/common/QueryHandler.ts`, `src/api/locators/locators.ts` (RaceLocator's timeout, RETRY_DELAY, retryAndRaceWithSignalAndTimer; copied as page functions into `tools/input.zig`: #waitForEnabledIfNeeded's condition and #fill's classification, typeable step and fillDirectly), `src/api/ElementHandle.ts` (copied as page functions into `tools/input.zig`: select, focus), `src/cdp/TargetManager.ts` (#maybeSetupNetworkConditions, isUrlAllowed: the URL rules each attached session gets)
- What was derived: how Puppeteer turns CDP events and answers into console messages, requests, responses, evaluation errors, accessibility snapshots and text queries - the model chrome-devtools-mcp's formatters print - translated into Zig; and the locator's waits and fills (tag `puppeteer-core-v25.17.0`, commit f255d2374e24a24880d4c37582d53f422377c7d4), whose page functions `tools/input.zig` copies, their throws answered as values so an attempt can be made again (lane mcp3, 2026-11-27).
- License: Apache-2.0, text G below. Copyright lines: Copyright 2017 Google Inc., Copyright 2018 Google Inc. (Accessibility), Copyright 2019 Google Inc. (ElementHandle, IsolatedWorld), Copyright 2020 Google Inc. (AriaQueryHandler), Copyright 2023 Google Inc. (QueryHandler; src/api/locators/locators.ts and src/api/ElementHandle.ts at puppeteer-core-v25.17.0); the published `lib/puppeteer/api/locators/locators.js` carries no line of its own and is under Puppeteer's LICENSE (Apache-2.0).

### `src/devtools/mcp/injected/text_query.js` (copied)

- Upstream project: Puppeteer, https://github.com/puppeteer/puppeteer, npm `puppeteer-core` 25.17.0
- Upstream files: `lib/puppeteer/injected/TextContent.js` and `lib/puppeteer/injected/TextQuerySelector.js` (built from `src/injected/TextContent.ts` and `src/injected/TextQuerySelector.ts`)
- What was derived: the code, copied without change but for its `export` keywords, joined into one expression that returns `textQuerySelectorAll` - what Puppeteer's `text/` query runs in a frame's utility world (wait_for).
- License: Apache-2.0, text G below. Copyright line: Copyright 2022 Google Inc.

### `tests/wpt_runner/resources/testdriver-vendor.js` and `tests/wpt_runner/resources/testharnessreport.js` (wptrunner's testdriver client; copied)

- Upstream project: web-platform-tests, https://github.com/web-platform-tests/wpt
- Revision: `dbb019b7c929ad7a7f49ae83b06ac45f8bcc062b` (the revision of Crane's WPT checkout)
- Upstream files: `tools/wptrunner/wptrunner/executors/message-queue.js` and `tools/wptrunner/wptrunner/testdriver-extra.js`, whole
- What was derived: both files, copied without change between BEGIN and END lines into the vendor file the runner serves at /resources/testdriver-vendor.js, and message-queue.js into the runner's testharnessreport.js - as wptrunner serves them with testdriver.js and its report (environment.py get_routes). They turn a test_driver call into the action message wptrunner's executor reads from the page; Crane's runner reads and runs it through its WebDriver remote end as wptrunner's executor does (lanes loaf2, queue 53, and vendor1, GH #283). A test in tests/wpt_runner/wpt_server.zig fails when the copies differ from the WPT checkout's files.
- License: BSD-3-Clause, text D below. Copyright line: Copyright © web-platform-tests contributors.

### `src/devtools/mcp/json_error.zig` (translated)

- Upstream project: V8, https://github.com/v8/v8
- Revision: tag `14.1.146.11` (the V8 of Node v25.2.1, which runs chrome-devtools-mcp, the reference of Crane's MCP server, on the differential's host)
- Upstream files: `src/json/json-parser.cc` and `src/json/json-parser.h` (`JsonParser::ParseJson`, `ParseJsonValueRecursive`, `ParseJsonObject`, `ParseJsonArray`, `ScanLiteral`, `ParseJsonNumberAsDoubleOrSmi`, `ScanJsonString`, `ScanJsonPropertyKey`, `ScanUnicodeCharacter`, `SkipWhitespace`, `Expect`, `ExpectNext`, `Check`, `ReportUnexpectedCharacter`, `ReportUnexpectedToken`, `LookUpErrorMessageForJsonToken`, `GetErrorMessageWithEllipses`, `IsSpecialString`, `CalculateFileLocation`, `GetOneCharJsonToken`, `GetJsonScanFlags`), `src/common/message-template.h` (the `JsonParse*` templates)
- What was derived: where JSON.parse finds a syntax error and the SyntaxError message V8 writes for it (lane mcp4, queue item 37), translated into Zig with the value building left out.
- License: BSD-3-Clause, V8's `LICENSE`, text E below. Copyright line: Copyright 2016 the V8 project authors. All rights reserved.

### `src/devtools/mcp/ajv.zig` (translated)

- Upstream project: ajv, https://github.com/ajv-validator/ajv
- Revision: tag `v6.15.0` (the ajv chrome-devtools-mcp v1.13.0 bundles, per its `third_party/THIRD_PARTY_NOTICES`)
- Upstream files: `lib/compile/rules.js`, `lib/compile/util.js` (`checkDataType`, `getProperty`, `escapeQuotes`, `schemaHasRules`, `ucs2length`), `lib/ajv.js` (`errorsText`), and the keyword templates `lib/dotjs/validate.jst`, `_limit.jst`, `_limitItems.jst`, `_limitLength.jst`, `_limitProperties.jst`, `multipleOf.jst`, `items.jst`, `contains.jst`, `uniqueItems.jst`, `required.jst`, `dependencies.jst`, `properties.jst`, `const.jst`, `enum.jst`, `not.jst`, `anyOf.jst`, `oneOf.jst`, `allOf.jst`, `if.jst`, `ref.jst`
- What was derived: the order ajv checks a JSON Schema's keywords in, where it stops, the data paths and the English messages of its errors (lane mcp4, [ruling mcp4-4]), translated into Zig.
- License: MIT, text F below. Copyright line: Copyright (c) 2015-2017 Evgeny Poberezkin.

### `src/platform/kit/curl/boringssl/verify.cc` (reproduced)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src, tag `157.0.8103.51`
- Upstream files: `net/cert/cert_verify_proc_builtin.cc` (`TryBuildPath`, `kMinRsaModulusLengthBits`, `kPathBuilderIterationLimit`, `PathBuilderDelegateImpl`'s `SimplePathBuilderDelegate` base and its `CheckPathAfterVerification`), `net/cert/internal/revocation_checker.cc` (`CheckChainRevocationUsingCRLSet`) and `net/cert/x509_util.cc` (`DefaultParseCertificateOptions`)
- What was derived: how Chrome runs BoringSSL's pki path builder for a TLS server's certificates - the trust store, the server's certificates as an issuer source, KeyPurpose SERVER_AUTH, anyPolicy, an iteration limit of 20, a 1024-bit RSA floor, no SHA-1, serial numbers over 20 bytes accepted, the list of refused keys asked for each certificate of a path - reproduced in Crane's C++ over BoringSSL's pki (pinned, Apache-2.0; see below).
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2017 The Chromium Authors (`cert_verify_proc_builtin.cc`, `revocation_checker.cc`), Copyright 2012 The Chromium Authors (`x509_util.cc`).

### `src/platform/kit/curl/boringssl/cert_verify_proc_blocklist.inc` (copied)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src, commit `c80ad2f090de23cbc87c75d9ad13642e3e626717` of its main branch (December 26, 2026)
- Upstream file: `net/cert/cert_verify_proc_blocklist.inc`
- What was copied: the file, unchanged below four lines of Crane's: the SHA-256 of 109 public keys that no certificate may have, and of 11 that belong to programs which read along.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2016 The Chromium Authors.

### `src/platform/kit/curl/chrome_tls.zig` (reproduced)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src, tag `157.0.8103.51`
- Upstream files: `net/socket/ssl_client_socket_impl.cc` (`SSLContext::SSLContext`, `SSLClientSocketImpl::Init`, `kVerifyPrefs`, `ConfigureEch`), `net/ssl/cert_compression.cc` (`DecompressBrotliCert`, `ConfigureCertificateCompression`), `net/ssl/ssl_config_service.cc` (`ShouldAdvertiseTrustAnchorIDs`, `SelectAllTrustAnchorIDs`), `net/http/http_network_session.cc` (ALPS for HTTP/2 with empty data), `net/socket/connect_job_params_factory.cc` (the proxy hop's TLS)
- What was derived: the BoringSSL settings Chrome gives each TLS connection - groups and key shares, the cipher list, the signature algorithm preferences, ALPS, OCSP and SCT requests, ECH GREASE, extension permutation, trust anchor IDs, GREASE, Brotli certificate decompression - reproduced in Zig over BoringSSL's API.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2012 The Chromium Authors (`ssl_client_socket_impl.cc`, `ssl_config_service.cc`, `http_network_session.cc`), Copyright 2020 The Chromium Authors (`cert_compression.cc`), Copyright 2024 The Chromium Authors (`connect_job_params_factory.cc`).

### `src/platform/kit/curl/chrome_trust_anchor_ids.zig` (copied data)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src, tag `157.0.8103.51`
- Upstream file: `net/data/ssl/chrome_root_store/root_store.textproto` (version_major 42)
- What was copied: the 28 `trust_anchor_id` values of its `trust_anchors` and `additional_certs` entries, with each entry's `sha256_hex`.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright The Chromium Authors.

### `src/fetch/internal/load_priority.zig` (`adjust`, `loadsIncrementally`)

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.51` (commit `653674df293788cf4932c40d914e9e15b41a2d31`)
- Upstream file: `third_party/blink/renderer/platform/loader/fetch/resource_request_utils.cc`: `AdjustPriorityWithPriorityHintAndRenderBlocking`, `ShouldLoadIncremental`
- What was derived: what `fetchpriority` and a block of the rendering do to the priority of a load, and which kinds of resources are of use as they arrive, translated into Zig.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2023 The Chromium Authors.

### `src/fetch/network/host_rules.zig` (reproduced)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19` (commit `5a8465c2f0d8`)
- Upstream files: `net/base/host_mapping_rules.cc` and `net/dns/mapped_host_resolver.cc`
- What was derived: the grammar of `--host-resolver-rules` and which of its rules counts for a host, written anew in Zig.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2010 The Chromium Authors (`host_mapping_rules.cc`), Copyright 2012 The Chromium Authors (`mapped_host_resolver.cc`).

### `src/fetch/network/header_map_order.zig` (`rapidhashFolded`; translated)

- Upstream project: rapidhash, https://github.com/Nicoshev/rapidhash, as Chromium carries it
- Revision: Chromium tag `157.0.8103.51`, `third_party/rapidhash/rapidhash.h` (`rapidhash_internal`, `rapid_mix`, `rapid_mul128`, `RAPID_SEED`, `rapid_secret`), as Blink reads a name for it: byte by byte, in lower case
- What was derived: the hash Blink's HTTPHeaderMap keys a header name by, so Crane can send a document's request fields in the order Chrome's renderer does (lane net2, queue 247), translated into Zig. Of the map itself three facts are taken, on which the order depends: it begins with 8 buckets, a name that finds its bucket taken goes on in steps of 1, 2, 3, and there are twice as many buckets once half are used.
- License: BSD-2-Clause; the notice is reproduced in full at the translated block, and the same copyright line and BSD-2-Clause terms are text AL below (rapidhash's LICENSE, from V8's copy of rapidhash). Copyright line: Copyright (C) 2024 Nicolas De Carli (based on 'wyhash', by Wang Yi).

### `src/picture/glyphs/fitting.zig` (translated)

- Upstream project: Blood Browser, https://github.com/context-dot-dev/blood-browser
- Revision: commit `7de0bf2`
- Upstream file: `pkg/paint/grid_fit.blood`
- What was derived: how the outline of a small letter is moved up or down until its edges are on whole pixels: which heights of a font count, how a letter's level edges are found and paired, and where each goes. Translated into Zig, with changes. (The slope under 1 of 14 that counts as level, and the rounding up from 24 of 64, are FreeType's: `src/autofit/afhints.c`, `aflatin.c`.)
- License: MIT, text F below. Copyright line: Copyright (c) 2026 Context.dev and Blood Browser contributors.

### `src/picture/box/controls.zig` (`bullet`)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src, commit `737cb2dcd43e1ba918550a15f8336fa6d610b0ed`
- Upstream file: `third_party/blink/renderer/core/layout/list/list_marker.cc` (`ListMarker::RelativeSymbolMarkerRect`, `ListMarker::InlineMarginsForOutside`)
- What was derived: how large the dot before a list item is and where it stands: the rules and their numbers.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright The Chromium Authors.

### `src/picture/glyphs/arabic.zig`, `src/picture/glyphs/syllables.zig`, `src/picture/glyphs/syllable_letters.zig`, `src/picture/glyphs/mainland.zig`, `src/picture/glyphs/universal.zig`, `src/picture/glyphs/morx.zig` and `src/picture/glyphs/rules.zig` (HarfBuzz's shapers; translated)

- Upstream project: HarfBuzz, https://github.com/harfbuzz/harfbuzz
- Revision: tag `15.2.0` (`c2bc661cece7bfa8196d0e6e82902379e3ce321f`)
- Upstream files: `src/hb-ot-shaper-arabic.cc`, `src/hb-ot-shape.cc`, `src/hb-ot-shaper-indic.cc`, `src/hb-ot-shaper-indic-machine.rl`, `src/hb-ot-shaper-vowel-constraints.cc`, `src/hb-ot-shaper-khmer.cc`, `src/hb-ot-shaper-khmer-machine.rl`, `src/hb-ot-shaper-myanmar.cc`, `src/hb-ot-shaper-myanmar-machine.rl`, `src/hb-ot-shaper-thai.cc` (the sign of an AM), `src/hb-ot-shaper-use.cc`, `src/hb-ot-shaper-use-machine.rl`, `src/hb-ot-shape-normalize.cc`, `src/gen-indic-table.py`, `src/gen-use-table.py`, `src/hb-aat-layout-morx-table.hh`, `src/hb-ot-layout-gsubgpos.hh`, `src/OT/Layout/GSUB/*.hh` and `src/OT/Layout/GPOS/*.hh`
- What was derived: which shape a letter of Arabic, Syriac, N'Ko or Mandaic has between those beside it, the features of a font in the order that they are applied to a word of these, and how two of its letters are one stroke on a line that goes to the left; how a word of Devanagari, Bengali, Gurmukhi, Gujarati, Odia, Tamil, Telugu, Kannada, Malayalam, Khmer, Burmese, Thai, Lao, Sinhala, Tibetan, Javanese or one of fifty more scripts becomes the letters that a font has for it: the grammar of a syllable, which letter is its main one, where the others go before and after the font's rules are applied, which rules those are and in which order; how a rule is matched past marks and joiners; and, of the rules in Apple's fonts, the two kinds that change the order of letters and put new ones between them. Translated into Zig, with changes.
- License: the "Old MIT" license, text BA below: the header of each file that has one; the files of `src/OT/Layout`, `src/gen-indic-table.py` and `src/gen-use-table.py` have none, and HarfBuzz's COPYING is theirs. Copyright lines: Copyright © 2011,2012,2013 Google, Inc.; Copyright © 2017 Google, Inc.; Copyright © 2015 Mozilla Foundation; Copyright © 2015 Google, Inc.; Copyright © 2007,2008,2009,2010 Red Hat, Inc.; Copyright © 2010,2012 Google, Inc.; Copyright © 2009,2010 Red Hat, Inc.; Copyright © 2010,2011,2012 Google, Inc., and those that the text lists.
- The pairs of vowels that are no syllable (`isApart`) are data of Microsoft's, `src/ms-use/IndicShapingInvalidCluster.txt` there, from which `src/hb-ot-shaper-vowel-constraints.cc` is generated, and so are the additions to Unicode's classes by which `src/picture/glyphs/universal.zig` is made (`src/ms-use/IndicSyllabicCategory-Additional.txt` and `IndicPositionalCategory-Additional.txt`): MIT, text BB below (`src/ms-use/COPYING`). Copyright line: Copyright (c) Microsoft Corporation.

### `src/picture/glyphs/arabic_marks.zig`

- Upstream project: HarfBuzz, https://github.com/harfbuzz/harfbuzz
- Revision: commit `a51c496781d72d28e5c0960824a870980e918691`
- Upstream file: `src/hb-ot-shaper-arabic.cc`: `reorder_marks_arabic`
- What was derived: which marks of a letter are drawn first, those that UTR #53 calls modifier combining marks. The code is Crane's own.
- License: HarfBuzz's own notice, text AZ below. Copyright line: Copyright (C) 2010,2012 Google, Inc.

### `src/platform/kit/html_layout/text_writer.zig`

- Upstream project: HarfBuzz, https://github.com/harfbuzz/harfbuzz
- Revision: commit `58eaae731ba63a1aa3218f32f044dc090bc55847`
- Upstream file: `src/hb-ot-shape-fallback.cc`: `position_mark`
- What was derived: where a mark stands over or under its letter in a font that says nothing of it, and the sixteenth of an em between the two (`Writer.standOn`). The code is Crane's own.
- License: HarfBuzz's own notice, text AZ below. Copyright line: Copyright (C) 2011,2012 Google, Inc.

### `src/platform/kit/html_layout/page_text.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: commit `44c84fe2e2085e680fabe848e6d77968462b01a9`
- Upstream file: `third_party/blink/renderer/core/layout/inline/line_truncator.cc`: `LineTruncator`
- What was derived: which letters of a line that is too long stay beside its "…", and that an inline-block or a picture on it is seen as a whole or not at all (`Cuts`). The code is Crane's own.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2018 The Chromium Authors.

### `src/platform/kit/html_layout/math.zig` and `src/platform/kit/html_layout/math_parts.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: commit `b04f4abb56c0`
- Upstream files: those of `third_party/blink/renderer/core/layout/mathml/`, and the elements of `third_party/blink/renderer/core/mathml/`
- What was derived: the order in which the boxes of a formula ask one another (who says what an operator is, and which boxes are laid out again to be as large as the others), and where the specification's text is read as those files read it. The sums are the specification's. The code is Crane's own.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2019 The Chromium Authors; Copyright 2020 The Chromium Authors; Copyright 2022 The Chromium Authors.

### `src/platform/kit/html_layout/inline.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: commits `bb236b6ee6027fb444e21870720d9d317d389f2f` and `fbb04f146ee34b0ab5129e53b4c8574ecec33d0d`
- Upstream files: `third_party/blink/renderer/core/layout/inline/paragraph_line_breaker.cc` (`ParagraphLineBreaker::AttemptParagraphBalancing`) and `score_line_breaker.cc` (`ScoreLineBreaker`)
- What was derived: that balanced lines are those of the narrowest box with as many of them, which a search finds, and how many lines `text-wrap-style: pretty` looks at (`Breaker.choose`). The code is Crane's own.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line (both files): Copyright 2023 The Chromium Authors.

### `tools/llvm_parts/lines.zig`, `tools/llvm_parts/cut.zig`, `tools/llvm_parts/split.zig`, `tools/llvm_parts/records.zig` and `tools/release/counted_profile.zig` (followed)

- Upstream project: LLVM, https://github.com/llvm/llvm-project
- Revision: tag `llvmorg-22.1.8`, commit `ca7933e47d3a3451d81e72ac174dcb5aa28b59d1`
- Upstream files:
  - of all five: `llvm/include/llvm/Bitcode/LLVMBitCodes.h`, `llvm/lib/Bitcode/Writer/BitcodeWriter.cpp`, `llvm/lib/Bitcode/Writer/ValueEnumerator.cpp`
  - of `lines.zig`: `llvm/lib/IR/DebugInfo.cpp` (`stripNonLineTableDebugInfo`), `llvm/include/llvm/IR/DebugInfoMetadata.h` (`DICompileUnit::DebugEmissionKind`), `llvm/lib/CodeGen/AsmPrinter/DwarfUnit.cpp` (`applySubprogramAttributes`)
  - of `cut.zig`: `llvm/lib/Transforms/Utils/SplitModule.cpp` (`SplitModule`)
  - of `counted_profile.zig`: `llvm/include/llvm/ProfileData/InstrProfData.inc`, `llvm/include/llvm/ProfileData/InstrProf.h` (`IndexedInstrProf`), `llvm/include/llvm/Support/OnDiskHashTable.h`, `llvm/lib/ProfileData/ProfileSummaryBuilder.cpp` (`DefaultCutoffsData`, `computeDetailedSummary`)
- What was derived: the numbers of the blocks, records and fields in LLVM's files, and which of them name a type, a value or another record; which records of the debug information the lines of a program need; how a program is divided into files, and what goes to which; the form of a profile of counts, and the shares for which its summary is made. Written in Zig over the files themselves, without LLVM's classes. These are tools of the build: no release has them in it.
- License: LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below). The heads of the files have no copyright line: "Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions."

### `src/dom/smil/timed_element.zig`, `src/dom/smil/time_container.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: the commits below, the last to change each file before it was read on November 20, 2026
- Upstream files:
  - `third_party/blink/renderer/core/svg/animation/svg_smil_element.cc` at `33bd0efe06814ca49478e50fbd9c5665d28c1023`: `SVGSMILElement`: `ResolveInterval`, `ResolveActiveEnd`, `RepeatingDuration`, `UpdateInterval`, `HandleIntervalRestart`, `DiscardOrRevalidateCurrentInterval`, `UpdateActiveState`, `CalculateProgressState`, `ComputeSeekEvents`, `InstanceListChanged`, `AddedToTimeContainer`, `NotifyDependents` and the functions that they call
  - `third_party/blink/renderer/core/svg/animation/smil_time_container.cc` at `41ed90601fba76b9bb7f719f6b6538eea67df10d`: `SMILTimeContainer`: `UpdateIntervals`, `UpdateTimedElements`, `PrepareSeek`, `Elapsed`, `SetElapsed`, `Pause`, `Unpause`
- What was derived: how a timed element's intervals are found and looked at again, its active state and its progress, and how the elements of a timeline are visited, function by function.
- License: BSD-2-Clause, text AU below. Copyright line (both files): Copyright (C) 2008 Apple Inc. All rights reserved.

### `src/platform/kit/image_decoding/bmp.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: commit `531e7e7f7635598ff4f361abe06921ad0bb84402`, the last to change the file before it was read on October 12, 2026
- Upstream file: `third_party/blink/renderer/platform/image-decoders/bmp/bmp_image_reader.cc`: `ReadInfoHeader`, `IsInfoHeaderValid`, `ProcessInfoHeader`, `ProcessBitmasks`, `ProcessRLEData`, `ProcessNonRLEData`
- What was derived: which headers and formats of a bitmap are accepted, the order of the checks, and how the runs, the masks and the alpha are read.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2008 The Chromium Authors.

### `src/devtools/domains/dom.zig`, `src/devtools/dom_search.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream file: `third_party/blink/renderer/core/inspector/inspector_dom_agent.cc`: `InspectorDOMAgent`: `BuildObjectForNode`, `BuildArrayForContainerChildren`, `NodeForPath`, `PushNodePathToFrontend`, `describeNode`, `resolveNode`, `getFrameOwner`, `setAttributesAsText`, `getContainerForNode`, `DidInsertDOMNode`, `DOMNodeRemoved`, `DidInvalidateStyleAttr`, `InvalidateFrameOwnerElement`, `PseudoElementDestroyed`, `performSearch`, and `NextNodeWithShadowDOMInMind`
- What was derived: what a node is told as, which events a change of the document makes, and the three passes of a search, function by function.
- License: BSD-3-Clause, text AW below. Copyright lines: Copyright (C) 2009 Apple Inc. All rights reserved. Copyright (C) 2011 Google Inc. All rights reserved. Copyright (C) 2009 Joseph Pecoraro.

### `src/devtools/domains/dom_snapshot.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `third_party/blink/renderer/core/inspector/inspector_dom_snapshot_agent.cc`: `InspectorDOMSnapshotAgent`, `VisitNode` among it
  - `third_party/blink/renderer/core/inspector/legacy_dom_snapshot_agent.cc`: `LegacyDOMSnapshotAgent`
- What was derived: the walk over a document and the form of both snapshots, function by function.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line (both files): Copyright 2017 The Chromium Authors.

### `src/devtools/domains/css.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `third_party/blink/renderer/core/inspector/inspector_css_agent.cc`: `InspectorCSSAgent`
  - `third_party/blink/renderer/core/inspector/inspector_style_sheet.cc`: `InspectorStyleSheet`, `InspectorStyleSheetForInlineStyle`
- What was derived: what each command answers and in which order it checks, and the texts of the errors.
- License: BSD-2-Clause, text AV below. Copyright line (both files): Copyright (C) 2010, Google Inc. All rights reserved.

### `src/devtools/domains/page.zig`, `src/devtools/screencast.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: commit `0df9dbc6bf4b265f6df3f0070d8696d409825c6f`, the last to change both files before they were read on November 22, 2026; the functions of the screencast at `8b6a04becbc8`, read on December 31, 2026
- Upstream files:
  - `content/browser/devtools/protocol/page_handler.cc`: `PageHandler`: `Navigate`, `GetNavigationHistory`, `StartScreencast`, `StopScreencast`, `ScreencastFrameAck`, `OnFrameFromVideoConsumer`, `DetermineSnapshotSize`, `BuildScreencastFrameMetadata`, and the tables `TransitionTypeName`, `NotRestoredReasonToProtocol`, `BlocklistedFeatureToProtocol`, `MapNotRestoredReasonToType`
  - `third_party/blink/renderer/core/inspector/inspector_page_agent.cc`: `InspectorPageAgent`: `setLifecycleEventsEnabled`, `getLayoutMetrics`, `FileChooserOpened`, `WindowOpen`, and the table `ClientNavigationReasonToProtocol`
- What was derived: what the commands answer, the names in the tables and the texts of the errors.
- License: BSD-3-Clause. `page_handler.cc`: Chromium's `LICENSE`, text C below (Copyright 2014 The Chromium Authors). `inspector_page_agent.cc`: text B below, with its own copyright line, Copyright (C) 2011 Google Inc. All rights reserved.

### `src/devtools/domains/emulation.zig`, `src/devtools/domains/input.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: the commits below, the last to change each file before it was read on November 22, 2026
- Upstream files:
  - `content/browser/devtools/protocol/emulation_handler.cc` at `fd3e994ba46d1fa4097a44c20695f481849f7bf3`: `EmulationHandler`: `SetDeviceMetricsOverride`, `SetUserAgentOverride`, `SetGeolocationOverride`
  - `third_party/blink/renderer/core/inspector/inspector_emulation_agent.cc` at `77b2a3c590a27ff14e66c53d3fac36128cd47ca5`: `InspectorEmulationAgent`: `setEmulatedMedia`, `setUserAgentOverride`, `setTimezoneOverride`
  - `content/browser/devtools/protocol/input_handler.cc` at `1573cd1f5f856a297a2071f6a1d3a563cad0e98b`: `CreateWebTouchEvents`, `CreateWebMouseEvent`, `ValidatePointerEventProperties`, `InputHandler::StartDragging`
- What was derived: the checks of a command's parameters, their order, and the texts of the errors.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2015 The Chromium Authors (`emulation_handler.cc`, `inspector_emulation_agent.cc`), Copyright 2014 The Chromium Authors (`input_handler.cc`).

### `src/devtools/domains/webauthn.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: commit `eee4adb4dbb6b75d4778f5a5e6d75cfa45e6e5d4`, the last to change the file before it was read in November 2026
- Upstream file: `content/browser/devtools/protocol/webauthn_handler.cc`: `WebAuthnHandler`: `AddVirtualAuthenticator`, `SetCredentialProperties`, `SetResponseOverrideBits` and the other commands, and `BuildCredentialFromRegistration`
- What was derived: what each command checks, what it does to the virtual authenticators, and the texts of the errors.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2019 The Chromium Authors.

### `src/devtools/cookies.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `content/browser/devtools/protocol/network_handler.cc`: `BuildCookie`, `MakeCookieFromProtocolValues`, `ComputeCookieURLs`, `FilterCookies`, and the cookie commands of `NetworkHandler`
  - `net/cookies/cookie_util.cc`: `IsCookiePrefixValid`, `HasHiddenPrefixName`, `IsCookiePartitionedValid`, `GetCookieDomainWithString`
  - `net/cookies/cookie_partition_key.cc`: `FromUntrustedInput`, `FromNetworkIsolationKey`
- What was derived: how a cookie that a client describes is made or refused, and which cookies a command reads and deletes, function by function.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2014 The Chromium Authors (`network_handler.cc`), Copyright 2012 The Chromium Authors (`cookie_util.cc`), Copyright 2021 The Chromium Authors (`cookie_partition_key.cc`).

### `src/cookiestore/storage_integration.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19` (commit `5a8465c2f0d8a642643ed08b19b7070c354b5cad`)
- Upstream file: `net/extras/sqlite/sqlite_persistent_cookie_store.cc`: `SQLitePersistentCookieStore::Backend`: `BatchOperation`, `Commit`, `DoCommit`, `Flush`
- What was derived: the design of the queue of changes to the cookies on disk: they are held by cookie, a deletion makes what came before it void, the first change of a batch starts its timer, a commit takes the whole queue, and a failure is logged and forgotten. No line of it was copied.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2012 The Chromium Authors.

### `src/devtools/domains/permissions.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19` (commit `5a8465c2f0d8a642643ed08b19b7070c354b5cad`)
- Upstream file: `content/browser/devtools/protocol/browser_handler.cc`: `BrowserHandler`: `SetPermission`, `GrantPermissions`, `ResetPermissions`, and `PermissionDescriptorToPermissionType`
- What was derived: the names of the permissions, the checks, their order, and the texts of the errors.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2017 The Chromium Authors.

### `src/devtools/domains/tracing.zig`, `src/devtools/tracing.zig`, `src/devtools/trace_categories.zig`, `src/devtools/trace_pictures.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: commit `8b6a04becbc8`
- Upstream files:
  - `content/browser/devtools/protocol/tracing_handler.cc`: `TracingHandler`: `Start`, `End`, `CheckIsRecording`, `SetupTimer`, `EmitFrameTree`, `FillFrameData`, `OnFrameFromVideoConsumer`, `ResolveScreenshotParams`
  - `services/tracing/public/cpp/perfetto/perfetto_config.cc`: `GetDefaultPerfettoConfig`
  - `base/trace_event/trace_config_category_filter.cc`: `TraceConfigCategoryFilter`: `InitializeFromString`, `IsCategoryGroupEnabled`, `IsCategoryEnabled`
- What was derived: the checks of a command, their order and the texts of the errors, when a client is told how full a trace is, the size of a trace that says none and what happens when it is reached, and which categories a client has asked for. Written anew; no line of it was copied.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2014 The Chromium Authors (`tracing_handler.cc`), Copyright 2019 The Chromium Authors (`perfetto_config.cc`), Copyright 2017 The Chromium Authors (`trace_config_category_filter.cc`).

### `src/dom/accessibility_tree.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `third_party/blink/renderer/modules/accessibility/ax_node_object.cc`: `AXNodeObject`: `NativeRoleIgnoringAria`, `ComputeIsIgnored`, `ShouldIncludeBasedOnSemantics`, `AddChildrenImpl`, `AddNodeChildren`, `AddOwnedChildren`, `InsertChild`, and the sources of a name
  - `third_party/blink/renderer/modules/accessibility/ax_object.cc`: `AXObject`: `DetermineAriaRole`, `ComputeFinalRoleForSerialization`, `ShouldIgnoreForHiddenOrInert`, `ComputeIsIgnoredButIncludedInTree`, `AriaTextAlternative`, `AriaFloatAttribute`
  - `ui/accessibility/ax_role_properties.cc`: `ui::IsStructure`
- What was derived: which nodes have an object in the tree, its role, whether it is ignored and why, its children and their order, and where its name comes from, function by function, translated into Zig, with changes.
- License: BSD-3-Clause. The first two files: text AW below; copyright lines: Copyright (C) 2012, Google Inc. All rights reserved. (`ax_node_object.cc`), Copyright (C) 2008, 2009, 2011 Apple Inc. All rights reserved. (`ax_object.cc`). `ax_role_properties.cc`: Chromium's `LICENSE`, text C below; copyright line: Copyright 2017 The Chromium Authors.

### `src/devtools/domains/accessibility.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `third_party/blink/renderer/modules/accessibility/inspector_accessibility_agent.cc`: `InspectorAccessibilityAgent`
  - `third_party/blink/renderer/modules/accessibility/inspector_type_builder_helper.cc`
- What was derived: the commands, when a change is told and how a node of the tree is written, function by function.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2014 The Chromium Authors (`inspector_accessibility_agent.cc`), Copyright 2015 The Chromium Authors (`inspector_type_builder_helper.cc`).

### `src/devtools/domains/network_rules.zig`, `src/fetch/network/observer.zig` (`netError`)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream files:
  - `content/browser/devtools/protocol/network_handler.cc`: `NetworkHandler::EmulateNetworkConditionsByRule`, `EmulateNetworkConditions`, `SetExtraHTTPHeaders`, and the table `NetErrorToString`
  - `third_party/blink/renderer/core/inspector/inspector_network_agent.cc`: `InspectorNetworkAgent`: `emulateNetworkConditions`, `setBlockedURLs`, `ShouldBlockRequest`, and the table `NetErrorToProtocolEnum`
- What was derived: the rules of an emulated network, the check of a client's request headers, and the names of the network errors.
- License: BSD-3-Clause. `network_handler.cc`: Chromium's `LICENSE`, text C below (Copyright 2014 The Chromium Authors). `inspector_network_agent.cc`: text B below, with its own copyright line, Copyright (C) 2011 Google Inc. All rights reserved.

### `src/devtools/domains/fetch.zig`, `src/devtools/fetch_interception.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`); `fetch_handler.cc` was read at commit `44f204d7f52191b61129eb3e2aa93a6542f08f67`
- Upstream files:
  - `content/browser/devtools/protocol/fetch_handler.cc`: `FetchHandler`: `Enable`, `ContinueRequest`, `ContinueResponse`, `FulfillRequest`, `FailRequest`, and `ToInterceptionPatterns`, `ValidateHeaders`, `NetErrorFromString`
  - `content/browser/devtools/devtools_url_loader_interceptor.cc`: `InterceptionJob`, `InnerContinueRequest` among it
  - `content/browser/devtools/protocol/network_handler.cc`: `NetErrorToString`
- What was derived: how the patterns of a client are read, what a held request may be answered with, the numbers of the requests, and the texts of the errors.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2018 The Chromium Authors (`fetch_handler.cc`, `devtools_url_loader_interceptor.cc`), Copyright 2014 The Chromium Authors (`network_handler.cc`).

### `src/devtools/domains/dom_storage.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19` (commit `5a8465c2f0d8a642643ed08b19b7070c354b5cad`)
- Upstream file: `third_party/blink/renderer/modules/storage/inspector_dom_storage_agent.cc`: `InspectorDOMStorageAgent`, `DidDispatchDOMStorageEvent` among it
- What was derived: which event tells of which change of a storage area, and the text of an error.
- License: BSD-3-Clause, text AW below. Copyright lines: Copyright (C) 2010 Google Inc. All rights reserved. Copyright (C) 2013 Samsung Electronics. All rights reserved.

### `src/devtools/issues.zig`

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: tag `160.0.8195.19` (commit `5a8465c2f0d8a642643ed08b19b7070c354b5cad`)
- Upstream files:
  - `third_party/blink/renderer/core/inspector/inspector_issue_conversion.cc`: `ConvertInspectorIssueToProtocolFormat`
  - `third_party/blink/renderer/core/inspector/inspector_issue_storage.cc`: `kMaxIssueCount`
  - `content/browser/devtools/protocol/network_handler.cc`: `GetBlockedReasonFor`
- What was derived: the form of an issue, the names of the kinds and of the reasons, and how many are kept.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2021 The Chromium Authors (`inspector_issue_conversion.cc`), Copyright 2020 The Chromium Authors (`inspector_issue_storage.cc`), Copyright 2014 The Chromium Authors (`network_handler.cc`).

### `src/html/navigation/idleness.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: tag `157.0.8103.78` (commit `4b3d0dabb8250b6f152d2d85d79e7706e309d087`)
- Upstream file: `third_party/blink/renderer/core/loader/idleness_detector.cc`: `IdlenessDetector`
- What was derived: when the network of a frame is quiet, function by function.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2017 The Chromium Authors.

### `src/fetch/cache/persistence.zig` (`preferredCacheSize`, the eviction), `src/fetch/algorithms/fetch_job.zig` (`generateAcceptLanguageHeader`)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: the commits below, the last to change each file before it was read on November 22, 2026
- Upstream files:
  - `net/disk_cache/cache_util.cc` at `0bf95aaa316f64ce1dc132a33f9ca6a475e3e708`: `PreferredCacheSize`, `PreferredCacheSizeInternal`
  - `net/disk_cache/simple/simple_index.cc` at `4373dfc5ccebd3829ad0f0d0b1ebd93550dd321a`: the constants and the order of the eviction
  - `net/http/http_util.cc` at `3f93dceff7304f405e89013b288edc4419846c55`: `HttpUtil::GenerateAcceptLanguageHeader`
- What was derived: how large the cache on disk may be, what goes first, and the weights of the languages.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright lines: Copyright 2012 The Chromium Authors (`cache_util.cc`, `http_util.cc`), Copyright 2013 The Chromium Authors (`simple_index.cc`).

### `src/html/parser/meta_charset_scan.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src; WebKit, https://github.com/WebKit/WebKit
- Upstream files:
  - `third_party/blink/renderer/core/html/parser/html_meta_charset_parser.cc` at `287ae1fe6efd3138dbdc5e244eda2abaffb57151`: `HTMLMetaCharsetParser::CheckForMetaCharset`
  - WebKit's `Source/WebCore/html/parser/HTMLMetaCharsetParser.cpp`: `HTMLMetaCharsetParser::checkForMetaCharset`
- What was derived: how far a document is looked through for its encoding, and which tags end that.
- License: BSD-2-Clause, text AU below. Copyright lines: Copyright (C) 2010 Google Inc. All Rights Reserved. (both files), Copyright (C) 2015-2017 Apple Inc. All rights reserved. (WebKit's).

### `src/html/speculative_css.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src; WebKit, https://github.com/WebKit/WebKit
- Upstream files:
  - `third_party/blink/renderer/core/html/parser/css_preload_scanner.cc` at `dcf5dc21419da561c2a46164a06a88d417b8e5c2`: `CSSPreloadScanner`: `Tokenize`, `HasFinishedRuleValue`, `ParseCSSStringOrURL`, `CanPreloadImportRule`, `EmitRule`
  - WebKit's `Source/WebCore/html/parser/CSSPreloadScanner.cpp`: `CSSPreloadScanner::tokenize`, `hasValidImportConditions`
- What was derived: the states in which the text of a style element is read for its `@import` rules.
- License: BSD-2-Clause, text AU below. Copyright lines: Copyright (C) 2008, 2010 Apple Inc. All Rights Reserved. Copyright (C) 2009 Torch Mobile, Inc. http://www.torchmobile.com/ Copyright (C) 2010 Google Inc. All Rights Reserved. WebKit's file has the same three, to 2026 and 2020.

### `src/html/focus_navigation.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src; WebKit, https://github.com/WebKit/WebKit
- Upstream files:
  - `third_party/blink/renderer/core/page/focus_controller.cc` at `8d5ba1795f0c50b90072399d0403389df6eebbd6`: `FocusNavigation`, `ScopedFocusNavigation`, `FindFocusableElementAcrossFocusScopes`
  - WebKit's `Source/WebCore/page/FocusController.cpp` at `e40b37859cbe43e3c4fcdc858ade2f16be0ef7dc`: `FocusController::findFocusableElementAcrossFocusScope`, `nextFocusableElement`
- What was derived: the order in which the scopes of a document are searched for the next element that takes the focus.
- License: BSD-2-Clause, text A below (`focus_controller.cc`) and text AU below (WebKit's). Copyright lines: Copyright (C) 2006, 2007 Apple Inc. All rights reserved. (WebKit's: 2006, 2007, 2013) Copyright (C) 2008 Nuanti Ltd. (both files).

### `src/runtime/native_timer.zig`

- Upstream project: WebKit, https://github.com/WebKit/WebKit; Chromium, https://chromium.googlesource.com/chromium/src
- Upstream files:
  - WebKit's `Source/WebCore/platform/Timer.cpp` and `Source/WebCore/platform/ThreadTimers.cpp` at `596a0c06d6d9`
  - `base/task/sequence_manager/task_queue_impl.cc` at tag `160.0.8195.19`
- What was derived: that armed timers stand in one heap, in the order in which they fire, and each knows its place in it. No text of them.
- License: WebKit's: BSD-2-Clause, text AU below. Copyright lines: Copyright (C) 2006, 2008 Apple Inc. All rights reserved. Copyright (C) 2009 Google Inc. All rights reserved. (`Timer.cpp`), Copyright (C) 2006-2016 Apple Inc. All rights reserved. Copyright (C) 2009 Google Inc. All rights reserved. (`ThreadTimers.cpp`). Chromium's: BSD-3-Clause, its `LICENSE`, text C below. Copyright line: Copyright 2015 The Chromium Authors.

### `src/platform/kit/curl/system_trust.zig` (`statusOf`, `statusAcrossDomains`, `anchorsOf`)

- Upstream project: Chromium, https://chromium.googlesource.com/chromium/src
- Revision: commit `9521cd97d3f3`
- Upstream file: `net/cert/internal/trust_store_mac.cc`: `IsTrustSettingsTrustedForPolicy`, `IsTrustDictionaryTrustedForPolicy`, `IsCertificateTrustedForPolicy`
- What was derived: how macOS's trust settings of a certificate are read.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line: Copyright 2017 The Chromium Authors.

### `src/platform/kit/html_layout/table_columns.zig`

- Upstream project: Chromium (Blink), https://chromium.googlesource.com/chromium/src
- Revision: the commits below, the last to change each file before it was read on December 26, 2026
- Upstream files:
  - `third_party/blink/renderer/core/layout/table/table_layout_utils.cc` at `5a0afccdbac634d53e4c1c297283430dd9d97cae`: `ComputeColumnConstraints`, `DistributeInlineSizeToComputedInlineSizeAuto`, `DistributeColspanCellToColumnsFixed`, `SynchronizeAssignableTableInlineSizeAndColumnsFixed`
  - `third_party/blink/renderer/core/layout/table/table_layout_algorithm_types.cc` at `c7b13a1285e09174a61d7657184c5748e915b7bd`: the record of a column
- What was derived: how the width of a table is shared among its columns.
- License: BSD-3-Clause, Chromium's `LICENSE`, text C below. Copyright line (both files): Copyright 2020 The Chromium Authors.

### `src/platform/kit/posix/meminfo.zig` (`cgroupLimit`, `cgroupUsage`)

- Upstream project: WebKit, https://github.com/WebKit/WebKit
- Revision: commit `9e896da4cf9fa821823b97132d6eaae23c0036d2`
- Upstream file: `Source/WebKit/UIProcess/linux/MemoryPressureMonitor.cpp`: `CGroupMemoryController::getMemoryTotalWithCgroup`, `getMemoryUsageWithCgroup`, `getCgroupControllerPath`, `systemMemoryUsedAsPercentage`
- What was derived: which files of a control group say how much memory it may have and has, in which order, and how the percentage is counted.
- License: BSD-2-Clause, text AV below. Copyright line: Copyright (C) 2016, 2018, 2020 Igalia S.L.

### `src/platform/kit/sfnt/woff2.zig`

- Upstream project: woff2, https://github.com/google/woff2
- Revision: commit `62ae7a4c1ec7fb38adbf1294924db5924489889a`
- Upstream file: `src/woff2_dec.cc`: `TripletDecode`, `StorePoints`, `ComputeBbox`, `ReconstructGlyf`, `ReconstructTransformedHmtx`, `ReadWOFF2Header`, `ReadTableDirectory`
- What was derived: how a font file of WOFF 2.0 is unpacked, and which of them are accepted.
- License: MIT, text AX below. Copyright lines: Copyright (c) 2013-2017 by the WOFF2 Authors. Copyright 2014 Google Inc. All Rights Reserved. (`woff2_dec.cc`)

### `src/platform/kit/sfnt/tables.zig`

- Upstream project: OpenType Sanitizer, https://github.com/khaledhosny/ots
- Revision: commit `869841bce1588839f17fe07626ce08a4befaf8ad`
- Upstream file: `src/head.cc`, `maxp.cc`, `os2.cc`, `cmap.cc`, `metrics.cc`, `hhea.cc`, `vhea.cc`, `name.cc`, `post.cc`, `loca.cc`, `glyf.cc` and `cff.cc`
- What was derived: which faults in the tables of a font refuse it, and which values are put right.
- License: BSD-3-Clause, the words of text B below. Copyright line: Copyright (c) 2009-2017 The OTS Authors. All rights reserved.

### `src/picture/glyphs/coverage.zig` (`line`)

- Upstream project: font-rs, https://github.com/raphlinus/font-rs
- Revision: commit `297f749066f874a8e4b63e3824d9b4a79a6f7b69`
- Upstream file: `src/raster.rs`: `Raster::draw_line`
- What was derived: how one side of an outline adds to the pixels of its rows. Translated into Zig, and changed: it keeps within the field, and counts downwards and upwards by one sign.
- License: Apache-2.0, text G below. Copyright line: Copyright 2015 Google Inc. All rights reserved. The project has no NOTICE file.

### `src/encoding/guess.zig`, `src/encoding/guess_data.zig`

- Upstream project: chardetng, https://github.com/hsivonen/chardetng
- Revision: `4a53a99e07e418ceb91e0049580e6bbcb2df0591` (1.0.0)
- Upstream files: `src/lib.rs`, `src/data.rs`, `src/tld.rs`
- What was derived: the guess of a text's encoding, candidate by candidate, translated from Rust, over Crane's own decoders; its statistics, whose bytes were copied; and the languages of the top-level domains.
- License: Apache-2.0 or MIT, taken here under MIT (chardetng), text BC below. Copyright line: Copyright Mozilla Foundation. The statistics (`src/data.rs`) and the list of top-level domains (`src/tld.rs`) are given to the public domain by their own heads: CC0 1.0 Universal, text K below; "Any copyright is dedicated to the Public Domain. https://creativecommons.org/publicdomain/zero/1.0/"

## Compiled into Crane

Everything below is compiled into the `crane` program, into `libcrane.a`, or into both, and ships in every release archive only as this file: each entry names the project, the exact version Crane builds, its copyright lines and the license Crane takes it under, whose full text is under "License texts". Where a project offers a choice of licenses, the entry says which one Crane takes. `tools/release/notices.zig` lists the same entries and `tests/release/notices_test.zig` fails when a package `build.zig.zon` names, or a license text an entry points to, is missing here. What V8's archives bundle comes from V8's license manifest, `tools/release/engine_licenses.txt`, which `scripts/build-v8.sh licenses` writes (each component, its version, its license and the full text of its license files: GitHub #493): the test fails when a component it lists is claimed by no entry, when an entry does not state its version, or when its license files carry none of the entry's licenses.

### Brotli

- Version 1.2.1, commit `db24a98aed38a16de78cc05ca15cdd8dc2a0d92d` (https://github.com/google/brotli), pinned in `build.zig.zon` and compiled by `src/platform/kit/brotli/brotli_build.zig`: the encoder, and the words of the dictionary (RFC 7932, Appendix A). The decoder is Crane's own; the library's is compiled for the test that compares the two, and into nothing else.
- Copyright (c) 2009, 2010, 2013-2016 by the Brotli Authors.
- License: MIT, Brotli's LICENSE (text S below).

### libjpeg-turbo

- Version 3.1.3, commit `af9c1c268520a29adf98cad5138dafe612b3d318` (https://github.com/libjpeg-turbo/libjpeg-turbo), pinned in `build.zig.zon`; its scalar C code, no SIMD code, compiled by `src/platform/kit/image_codecs/image_codecs_build.zig`.
- Copyright (C)2009-2025 D. R. Commander. All Rights Reserved. Copyright (C)2015 Viktor Szathmáry. All Rights Reserved. Copyright (C) 1991-2020, Thomas G. Lane, Guido Vollbeding (the IJG code).
- License: libjpeg-turbo's LICENSE.md (text P below) and The IJG License: libjpeg-turbo's README.ijg (text O below, its LEGAL ISSUES section). This software is based in part on the work of the Independent JPEG Group.

### libwebp

- Version 1.6.0 and what its main branch had after it until commit `c24a727bd26d5d02c9869eaf9d3683a2b5bceeb7` (https://chromium.googlesource.com/webm/libwebp, https://github.com/webmproject/libwebp), pinned in `build.zig.zon`; its decoder and its demuxer, compiled by `src/platform/kit/image_codecs/image_codecs_build.zig`.
- Copyright (c) 2010, Google Inc. All rights reserved.
- License: BSD-3-Clause, libwebp's COPYING (text AQ below), with libwebp's PATENTS (text AR below), Google's grant for its patents.

### dav1d

- Version 1.5.5 (https://code.videolan.org/videolan/dav1d), its release archive from https://downloads.videolan.org, pinned in `build.zig.zon`; its decoder, with its assembly, compiled by `src/platform/kit/image_codecs/av1_build.zig`.
- Copyright © 2018-2025, VideoLAN and dav1d authors. All rights reserved.
- License: BSD-2-Clause, dav1d's COPYING (text AS below), with dav1d's PATENTS (text AT below), the Alliance for Open Media Patent License 1.0.

### NanoSVG

- Commit `239e102ec2c691f2902e20ace2ed36ee4a35cfe6` (https://github.com/memononen/nanosvg), pinned in `build.zig.zon` and compiled by `src/platform/kit/image_codecs/image_codecs_build.zig`.
- Copyright (c) 2013-14 Mikko Mononen memon@inside.org
- License: zlib, NanoSVG's LICENSE.txt (text R below).

### Expat

- Version 2.11.0 and later, commit `13360303a0044aa017ea16c2b2fe1db621f15dba` (https://github.com/libexpat/libexpat), pinned in `build.zig.zon`; `expat/lib` compiled by `src/platform/kit/image_codecs/image_codecs_build.zig`.
- Copyright (c) 1998-2000 Thai Open Source Software Center Ltd and Clark Cooper. Copyright (c) 2001-2026 Expat maintainers.
- License: MIT, Expat's COPYING (text T below).

### curl

- Crane's fork, https://github.com/crane-casa/curl branch `crane/8.18.0-boringssl1-net2-h2-spin1-dns1-done1-want1-again1-kept1-early1-text1` at `e1dd47c73e11946adbb43de480cf85c544de72d6`, pinned in `build.zig.zon`: curl 8.18.0 (tag `curl-8_18_0`) plus eighteen commits - the Zig packaging of allyourcodebase/curl at `5184bb9ff29cb0878be7983734c6852602570ea5` (MIT License (Expat), Copyright (c) contributors; its build scripts only, nothing of it is compiled in; text in the fork's `zig/LICENSE-allyourcodebase-curl`), with its lazy brotli package dropped (build scripts only), a CONNECT_ONLY connection left without curl's HTTP/2 filter, `CURLOPT_HTTP_LENIENT`, `CURLOPT_SSL_FUNCTION` (a per-connection SSL callback), and the HTTP/2 connection and stream priority options (`CURLOPT_HTTP2_SETTINGS`, `CURLOPT_HTTP2_CONNECTION_WINDOW`, `CURLOPT_HTTP2_PSEUDO_HEADER_ORDER`, `CURLOPT_STREAM_URGENCY`, `CURLOPT_HTTP1_CONNECTION_IN_PLACE`), and a backport of upstream curl's fix for a busy loop on a paused transfer (curl commit `5e4e62962c0f8536c612a5248e2ac4eb7d67ae66`, "cfilters: fix busy loop on blocked transfers", first in curl 8.21.0, with the shutdown clause of curl master's `Curl_cfchain_adjust_pollset`; curl issue #21671, Crane GitHub #203), and a check in `Curl_resolv_check()` that a DNS cache entry with no address is a failed lookup (Crane GitHub #479; curl has it since 8.20.0, commit `96d5b5c688c4`, whose code it does not copy), and a backport of the order in which a transfer ends in upstream curl (curl commit `8b0744af5b1b631da5b938ca31c3f9895ad5a321`, "multi: adjust the cleanup order in multi_done", first in curl 8.23.0; curl pull request #23370, Crane GitHub #1590), and a change to `ossl_recv()` by which a TLS read without data no longer keeps the other transfers of its connection from sending (Crane GitHub #1633), and a backport of upstream curl's repair of an upload whose answer comes before its end (curl commit `11df32bc8e2d92c50c209a454e6e93b52588b365`, "http2: don't send a CURLE_SEND_ERROR after a valid http2 response", first in curl 8.23.0; curl pull request #22987, Crane GitHub #1670), and three changes to what becomes of a request whose connection ends - an HTTP/2 connection that the server has closed is no live one, a request that is sent again is marked itself and not its connection, and `CURLOPT_RESENDFUNCTION` asks the application first (Crane GitHub #1669) - and a change to `cf_h2_recv()` by which a transfer is not run over and over while its connection's socket is full (Crane GitHub #1694), and `curl_share_trim()`, which closes the connections that a share has kept for too long (Crane GitHub #1681), `CURL_CONNECT_ONLY_POOL`, with which `CURLOPT_CONNECT_ONLY` leaves the connection that it makes to its pool (Crane GitHub #1984), and a printf that hands whole strings to a dynamic buffer. The four curl changes before the busy-loop backport, the one to `ossl_recv()` and the seven after the last backport are Crane's own code, drafted for upstream curl; the last of the four reproduces the algorithm of Chromium's `net/spdy/http2_priority_dependencies.cc` (BSD-3-Clause, Copyright 2016 The Chromium Authors), not its code. The three backports are curl's own code, under curl's licence. Compiled by `src/platform/kit/curl/curl_build.zig`, with Crane's zlib and BoringSSL in place of the curl package's own pins (its `zlib` and `openssl` packages are fetched by its build script and never compiled in).
- Copyright (c) 1996 - 2025, Daniel Stenberg, <daniel@haxx.se>, and many contributors, see the THANKS file.
- License: curl's COPYING (text N below).

### nghttp2

- Crane's fork, https://github.com/crane-casa/nghttp2 branch `crane/1.70.0` at `c62429a6f83c576c5ff46d31ec69dea6ecb7d214`, pinned in `build.zig.zon`: nghttp2 1.70.0 (tag `v1.70.0`, commit `85e300c79`) plus two commits - `nghttp2_option_set_send_rfc7540_priorities()` (a client's request HEADERS frame carries its RFC 7540 priority fields again, send-only) and the HPACK decoder's limit raised when a larger SETTINGS_HEADER_TABLE_SIZE is submitted rather than at its ACK - both Crane's own code, written for upstream nghttp2. Only its `lib/` is compiled into Crane (`src/platform/kit/curl/curl_build.zig`, `buildNghttp2`), as HTTP/2 for libcurl and for the WebSocket transport's own HTTP/2 session.
- Copyright (c) 2012, 2014, 2015, 2016 Tatsuhiro Tsujikawa. Copyright (c) 2012, 2014, 2015, 2016 nghttp2 contributors.
- License: MIT, nghttp2's COPYING (text U below).

### Mbed TLS

- Version 3.6.8, the upstream tag `mbedtls-3.6.8` (https://github.com/Mbed-TLS/mbedtls, commit `82e69999f91126589a28b70dd75b69fbcabe2711`), pinned in `build.zig.zon` and compiled by `src/platform/kit/curl/curl_build.zig` (`buildMbedtls`), whose recipe is that of the allyourcodebase/mbedtls Zig package (MIT License (Expat), Copyright (c) contributors) Crane pinned until 3.6.6: WebCrypto's PSA, RSA and NIST key wrap, kit/posix's TLS server and the tests' TLS servers (and TLS for libcurl until queue 276, which moved the network to BoringSSL). Crane compiled a modified copy of its `library/x509_crt.c` from 2026-12-05 (GitHub #135, upstream issue https://github.com/Mbed-TLS/mbedtls/issues/11121) until queue 276 retired it: upstream's files are compiled unmodified.
- Copyright The Mbed TLS Contributors.
- License: Apache-2.0 OR GPL-2.0-or-later; Crane takes it under the Apache License 2.0 (text G below). The project has no NOTICE file.

### BoringSSL

- Commit `5b83e5d1abf0ae0033ae52ab579d906b67633b2c`, the revision Chromium 157.0.8103.51's `DEPS` pins (`boringssl_revision`), from https://boringssl.googlesource.com/boringssl (the archive that server makes of the commit, mirrored unmodified, byte for byte, as the release asset https://github.com/crane-casa/boringssl/releases/tag/source-5b83e5d1abf0, which the build fetches: GitHub #209), pinned in `build.zig.zon` and compiled into Crane by `src/platform/kit/curl/boringssl_build.zig` from its own generated source lists (`gen/sources.json`): libcrypto, libssl and libpki, the network's TLS library (queue 276). Every file of those targets was read for its licence header on 2026-12-06: 615 carry the Apache License 2.0 header (Copyright The BoringSSL Authors, Google Inc. and others; `crypto/chacha/chacha.cc` and `crypto/curve25519/curve25519.cc` say parts derive from public-domain code by D. J. Bernstein and from SUPERCOP's ref10), the 137 generated assembly files come from Perl scripts that carry it (`vpaes-armv7.pl` and `vpaes-armv8.pl` note Mike Hamburg's public-domain original), `crypto/poly1305/poly1305_arm_asm.S` is public domain (SUPERCOP's neon2, by D. J. Bernstein and Peter Schwabe), and those with no header - three FIPS known-answer data files, `crypto/armv8_feature_parsing.h`, `include/openssl/pki/verify.h` - are under the project's `LICENSE`. Crane copies none of its code into its own files.
- Its `third_party/fiat` files are fiat-crypto's (https://github.com/mit-plv/fiat-crypto at `6ccc6638716d4632304baf1adbb5c47c3a12ea6f`): Copyright 2015-2020 the fiat-crypto authors (see the AUTHORS file), under the Apache License 2.0 (BoringSSL's `third_party/fiat/LICENSE`).
- License: the Apache License 2.0 (text G below; BoringSSL's `LICENSE` at this revision, whose "Licenses for support code" part covers TLS test-suite code that is not compiled into libcrypto or libssl). No `NOTICE` file.

### SQLite

- Version 3.54.1, sqlite.org's amalgamation, pinned in `build.zig.zon` as `https://www.sqlite.org/2026/sqlite-autoconf-3540100.tar.gz` (SHA3-256 `b6ced585c750916b1052667239a12c25a7ff34e7f06e1e6e01ecb0427657d9c4`, the one sqlite.org publishes), built by `src/platform/kit/sqlite/sqlite_build.zig`.
- Public domain (https://www.sqlite.org/copyright.html): SQLite's blessing (text AN below), as the amalgamation's `sqlite3.c` states it.

### zlib

- zlib 1.4 as Chromium carries it, https://chromium.googlesource.com/chromium/src/third_party/zlib at `2ca6c6d74020a2b02b80741c68843ff121490186`: the files Crane compiles, unchanged, in the package https://github.com/crane-casa/zlib (branch `crane/chromium-2ca6c6d7` at `9628bb5222ed9220290855ce90ab1a89a8f7f94d`), pinned in `build.zig.zon`. It decodes HTTP's gzip and deflate content codings, does WebSocket's permessage-deflate, and is linked into libcurl. V8 bundles a copy of its own, at another commit ("Chromium's zlib" below).
- (C) 1995-2026 Jean-loup Gailly and Mark Adler (zlib); Copyright (C) 2013 Intel Corporation (`crc_folding.c`); Copyright 2017-2026 The Chromium Authors and Copyright (C) 2017 ARM, Inc. (Chromium's additions).
- Licenses: zlib's LICENSE (text Q below) for zlib and `crc_folding.c`; BSD-3-Clause (The Chromium Authors), Chromium's `LICENSE` (text C below) for Chromium's own files.

### V8

- V8 16.0.141.32 (Chrome 160's), commit `01ea1430edb06e8a75d8993ff23c27b7c857453d`, https://chromium.googlesource.com/v8/v8, built with ICU, Temporal and Chromium's libc++ by `scripts/build-v8.sh` into the static archives Crane links (`libv8_monolith.a`, `libv8_libplatform_fat.a`, `libv8_libbase_fat.a`, `libc++_chromium.a`, `librust_v8.a`; `src/runtime/engines/v8/build/archives.zig`). What the archives bundle is V8's license manifest, `tools/release/engine_licenses.txt` (read from d8's link inputs in the four published targets' archives, from GN's graph of their arguments, and from the V8 tree's `README.chromium` and `README.v8` files): each component has an entry of its own below (ICU, Abseil, Highway, simdutf, Chromium's zlib, inspector_protocol, SipHash, LLVM libc's math, CPython's list sort, and the header-only FP16, fast_float, Dragonbox, rapidhash and the UTF-8 decoder), as do Chromium's libc++ and libc++abi, clang's compiler-rt and `librust_v8.a`'s Rust.
- Copyright 2006-2011, the V8 project authors. All rights reserved. Copyright 2014, the V8 project authors. All rights reserved. Copyright (c) 1994-2006 Sun Microsystems Inc. All Rights Reserved. Copyright (C) 1993-2004 by Sun Microsystems, Inc. All rights reserved.
- Licenses: V8's LICENSE (text AG below), V8's LICENSE.v8 (text AH below), V8's LICENSE.strongtalk (text AI below), V8's LICENSE.fdlibm (text AJ below). An x86_64 build also compiles the client-request macros of `third_party/valgrind/valgrind.h` (Valgrind 3.6) into `src/codegen/x64/cpu-x64.cc` (Copyright (C) 2000-2010 Julian Seward. All rights reserved.): Valgrind's LICENSE (valgrind.h) (text AK below). V8's own metadata marks that header "Shipped: no"; Crane lists it because the header's code is compiled in.

### ICU

- ICU 78 (version 78-2; V8's `third_party/icu` at the revision its DEPS pins, `d3c612f44146`), code and data linked into the monolith (`icu_use_data_file = false`).
- Copyright © 2016-2025 Unicode, Inc., and the copyright lines of the third-party components its LICENSE lists.
- License: Unicode License V3: ICU's LICENSE (text I below), the whole file, with the licenses of the third-party data and code it lists.

### Abseil

- abseil-cpp at `a6a88630c7d0613aa8d4d8bd55455d1530326d40` (V8's `third_party/abseil-cpp`, https://github.com/abseil/abseil-cpp).
- Copyright The Abseil Authors (for example "Copyright 2017 The Abseil Authors." in `absl/strings/str_cat.cc`).
- License: Apache License 2.0 (text G below).

### Highway

- Highway at `8295336dd70f1201d42c22ab5b0861de38cf8fbf` (V8's `third_party/highway`, https://github.com/google/highway).
- Copyright 2019 Google LLC, and the lines its files add (for example "Copyright 2025 Arm Limited and/or its affiliates" in `hwy/targets.cc`).
- License: Apache License 2.0 (text G below).

### simdutf

- simdutf 7.7.0 (`da645ece`; V8's `third_party/simdutf`, https://github.com/simdutf/simdutf).
- Copyright 2021 The simdutf authors
- License: MIT, simdutf's LICENSE (text X below), the license file of V8's copy.

### Chromium's zlib

- zlib 1.4 as Chromium carries it (V8's `third_party/zlib` at `02826dbec8efeccfcd8960142c75fd704f0ddd03`, https://chromium.googlesource.com/chromium/src/third_party/zlib), with Chromium's SIMD additions and `google/compression_utils_portable`.
- (C) 1995-2026 Jean-loup Gailly and Mark Adler (zlib); Copyright 2019 The Chromium Authors (`google/`) and Chromium's other additions.
- Licenses: zlib's LICENSE (text Q below) for zlib; BSD-3-Clause (The Chromium Authors), Chromium's `LICENSE` (text C below) for Chromium's own files.

### inspector_protocol

- V8's `third_party/inspector_protocol` (crdtp) at `b8a1c19d1106cddaeff727ae3d51b71deb84bcd3` (https://chromium.googlesource.com/deps/inspector_protocol).
- Copyright 2016 The Chromium Authors
- License: BSD-3-Clause, inspector_protocol's LICENSE (text AE below).

### SipHash

- HalfSipHash (`third_party/siphash/halfsiphash.cc` in V8's tree).
- Copyright (c) 2016 Jean-Philippe Aumasson <jeanphilippe.aumasson@gmail.com>, dedicated to the public domain.
- License: CC0 1.0 Universal: SipHash's LICENSE (text K below).

### FP16

- FP16 at `3d2de1816307bac63c16a297e8c4dc501b4076df` (V8's `third_party/fp16`, https://github.com/Maratyszcza/FP16), header-only, compiled into V8's code; and V8's CodeStubAssembler port of its conversions, `third_party/v8/codegen/fp16-inl.h`, under the same license (its `LICENSE` there is FP16's).
- Copyright (c) 2017 Facebook Inc. Copyright (c) 2017 Georgia Institute of Technology. Copyright 2019 Google LLC.
- License: MIT, FP16's LICENSE (text V below).

### fast_float

- fast_float 7.0.0 (`cb1d42aaa1e14b09e1452cfdef373d051b8c02a4`; V8's `third_party/fast_float`, https://github.com/fastfloat/fast_float), header-only, compiled into V8's number parsing.
- Copyright (c) 2021 The fast_float authors
- License: offered under Apache-2.0, BSL-1.0 or MIT; Crane takes it under MIT, fast_float's LICENSE-MIT (text W below).

### Dragonbox

- Dragonbox 1.1.3 (`6c7c925b571d54486b9ffae8d9d18a822801cbda`; V8's `third_party/dragonbox`, https://github.com/jk-jeon/dragonbox), header-only, compiled into V8's number formatting.
- Copyright 2020-2025 Junekey Jeon
- License: offered under Apache-2.0 with LLVM Exceptions or BSL-1.0; Crane takes it under the Boost Software License 1.0: Dragonbox's LICENSE-Boost (text L below).

### rapidhash

- rapidhash as V8 carries it (`third_party/rapidhash-v8` at `588978411df8683777429f729be5213eb1bfd5f3`, https://github.com/Nicoshev/rapidhash), header-only, V8's string hasher.
- Copyright (C) 2024 Nicolas De Carli
- License: BSD-2-Clause, rapidhash's LICENSE (text AL below).

### The UTF-8 decoder

- Bjoern Hoehrmann's UTF-8 decoder (V8's `third_party/utf8-decoder`), header-only, compiled into V8's string decoding.
- Copyright (c) 2008-2009 Bjoern Hoehrmann <bjoern@hoehrmann.de>
- License: MIT, The UTF-8 decoder's LICENSE (text Y below).

### LLVM libc's math

- LLVM libc's shared math functions (V8's `third_party/llvm-libc` at `e729ea8b8892a6ad7274c685b5a20ac94a213d2f`, the revision its DEPS pins, from https://github.com/llvm/llvm-project's `libc/`), header-only: V8's libbase compiles them (`src/base/ieee754.cc` includes `third_party/llvm-libc/src/shared/math.h`).
- Part of the LLVM Project; Copyright (c) 2007-2019 University of Illinois at Urbana-Champaign (its legacy license).
- License: LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below), and LLVM libc's LICENSE.TXT: its legacy University of Illinois/NCSA part (text AP below), the whole of LLVM libc's `LICENSE.TXT` between them.

### CPython's list sort

- V8's `Array.prototype.sort` and `%TypedArray%.prototype.sort` are a Torque port of CPython's list sort (`third_party/v8/builtins/array-sort.tq`, from https://github.com/python/cpython's `Objects/listobject.c`), compiled into V8's builtins.
- Copyright (c) 2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016, 2017, 2018, 2019, 2020, 2021, 2022, 2023, 2024, 2025, 2026 Python Software Foundation; All Rights Reserved.
- License: Python's LICENSE: the PSF License Agreement (text AO below; V8's `third_party/v8/builtins/LICENSE`).

### libc++ and libc++abi

- LLVM's C++ standard library and ABI library as Chromium builds them (V8's `third_party/libc++` at `94b3fb7cac4a5fbf7353ff26e6f23adf4ea7dbe8` and `third_party/libc++abi` at `53d9d9a264e0f2526e6dd8f2eba3a0d6cb2c3d2f`, the revisions V8 16.0.141.32's DEPS pins; namespace `std::__Cr`, hardened), shipped inside the release as `libc++_chromium.a`, the C++ runtime V8 and Crane's V8 wrapper share. A Mac's release has libc++ alone: the ABI library there is the system's.
- Copyright (c) 2009-2019 by the contributors listed in CREDITS.TXT (the legacy license's line in each file), and the LLVM Project's contributors.
- License: LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below). libc++abi's `LICENSE.TXT` is the same file but for the line that names it (quoted under text H).

### compiler-rt

- The routines of Arm's streaming mode (`arm_apple_sme_abi.s`) from the runtime library of the clang that builds V8 16.0.141.32, LLVM's compiler-rt at `llvmorg-24-init-22088-g7ba4f04e-3` (https://github.com/llvm/llvm-project's `compiler-rt/`), in the `librust_v8.a` of an arm64 Mac, where V8's `Uint8Array.prototype.toHex` runs in that mode.
- Part of the LLVM Project.
- License: LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below).

### Temporal

- temporal_rs 0.2.6, temporal_capi 0.2.6 and timezone_provider 0.2.6 (https://github.com/boa-dev/temporal; V8's `third_party/rust` crates), V8's Temporal, in `librust_v8.a`.
- Copyright (c) 2024 Boa
- License: offered under MIT or Apache-2.0; Crane takes them under the Apache License 2.0 (text G below), as Chromium's `README.chromium` files for them do.

### ICU4X

- The ICU4X crates Temporal uses (https://github.com/unicode-org/icu4x; V8's `third_party/rust` crates), in `librust_v8.a`: icu_calendar 2.4.0, icu_locale_core 2.4.0, icu_locale_fallback 2.4.0, icu_provider 2.4.0, ixdtf 0.6.7, litemap 0.8.3, potential_utf 0.1.6, resb 0.1.2, tinystr 0.8.5, writeable 0.6.4, yoke 0.8.4, zerofrom 0.1.8, zerotrie 0.2.5, zerovec 0.11.9 and zoneinfo64 0.3.0; the data that Chromium makes for them, icu4x_data 2.4.0; and calendrical_calculations 0.2.4.
- Copyright © 2020-2024 Unicode, Inc. Each crate's LICENSE adds: "Portions of ICU4X may have been adapted from ICU4C and/or ICU4J. ICU 1.8.1 to ICU 57.1 © 1995-2016 International Business Machines Corporation and others." calendrical_calculations: Copyright 2023 The Unicode Consortium.
- Licenses: the fifteen crates and the data are under the Unicode License V3, the same text as ICU's (Unicode License V3: ICU's LICENSE, text I below, there with ICU's years); calendrical_calculations is under the Apache License 2.0 (text G below).

### Rust crates Temporal uses

- In `librust_v8.a` (V8's `third_party/rust` crates): diplomat-runtime 0.16.1 (Copyright (c) 2022 The Diplomat Developers), either 1.19.0 (Copyright (c) 2015), num-traits 0.2.19 (Copyright (c) 2014 The Rust Project Developers), serde 1.0.229 and serde_core 1.0.229 (Erick Tryzelaar, David Tolnay) and stable_deref_trait 1.2.1 (Copyright (c) 2017 Robert Grosse) - each offered under MIT or Apache-2.0, which Crane takes under the Apache License 2.0 (text G below); core_maths 0.1.1 (Copyright (c) 2024 Robert Bastian), MIT, core_maths' LICENSE (text Z below); and libm 0.2.16 (https://github.com/rust-lang/compiler-builtins), MIT, libm's LICENSE.txt (text AA below, with the copyright lines of the musl and FreeBSD math code it derives from).

### The Rust standard library

- The standard library of Chromium's Rust toolchain (rustc 1.102.0-nightly, `277240238554297f93fa9ee3c7643dfa03ccbbb4`, the toolchain V8 16.0.141.32 builds with): `std`, `core`, `alloc`, `panic_abort`, `std_detect`, `unwind`, `profiler_builtins`, `compiler_builtins` and the `rustc-std-workspace-core` and `rustc-std-workspace-alloc` shims, in `librust_v8.a` with Chromium's Rust allocator shims (`build/rust/allocator`, Chromium's `build` at `0e7665318ab25500acb6694530da656387a5b9e8`: BSD-3-Clause (The Chromium Authors), Chromium's `LICENSE`, text C below).
- "Copyrights in the Rust Standard Library are retained by their contributors" (the toolchain's `COPYRIGHT-library`); The Rust Project Developers (see https://thanks.rust-lang.org).
- License: offered under Apache-2.0 or MIT; Crane takes it under the Apache License 2.0 (text G below). `library/core/src/unicode` is under the Unicode License V3 (Copyright 1991-2024 Unicode, Inc; the same text as ICU's: Unicode License V3: ICU's LICENSE, text I below). `compiler_builtins` 0.1.160 is Apache-2.0 WITH LLVM-exception AND (Apache-2.0 OR MIT), Copyright 2003-2019 University of Illinois at Urbana-Champaign and The Rust Project Developers, and `profiler_builtins` compiles LLVM's compiler-rt profile runtime: LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below).
- The crates the standard library uses, at the versions the toolchain's `library/Cargo.lock` pins, each license read from the crate's own `Cargo.toml` and license files: cfg-if 1.0.4 (Copyright (c) 2014 Alex Crichton), hashbrown 0.17.1 (Copyright (c) 2016 Amanieu d'Antras), libc 0.2.191 (Copyright (c) The Rust Project Developers), rustc-demangle 0.1.28 (Copyright (c) 2014 Alex Crichton) and object 0.39.1 (Copyright (c) 2015 The Gimli Developers), each offered under MIT or Apache-2.0 - Crane takes each of these under the Apache License 2.0 (text G below). memchr 2.8.3 (Copyright (c) 2015 Andrew Gallant) is offered under the Unlicense or MIT; Crane takes it under The Unlicense: memchr's UNLICENSE (text M below).

### The Zig runtime

- What the Zig toolchain (0.17.1, https://codeberg.org/ziglang/zig at `0.17.1`) compiles into every Crane program and library: its standard library and `compiler_rt`.
- Copyright (c) Zig contributors. License: MIT, Zig's LICENSE (text AB below).
- Some of `compiler_rt`'s math functions are ported from musl (Copyright © 2005-2020 Rich Felker, et al., and the copyright lines musl's COPYRIGHT lists for its math code): musl's COPYRIGHT (text AC below), as the toolchain ships it in `lib/libc/musl/COPYRIGHT`.
- Linux programs also link LLVM's libunwind as the toolchain ships it (`lib/libunwind`), under LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions (text H below; libunwind's file names libunwind where libc++'s names libc++), and the GNU C Library's start files (`crt1.o`, `crti.o`, `crtn.o`, built by Zig from `lib/libc/glibc`; for example Copyright (C) 2001-2026 Free Software Foundation, Inc. in `sysdeps/x86_64/start.S`), under the LGPL with the exception that lets their compiled form link into any program: The GNU C Library's start files: their notice (text AD below).

### The Chrome DevTools Protocol definitions

- `specs/devtools-protocol/browser_protocol.json` and `js_protocol.json`, from the `devtools-protocol` npm package 0.0.1717327 (version and checksums in `specs/devtools-protocol/PIN.md`), compiled in: the types generated from them (`src/devtools/protocol/`, by `tools/devtools_protocol_gen.zig`) carry their descriptions, and `GET /json/protocol` serves the definitions.
- Copyright 2014 The Chromium Authors. All rights reserved.
- License: BSD-3-Clause, The DevTools protocol definitions' LICENSE (text AF below; `specs/devtools-protocol/LICENSE`).

### The Public Suffix List

- Mozilla's Public Suffix List (https://publicsuffix.org/), as `src/url/public_suffix_data.zig` holds it (generated from `public_suffix_list.dat` by `tools/url/generate_psl.zig`, its version and commit at its top) and as the table `tools/url/psl_table.zig` builds from that file and the build compiles in.
- License: Mozilla Public License 2.0 (text J below). The Source Code Form is https://publicsuffix.org/list/public_suffix_list.dat, and the form Crane compiles is `src/url/public_suffix_data.zig` in Crane's repository, https://github.com/crane-casa/crane.

### Unicode data

- Tables generated from the Unicode Character Database and compiled in: `src/url/idna/unicode_data.zig` (Unicode 17.0.0's `IdnaMappingTable.txt`, `DerivedBidiClass.txt`, `UnicodeData.txt` and the files its header lists), `src/infra/unicode_case.zig` (Unicode 17.0.0's `UnicodeData.txt`, `SpecialCasing.txt` and the files its header lists), `src/infra/unicode_identifiers.zig` (Unicode 15.1.0's `DerivedCoreProperties.txt`), `src/platform/kit/html_layout/line_break_classes.zig` (Unicode 18.0.0's `LineBreak.txt`, `EastAsianWidth.txt`, `DerivedGeneralCategory.txt` and `emoji-data.txt`), `src/picture/glyphs/bidi_classes.zig` (Unicode 18.0.0's `DerivedBidiClass.txt` and `BidiBrackets.txt`) and `src/picture/glyphs/syllable_letters.zig` and `mainland.zig` and `universal.zig` beside it (Unicode 18.0.0's `IndicSyllabicCategory.txt`, `IndicPositionalCategory.txt`, `UnicodeData.txt`, `ArabicShaping.txt`, `DerivedCoreProperties.txt` and `Scripts.txt`), and `src/platform/kit/html_layout/conjuncts.zig` (Unicode 18.0.0's `DerivedCoreProperties.txt`); the quotation marks of languages in `src/css/quote_marks.zig` (CLDR 49.1's `delimiters`); and the Unicode Text Segmentation properties of `src/intl/segmenter/` (UAX #29), compiled in for text editing: `word_break_classes.zig`, generated from Unicode 18.0.0's `WordBreakProperty.txt`, `LineBreak.txt`, `Scripts.txt` and `emoji-data.txt`, and `grapheme_classes.zig`, generated from its `GraphemeBreakProperty.txt`, `emoji-data.txt` and `DerivedCoreProperties.txt`; `word_break_rows.zig` and `grapheme_rows.zig`, the rows of Unicode 18.0.0's `WordBreakTest.txt` and `GraphemeBreakTest.txt`, are compiled into a test alone. The locale data a release carries is ICU's: its data file (`icudt78_dat`, ICU's CLDR-derived locale data and its Unicode data) is linked into every program and library (`icu_use_data_file = false`), under ICU's LICENSE (the ICU entry). Crane's own CLDR tables, `src/intl/cldr/embedded_data.zig` (generated by `tools/cldr/extract.zig`), are compiled into no release: v0.1.0's programs hold none of their symbols or strings (GitHub #493).
- Copyright © Unicode, Inc. (the Unicode Character Database's and CLDR's files).
- License: the Unicode License V3, the same text as ICU's: Unicode License V3: ICU's LICENSE (text I below).

### The WHATWG standards

- Text of WHATWG standards incorporated into Crane's source code and compiled in: the HTML Standard's user agent style sheets (`src/dom/style/html.css`, `html-quirks.css` and `html-hints.css`, from https://html.spec.whatwg.org/multipage/rendering.html), the Fullscreen API Standard's (`src/dom/style/fullscreen.css`), and the Encoding Standard's indexes (`src/encoding/*/*_index.zig`, from https://encoding.spec.whatwg.org/).
- Copyright © WHATWG (Apple, Google, Mozilla, Microsoft).
- License: BSD-3-Clause and CC BY 4.0: the WHATWG standards (text AM below).

### Liberation Fonts

- Nine fonts made of the Liberation Fonts 2.1.5 (https://github.com/liberationfonts/liberation-fonts), compiled in for the letters of a page that brings no font (`src/picture/glyphs/faces/serif*.ttf.gz`, `sans*.ttf.gz` and `mono.ttf.gz`): Crane Serif, Regular, Bold, Italic and Bold Italic, of Liberation Serif; Crane Sans, the same four, of Liberation Sans; and Crane Mono, Regular, of Liberation Mono. `tools/fonts/make_built_in_faces.zig` makes them: fewer characters, no hints and no rules for letters side by side. They are Modified Versions, so they have names of their own and none of the Reserved Font Names, and they stay under the same license.
- Digitized data copyright (c) 2010 Google Corporation with Reserved Font Arimo, Tinos and Cousine. Copyright (c) 2012 Red Hat, Inc. with Reserved Font Name Liberation.
- License: SIL Open Font License 1.1: the Liberation Fonts' LICENSE (text BD below; `src/picture/glyphs/faces/OFL.txt`).

### DejaVu Fonts

- Five fonts made of the DejaVu Fonts 2.37 (https://dejavu-fonts.github.io/), compiled in for the symbols and the scripts that those have not, by the same tool and in the same way (`src/picture/glyphs/faces/dejavu_*.ttf.gz`): Crane DejaVu Serif, Regular and Bold; Crane DejaVu Sans, Regular and Bold; and Crane DejaVu Sans Mono, Regular. None of their names has a word that the license keeps for the original fonts ("Bitstream", "Vera", "Tavmjong Bah", "Arev").
- Copyright (c) 2003 by Bitstream, Inc. All Rights Reserved. Bitstream Vera is a trademark of Bitstream, Inc. Copyright (c) 2006 by Tavmjong Bah. All Rights Reserved. DejaVu changes are in public domain.
- License: The DejaVu Fonts' LICENSE (text BE below; `src/picture/glyphs/faces/DEJAVU-LICENSE.txt`).

### STIX Two Math

- One font made of STIX Two Math, release 2.13 b171 (https://github.com/stipub/stixfonts, commit 744a22a4dd626cd14d75728aef34fc8ad7c85db0, `fonts/static_ttf/STIXTwoMath-Regular.ttf`), compiled in for the signs of formulas that grow with what they stand beside (`src/picture/glyphs/faces/math.ttf.gz`): Crane Math, Regular. `tools/fonts/make_built_in_faces.zig` makes it: those signs and what they grow with alone, without hints, and of the font's tables for formulas what is of these. It is a Modified Version, so it has a name of its own and not the Reserved Font Name, and it stays under the same license.
- Copyright 2001-2021 The STIX Fonts Project Authors (https://github.com/stipub/stixfonts), with Reserved Font Name "TM Math". STIX Fonts™ is a trademark of The Institute of Electrical and Electronics Engineers, Inc.
- License: SIL Open Font License 1.1: the STIX fonts' OFL.txt (text BF below; `src/picture/glyphs/faces/STIX-OFL.txt`).

### The W3C's standards

- Text of W3C standards incorporated into Crane's source code and compiled in: the predefined counter styles (`src/css/counter_styles.css`, from CSS Counter Styles Level 3, sections 6 and 7, https://www.w3.org/TR/css-counter-styles-3/), the rule for a marker in `src/dom/style/marker.css` (from CSS Lists and Counters Module Level 3, https://www.w3.org/TR/css-lists-3/), the style sheet of formulas (`src/dom/style/mathml.css`, from MathML Core, Appendix A, https://www.w3.org/TR/mathml-core/), and the interfaces, dictionaries, enumerations and callbacks of `src/webidl/` that are generated from the interface definitions in the W3C's standards (`specs/idl/`, whose files each name their standard and its address in their first lines; `specs/idl/WEBREF.md` says which revision they are). The style sheets and the definitions are changed: put together, added to, and turned into Zig.
- This software includes material copied from or derived from the documents named above. Copyright © 2015-2026 World Wide Web Consortium. https://www.w3.org/copyright/software-license-2023/
- License: The W3C Software and Document License (text AY below).

## License texts

### A. BSD-2-Clause (Apple), as it appears in the Blink editing files

```
Copyright (C) 2004, 2005, 2006, 2007, 2008, 2009 Apple Inc. All rights
reserved.

Copyright (C) 2004, 2005, 2006, 2007 Apple Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY APPLE COMPUTER, INC. ``AS IS'' AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE COMPUTER, INC. OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### B. BSD-3-Clause (Google), as it appears in `number_input_type.cc`

```
Copyright (C) 2010 Google Inc. All rights reserved.
Copyright (C) 2011 Apple Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
    * Neither the name of Google Inc. nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### C. BSD-3-Clause (The Chromium Authors), Chromium's `LICENSE`

```
Copyright 2015 The Chromium Authors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

   * Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above
copyright notice, this list of conditions and the following disclaimer
in the documentation and/or other materials provided with the
distribution.
   * Neither the name of Google LLC nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### D. BSD-3-Clause (web-platform-tests), WPT's `LICENSE.md`

```
Copyright © web-platform-tests contributors

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### E. BSD-3-Clause (the V8 project authors), V8's `LICENSE` (the part for V8's own code)

```
Copyright 2014, the V8 project authors. All rights reserved.
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### F. MIT (ajv), ajv's `LICENSE`

```
The MIT License (MIT)

Copyright (c) 2015-2017 Evgeny Poberezkin

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### G. Apache License 2.0

Source: BoringSSL's `LICENSE` at `5b83e5d1abf0`, its first 203 lines: the Apache License 2.0, word for word the text in Abseil's, Highway's and calendrical_calculations' `LICENSE` and in the Rust toolchain's `licenses/Apache-2.0.txt` (calendrical_calculations fills in its appendix's copyright line).

```

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```

### H. LLVM's LICENSE.TXT: Apache License 2.0 with LLVM Exceptions

Source: libc++'s `LICENSE.TXT` (V8's `third_party/libc++/src/LICENSE.TXT`). libc++abi's `LICENSE.TXT` (V8's `third_party/libc++abi/src/LICENSE.TXT`) and libunwind's (the Zig toolchain's `lib/libunwind/LICENSE.TXT`) are the same file but for line 240, which reads "The libc++abi library is dual licensed under both the University of Illinois" and "The libunwind library is dual licensed under both the University of Illinois" in them.

```
==============================================================================
The LLVM Project is under the Apache License v2.0 with LLVM Exceptions:
==============================================================================

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

    TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

    1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

    2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

    3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

    4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

    5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

    6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

    7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

    8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

    9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

    END OF TERMS AND CONDITIONS

    APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

    Copyright [yyyy] [name of copyright owner]

    Licensed under the Apache License, Version 2.0 (the "License");
    you may not use this file except in compliance with the License.
    You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

    Unless required by applicable law or agreed to in writing, software
    distributed under the License is distributed on an "AS IS" BASIS,
    WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
    See the License for the specific language governing permissions and
    limitations under the License.


---- LLVM Exceptions to the Apache 2.0 License ----

As an exception, if, as a result of your compiling your source code, portions
of this Software are embedded into an Object form of such source code, you
may redistribute such embedded portions in such Object form without complying
with the conditions of Sections 4(a), 4(b) and 4(d) of the License.

In addition, if you combine or link compiled forms of this Software with
software that is licensed under the GPLv2 ("Combined Software") and if a
court of competent jurisdiction determines that the patent provision (Section
3), the indemnity provision (Section 9) or other Section of the License
conflicts with the conditions of the GPLv2, you may retroactively and
prospectively choose to deem waived or otherwise exclude such Section(s) of
the License, but only in their entirety and only with respect to the Combined
Software.

==============================================================================
Software from third parties included in the LLVM Project:
==============================================================================
The LLVM Project contains third party software which is under different license
terms. All such code will be identified clearly using at least one of two
mechanisms:
1) It will be in a separate directory tree with its own `LICENSE.txt` or
   `LICENSE` file at the top containing the specific license and restrictions
   which apply to that software, or
2) It will contain specific license and restriction terms at the top of every
   file.

==============================================================================
Legacy LLVM License (https://llvm.org/docs/DeveloperPolicy.html#legacy):
==============================================================================

The libc++ library is dual licensed under both the University of Illinois
"BSD-Like" license and the MIT license.  As a user of this code you may choose
to use it under either license.  As a contributor, you agree to allow your code
to be used under both.

Full text of the relevant licenses is included below.

==============================================================================

University of Illinois/NCSA
Open Source License

Copyright (c) 2009-2019 by the contributors listed in CREDITS.TXT

All rights reserved.

Developed by:

    LLVM Team

    University of Illinois at Urbana-Champaign

    http://llvm.org

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal with
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

    * Redistributions of source code must retain the above copyright notice,
      this list of conditions and the following disclaimers.

    * Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimers in the
      documentation and/or other materials provided with the distribution.

    * Neither the names of the LLVM Team, University of Illinois at
      Urbana-Champaign, nor the names of its contributors may be used to
      endorse or promote products derived from this Software without specific
      prior written permission.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
CONTRIBUTORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS WITH THE
SOFTWARE.

==============================================================================

Copyright (c) 2009-2014 by the contributors listed in CREDITS.TXT

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### I. Unicode License V3: ICU's LICENSE

Source: ICU 78's `LICENSE` (V8's `third_party/icu/LICENSE`), the whole file.

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 2016-2025 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.

SPDX-License-Identifier: Unicode-3.0

----------------------------------------------------------------------

Third-Party Software Licenses

This section contains third-party software notices and/or additional
terms for licensed third-party software components included within ICU
libraries.

----------------------------------------------------------------------

ICU License - ICU 1.8.1 to ICU 57.1

COPYRIGHT AND PERMISSION NOTICE

Copyright (c) 1995-2016 International Business Machines Corporation and others
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, and/or sell copies of the Software, and to permit persons
to whom the Software is furnished to do so, provided that the above
copyright notice(s) and this permission notice appear in all copies of
the Software and that both the above copyright notice(s) and this
permission notice appear in supporting documentation.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF THIRD PARTY RIGHTS. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR
HOLDERS INCLUDED IN THIS NOTICE BE LIABLE FOR ANY CLAIM, OR ANY
SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES, OR ANY DAMAGES WHATSOEVER
RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF
CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN
CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

Except as contained in this notice, the name of a copyright holder
shall not be used in advertising or otherwise to promote the sale, use
or other dealings in this Software without prior written authorization
of the copyright holder.

All trademarks and registered trademarks mentioned herein are the
property of their respective owners.

----------------------------------------------------------------------

Chinese/Japanese Word Break Dictionary Data (cjdict.txt)

 #     The Google Chrome software developed by Google is licensed under
 # the BSD license. Other software included in this distribution is
 # provided under other licenses, as set forth below.
 #
 #  The BSD License
 #  http://opensource.org/licenses/bsd-license.php
 #  Copyright (C) 2006-2008, Google Inc.
 #
 #  All rights reserved.
 #
 #  Redistribution and use in source and binary forms, with or without
 # modification, are permitted provided that the following conditions are met:
 #
 #  Redistributions of source code must retain the above copyright notice,
 # this list of conditions and the following disclaimer.
 #  Redistributions in binary form must reproduce the above
 # copyright notice, this list of conditions and the following
 # disclaimer in the documentation and/or other materials provided with
 # the distribution.
 #  Neither the name of  Google Inc. nor the names of its
 # contributors may be used to endorse or promote products derived from
 # this software without specific prior written permission.
 #
 #
 #  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
 # CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
 # INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
 # MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 # DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
 # LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 # CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 # SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
 # BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
 # LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
 # NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 # SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 #
 #
 #  The word list in cjdict.txt are generated by combining three word lists
 # listed below with further processing for compound word breaking. The
 # frequency is generated with an iterative training against Google web
 # corpora.
 #
 #  * Libtabe (Chinese)
 #    - https://sourceforge.net/project/?group_id=1519
 #    - Its license terms and conditions are shown below.
 #
 #  * IPADIC (Japanese)
 #    - http://chasen.aist-nara.ac.jp/chasen/distribution.html
 #    - Its license terms and conditions are shown below.
 #
 #  ---------COPYING.libtabe ---- BEGIN--------------------
 #
 #  /*
 #   * Copyright (c) 1999 TaBE Project.
 #   * Copyright (c) 1999 Pai-Hsiang Hsiao.
 #   * All rights reserved.
 #   *
 #   * Redistribution and use in source and binary forms, with or without
 #   * modification, are permitted provided that the following conditions
 #   * are met:
 #   *
 #   * . Redistributions of source code must retain the above copyright
 #   *   notice, this list of conditions and the following disclaimer.
 #   * . Redistributions in binary form must reproduce the above copyright
 #   *   notice, this list of conditions and the following disclaimer in
 #   *   the documentation and/or other materials provided with the
 #   *   distribution.
 #   * . Neither the name of the TaBE Project nor the names of its
 #   *   contributors may be used to endorse or promote products derived
 #   *   from this software without specific prior written permission.
 #   *
 #   * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 #   * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 #   * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
 #   * FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
 #   * REGENTS OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
 #   * INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 #   * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 #   * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 #   * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 #   * STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 #   * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED
 #   * OF THE POSSIBILITY OF SUCH DAMAGE.
 #   */
 #
 #  /*
 #   * Copyright (c) 1999 Computer Systems and Communication Lab,
 #   *                    Institute of Information Science, Academia
 #       *                    Sinica. All rights reserved.
 #   *
 #   * Redistribution and use in source and binary forms, with or without
 #   * modification, are permitted provided that the following conditions
 #   * are met:
 #   *
 #   * . Redistributions of source code must retain the above copyright
 #   *   notice, this list of conditions and the following disclaimer.
 #   * . Redistributions in binary form must reproduce the above copyright
 #   *   notice, this list of conditions and the following disclaimer in
 #   *   the documentation and/or other materials provided with the
 #   *   distribution.
 #   * . Neither the name of the Computer Systems and Communication Lab
 #   *   nor the names of its contributors may be used to endorse or
 #   *   promote products derived from this software without specific
 #   *   prior written permission.
 #   *
 #   * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 #   * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 #   * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
 #   * FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
 #   * REGENTS OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
 #   * INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 #   * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 #   * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 #   * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 #   * STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 #   * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED
 #   * OF THE POSSIBILITY OF SUCH DAMAGE.
 #   */
 #
 #  Copyright 1996 Chih-Hao Tsai @ Beckman Institute,
 #      University of Illinois
 #  c-tsai4@uiuc.edu  http://casper.beckman.uiuc.edu/~c-tsai4
 #
 #  ---------------COPYING.libtabe-----END--------------------------------
 #
 #
 #  ---------------COPYING.ipadic-----BEGIN-------------------------------
 #
 #  Copyright 2000, 2001, 2002, 2003 Nara Institute of Science
 #  and Technology.  All Rights Reserved.
 #
 #  Use, reproduction, and distribution of this software is permitted.
 #  Any copy of this software, whether in its original form or modified,
 #  must include both the above copyright notice and the following
 #  paragraphs.
 #
 #  Nara Institute of Science and Technology (NAIST),
 #  the copyright holders, disclaims all warranties with regard to this
 #  software, including all implied warranties of merchantability and
 #  fitness, in no event shall NAIST be liable for
 #  any special, indirect or consequential damages or any damages
 #  whatsoever resulting from loss of use, data or profits, whether in an
 #  action of contract, negligence or other tortuous action, arising out
 #  of or in connection with the use or performance of this software.
 #
 #  A large portion of the dictionary entries
 #  originate from ICOT Free Software.  The following conditions for ICOT
 #  Free Software applies to the current dictionary as well.
 #
 #  Each User may also freely distribute the Program, whether in its
 #  original form or modified, to any third party or parties, PROVIDED
 #  that the provisions of Section 3 ("NO WARRANTY") will ALWAYS appear
 #  on, or be attached to, the Program, which is distributed substantially
 #  in the same form as set out herein and that such intended
 #  distribution, if actually made, will neither violate or otherwise
 #  contravene any of the laws and regulations of the countries having
 #  jurisdiction over the User or the intended distribution itself.
 #
 #  NO WARRANTY
 #
 #  The program was produced on an experimental basis in the course of the
 #  research and development conducted during the project and is provided
 #  to users as so produced on an experimental basis.  Accordingly, the
 #  program is provided without any warranty whatsoever, whether express,
 #  implied, statutory or otherwise.  The term "warranty" used herein
 #  includes, but is not limited to, any warranty of the quality,
 #  performance, merchantability and fitness for a particular purpose of
 #  the program and the nonexistence of any infringement or violation of
 #  any right of any third party.
 #
 #  Each user of the program will agree and understand, and be deemed to
 #  have agreed and understood, that there is no warranty whatsoever for
 #  the program and, accordingly, the entire risk arising from or
 #  otherwise connected with the program is assumed by the user.
 #
 #  Therefore, neither ICOT, the copyright holder, or any other
 #  organization that participated in or was otherwise related to the
 #  development of the program and their respective officials, directors,
 #  officers and other employees shall be held liable for any and all
 #  damages, including, without limitation, general, special, incidental
 #  and consequential damages, arising out of or otherwise in connection
 #  with the use or inability to use the program or any product, material
 #  or result produced or otherwise obtained by using the program,
 #  regardless of whether they have been advised of, or otherwise had
 #  knowledge of, the possibility of such damages at any time during the
 #  project or thereafter.  Each user will be deemed to have agreed to the
 #  foregoing by his or her commencement of use of the program.  The term
 #  "use" as used herein includes, but is not limited to, the use,
 #  modification, copying and distribution of the program and the
 #  production of secondary products from the program.
 #
 #  In the case where the program, whether in its original form or
 #  modified, was distributed or delivered to or received by a user from
 #  any person, organization or entity other than ICOT, unless it makes or
 #  grants independently of ICOT any specific warranty to the user in
 #  writing, such person, organization or entity, will also be exempted
 #  from and not be held liable to the user for any such damages as noted
 #  above as far as the program is concerned.
 #
 #  ---------------COPYING.ipadic-----END----------------------------------

----------------------------------------------------------------------

Lao Word Break Dictionary Data (laodict.txt)

 # Copyright (C) 2016 and later: Unicode, Inc. and others.
 # License & terms of use: http://www.unicode.org/copyright.html
 # Copyright (c) 2015 International Business Machines Corporation
 # and others. All Rights Reserved.
 #
 # Project: https://github.com/rober42539/lao-dictionary
 # Dictionary: https://github.com/rober42539/lao-dictionary/laodict.txt
 # License: https://github.com/rober42539/lao-dictionary/LICENSE.txt
 #          (copied below)
 #
 #	This file is derived from the above dictionary version of Nov 22, 2020
 #  ----------------------------------------------------------------------
 #  Copyright (C) 2013 Brian Eugene Wilson, Robert Martin Campbell.
 #  All rights reserved.
 #
 #  Redistribution and use in source and binary forms, with or without
 #  modification, are permitted provided that the following conditions are met:
 #
 #  Redistributions of source code must retain the above copyright notice, this
 #  list of conditions and the following disclaimer. Redistributions in binary
 #  form must reproduce the above copyright notice, this list of conditions and
 #  the following disclaimer in the documentation and/or other materials
 #  provided with the distribution.
 #
 # THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 # "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 # LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
 # FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
 # COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
 # INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 # (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 # SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 # HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 # STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 # ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED
 # OF THE POSSIBILITY OF SUCH DAMAGE.
 #  --------------------------------------------------------------------------

----------------------------------------------------------------------

Burmese Word Break Dictionary Data (burmesedict.txt)

 #  Copyright (c) 2014 International Business Machines Corporation
 #  and others. All Rights Reserved.
 #
 #  This list is part of a project hosted at:
 #    github.com/kanyawtech/myanmar-karen-word-lists
 #
 #  --------------------------------------------------------------------------
 #  Copyright (c) 2013, LeRoy Benjamin Sharon
 #  All rights reserved.
 #
 #  Redistribution and use in source and binary forms, with or without
 #  modification, are permitted provided that the following conditions
 #  are met: Redistributions of source code must retain the above
 #  copyright notice, this list of conditions and the following
 #  disclaimer.  Redistributions in binary form must reproduce the
 #  above copyright notice, this list of conditions and the following
 #  disclaimer in the documentation and/or other materials provided
 #  with the distribution.
 #
 #    Neither the name Myanmar Karen Word Lists, nor the names of its
 #    contributors may be used to endorse or promote products derived
 #    from this software without specific prior written permission.
 #
 #  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
 #  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
 #  INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
 #  MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 #  DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS
 #  BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 #  EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
 #  TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 #  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
 #  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR
 #  TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
 #  THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 #  SUCH DAMAGE.
 #  --------------------------------------------------------------------------

----------------------------------------------------------------------

Time Zone Database

  ICU uses the public domain data and code derived from Time Zone
Database for its time zone support. The ownership of the TZ database
is explained in BCP 175: Procedure for Maintaining the Time Zone
Database section 7.

 # 7.  Database Ownership
 #
 #    The TZ database itself is not an IETF Contribution or an IETF
 #    document.  Rather it is a pre-existing and regularly updated work
 #    that is in the public domain, and is intended to remain in the
 #    public domain.  Therefore, BCPs 78 [RFC5378] and 79 [RFC3979] do
 #    not apply to the TZ Database or contributions that individuals make
 #    to it.  Should any claims be made and substantiated against the TZ
 #    Database, the organization that is providing the IANA
 #    Considerations defined in this RFC, under the memorandum of
 #    understanding with the IETF, currently ICANN, may act in accordance
 #    with all competent court orders.  No ownership claims will be made
 #    by ICANN or the IETF Trust on the database or the code.  Any person
 #    making a contribution to the database or code waives all rights to
 #    future claims in that contribution or in the TZ Database.

----------------------------------------------------------------------

Google double-conversion

Copyright 2006-2011, the V8 project authors. All rights reserved.
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

----------------------------------------------------------------------

JSON parsing library (nlohmann/json)

File: vendor/json/upstream/single_include/nlohmann/json.hpp (only for ICU4C)

MIT License

Copyright (c) 2013-2022 Niels Lohmann

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

----------------------------------------------------------------------

File: aclocal.m4 (only for ICU4C)
Section: pkg.m4 - Macros to locate and utilise pkg-config.


Copyright © 2004 Scott James Remnant <scott@netsplit.com>.
Copyright © 2012-2015 Dan Nicholson <dbn.lists@gmail.com>

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, write to the Free Software
Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA
02111-1307, USA.

As a special exception to the GNU General Public License, if you
distribute this file as part of a program that contains a
configuration script generated by Autoconf, you may include it under
the same distribution terms that you use for the rest of that
program.


(The condition for the exception is fulfilled because
ICU4C includes a configuration script generated by Autoconf,
namely the `configure` script.)

----------------------------------------------------------------------

File: config.guess (only for ICU4C)


This file is free software; you can redistribute it and/or modify it
under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, see <https://www.gnu.org/licenses/>.

As a special exception to the GNU General Public License, if you
distribute this file as part of a program that contains a
configuration script generated by Autoconf, you may include it under
the same distribution terms that you use for the rest of that
program.  This Exception is an additional permission under section 7
of the GNU General Public License, version 3 ("GPLv3").


(The condition for the exception is fulfilled because
ICU4C includes a configuration script generated by Autoconf,
namely the `configure` script.)

----------------------------------------------------------------------

File: install-sh (only for ICU4C)


Copyright 1991 by the Massachusetts Institute of Technology

Permission to use, copy, modify, distribute, and sell this software and its
documentation for any purpose is hereby granted without fee, provided that
the above copyright notice appear in all copies and that both that
copyright notice and this permission notice appear in supporting
documentation, and that the name of M.I.T. not be used in advertising or
publicity pertaining to distribution of the software without specific,
written prior permission.  M.I.T. makes no representations about the
suitability of this software for any purpose.  It is provided "as is"
without express or implied warranty.

----------------------------------------------------------------------

File: sorttable.js (only for ICU4J)

The MIT Licence, for code from kryogenix.org

Code downloaded from the Browser Experiments section of kryogenix.org is
licenced under the so-called MIT licence. The licence is below.

Copyright (c) 1997-date Stuart Langridge

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### J. Mozilla Public License 2.0

Source: https://www.mozilla.org/media/MPL/2.0/index.txt

```
Mozilla Public License Version 2.0
==================================

1. Definitions
--------------

1.1. "Contributor"
    means each individual or legal entity that creates, contributes to
    the creation of, or owns Covered Software.

1.2. "Contributor Version"
    means the combination of the Contributions of others (if any) used
    by a Contributor and that particular Contributor's Contribution.

1.3. "Contribution"
    means Covered Software of a particular Contributor.

1.4. "Covered Software"
    means Source Code Form to which the initial Contributor has attached
    the notice in Exhibit A, the Executable Form of such Source Code
    Form, and Modifications of such Source Code Form, in each case
    including portions thereof.

1.5. "Incompatible With Secondary Licenses"
    means

    (a) that the initial Contributor has attached the notice described
        in Exhibit B to the Covered Software; or

    (b) that the Covered Software was made available under the terms of
        version 1.1 or earlier of the License, but not also under the
        terms of a Secondary License.

1.6. "Executable Form"
    means any form of the work other than Source Code Form.

1.7. "Larger Work"
    means a work that combines Covered Software with other material, in
    a separate file or files, that is not Covered Software.

1.8. "License"
    means this document.

1.9. "Licensable"
    means having the right to grant, to the maximum extent possible,
    whether at the time of the initial grant or subsequently, any and
    all of the rights conveyed by this License.

1.10. "Modifications"
    means any of the following:

    (a) any file in Source Code Form that results from an addition to,
        deletion from, or modification of the contents of Covered
        Software; or

    (b) any new file in Source Code Form that contains any Covered
        Software.

1.11. "Patent Claims" of a Contributor
    means any patent claim(s), including without limitation, method,
    process, and apparatus claims, in any patent Licensable by such
    Contributor that would be infringed, but for the grant of the
    License, by the making, using, selling, offering for sale, having
    made, import, or transfer of either its Contributions or its
    Contributor Version.

1.12. "Secondary License"
    means either the GNU General Public License, Version 2.0, the GNU
    Lesser General Public License, Version 2.1, the GNU Affero General
    Public License, Version 3.0, or any later versions of those
    licenses.

1.13. "Source Code Form"
    means the form of the work preferred for making modifications.

1.14. "You" (or "Your")
    means an individual or a legal entity exercising rights under this
    License. For legal entities, "You" includes any entity that
    controls, is controlled by, or is under common control with You. For
    purposes of this definition, "control" means (a) the power, direct
    or indirect, to cause the direction or management of such entity,
    whether by contract or otherwise, or (b) ownership of more than
    fifty percent (50%) of the outstanding shares or beneficial
    ownership of such entity.

2. License Grants and Conditions
--------------------------------

2.1. Grants

Each Contributor hereby grants You a world-wide, royalty-free,
non-exclusive license:

(a) under intellectual property rights (other than patent or trademark)
    Licensable by such Contributor to use, reproduce, make available,
    modify, display, perform, distribute, and otherwise exploit its
    Contributions, either on an unmodified basis, with Modifications, or
    as part of a Larger Work; and

(b) under Patent Claims of such Contributor to make, use, sell, offer
    for sale, have made, import, and otherwise transfer either its
    Contributions or its Contributor Version.

2.2. Effective Date

The licenses granted in Section 2.1 with respect to any Contribution
become effective for each Contribution on the date the Contributor first
distributes such Contribution.

2.3. Limitations on Grant Scope

The licenses granted in this Section 2 are the only rights granted under
this License. No additional rights or licenses will be implied from the
distribution or licensing of Covered Software under this License.
Notwithstanding Section 2.1(b) above, no patent license is granted by a
Contributor:

(a) for any code that a Contributor has removed from Covered Software;
    or

(b) for infringements caused by: (i) Your and any other third party's
    modifications of Covered Software, or (ii) the combination of its
    Contributions with other software (except as part of its Contributor
    Version); or

(c) under Patent Claims infringed by Covered Software in the absence of
    its Contributions.

This License does not grant any rights in the trademarks, service marks,
or logos of any Contributor (except as may be necessary to comply with
the notice requirements in Section 3.4).

2.4. Subsequent Licenses

No Contributor makes additional grants as a result of Your choice to
distribute the Covered Software under a subsequent version of this
License (see Section 10.2) or under the terms of a Secondary License (if
permitted under the terms of Section 3.3).

2.5. Representation

Each Contributor represents that the Contributor believes its
Contributions are its original creation(s) or it has sufficient rights
to grant the rights to its Contributions conveyed by this License.

2.6. Fair Use

This License is not intended to limit any rights You have under
applicable copyright doctrines of fair use, fair dealing, or other
equivalents.

2.7. Conditions

Sections 3.1, 3.2, 3.3, and 3.4 are conditions of the licenses granted
in Section 2.1.

3. Responsibilities
-------------------

3.1. Distribution of Source Form

All distribution of Covered Software in Source Code Form, including any
Modifications that You create or to which You contribute, must be under
the terms of this License. You must inform recipients that the Source
Code Form of the Covered Software is governed by the terms of this
License, and how they can obtain a copy of this License. You may not
attempt to alter or restrict the recipients' rights in the Source Code
Form.

3.2. Distribution of Executable Form

If You distribute Covered Software in Executable Form then:

(a) such Covered Software must also be made available in Source Code
    Form, as described in Section 3.1, and You must inform recipients of
    the Executable Form how they can obtain a copy of such Source Code
    Form by reasonable means in a timely manner, at a charge no more
    than the cost of distribution to the recipient; and

(b) You may distribute such Executable Form under the terms of this
    License, or sublicense it under different terms, provided that the
    license for the Executable Form does not attempt to limit or alter
    the recipients' rights in the Source Code Form under this License.

3.3. Distribution of a Larger Work

You may create and distribute a Larger Work under terms of Your choice,
provided that You also comply with the requirements of this License for
the Covered Software. If the Larger Work is a combination of Covered
Software with a work governed by one or more Secondary Licenses, and the
Covered Software is not Incompatible With Secondary Licenses, this
License permits You to additionally distribute such Covered Software
under the terms of such Secondary License(s), so that the recipient of
the Larger Work may, at their option, further distribute the Covered
Software under the terms of either this License or such Secondary
License(s).

3.4. Notices

You may not remove or alter the substance of any license notices
(including copyright notices, patent notices, disclaimers of warranty,
or limitations of liability) contained within the Source Code Form of
the Covered Software, except that You may alter any license notices to
the extent required to remedy known factual inaccuracies.

3.5. Application of Additional Terms

You may choose to offer, and to charge a fee for, warranty, support,
indemnity or liability obligations to one or more recipients of Covered
Software. However, You may do so only on Your own behalf, and not on
behalf of any Contributor. You must make it absolutely clear that any
such warranty, support, indemnity, or liability obligation is offered by
You alone, and You hereby agree to indemnify every Contributor for any
liability incurred by such Contributor as a result of warranty, support,
indemnity or liability terms You offer. You may include additional
disclaimers of warranty and limitations of liability specific to any
jurisdiction.

4. Inability to Comply Due to Statute or Regulation
---------------------------------------------------

If it is impossible for You to comply with any of the terms of this
License with respect to some or all of the Covered Software due to
statute, judicial order, or regulation then You must: (a) comply with
the terms of this License to the maximum extent possible; and (b)
describe the limitations and the code they affect. Such description must
be placed in a text file included with all distributions of the Covered
Software under this License. Except to the extent prohibited by statute
or regulation, such description must be sufficiently detailed for a
recipient of ordinary skill to be able to understand it.

5. Termination
--------------

5.1. The rights granted under this License will terminate automatically
if You fail to comply with any of its terms. However, if You become
compliant, then the rights granted under this License from a particular
Contributor are reinstated (a) provisionally, unless and until such
Contributor explicitly and finally terminates Your grants, and (b) on an
ongoing basis, if such Contributor fails to notify You of the
non-compliance by some reasonable means prior to 60 days after You have
come back into compliance. Moreover, Your grants from a particular
Contributor are reinstated on an ongoing basis if such Contributor
notifies You of the non-compliance by some reasonable means, this is the
first time You have received notice of non-compliance with this License
from such Contributor, and You become compliant prior to 30 days after
Your receipt of the notice.

5.2. If You initiate litigation against any entity by asserting a patent
infringement claim (excluding declaratory judgment actions,
counter-claims, and cross-claims) alleging that a Contributor Version
directly or indirectly infringes any patent, then the rights granted to
You by any and all Contributors for the Covered Software under Section
2.1 of this License shall terminate.

5.3. In the event of termination under Sections 5.1 or 5.2 above, all
end user license agreements (excluding distributors and resellers) which
have been validly granted by You or Your distributors under this License
prior to termination shall survive termination.

************************************************************************
*                                                                      *
*  6. Disclaimer of Warranty                                           *
*  -------------------------                                           *
*                                                                      *
*  Covered Software is provided under this License on an "as is"       *
*  basis, without warranty of any kind, either expressed, implied, or  *
*  statutory, including, without limitation, warranties that the       *
*  Covered Software is free of defects, merchantable, fit for a        *
*  particular purpose or non-infringing. The entire risk as to the     *
*  quality and performance of the Covered Software is with You.        *
*  Should any Covered Software prove defective in any respect, You     *
*  (not any Contributor) assume the cost of any necessary servicing,   *
*  repair, or correction. This disclaimer of warranty constitutes an   *
*  essential part of this License. No use of any Covered Software is   *
*  authorized under this License except under this disclaimer.         *
*                                                                      *
************************************************************************

************************************************************************
*                                                                      *
*  7. Limitation of Liability                                          *
*  --------------------------                                          *
*                                                                      *
*  Under no circumstances and under no legal theory, whether tort      *
*  (including negligence), contract, or otherwise, shall any           *
*  Contributor, or anyone who distributes Covered Software as          *
*  permitted above, be liable to You for any direct, indirect,         *
*  special, incidental, or consequential damages of any character      *
*  including, without limitation, damages for lost profits, loss of    *
*  goodwill, work stoppage, computer failure or malfunction, or any    *
*  and all other commercial damages or losses, even if such party      *
*  shall have been informed of the possibility of such damages. This   *
*  limitation of liability shall not apply to liability for death or   *
*  personal injury resulting from such party's negligence to the       *
*  extent applicable law prohibits such limitation. Some               *
*  jurisdictions do not allow the exclusion or limitation of           *
*  incidental or consequential damages, so this exclusion and          *
*  limitation may not apply to You.                                    *
*                                                                      *
************************************************************************

8. Litigation
-------------

Any litigation relating to this License may be brought only in the
courts of a jurisdiction where the defendant maintains its principal
place of business and such litigation shall be governed by laws of that
jurisdiction, without reference to its conflict-of-law provisions.
Nothing in this Section shall prevent a party's ability to bring
cross-claims or counter-claims.

9. Miscellaneous
----------------

This License represents the complete agreement concerning the subject
matter hereof. If any provision of this License is held to be
unenforceable, such provision shall be reformed only to the extent
necessary to make it enforceable. Any law or regulation which provides
that the language of a contract shall be construed against the drafter
shall not be used to construe this License against a Contributor.

10. Versions of the License
---------------------------

10.1. New Versions

Mozilla Foundation is the license steward. Except as provided in Section
10.3, no one other than the license steward has the right to modify or
publish new versions of this License. Each version will be given a
distinguishing version number.

10.2. Effect of New Versions

You may distribute the Covered Software under the terms of the version
of the License under which You originally received the Covered Software,
or under the terms of any subsequent version published by the license
steward.

10.3. Modified Versions

If you create software not governed by this License, and you want to
create a new license for such software, you may create and use a
modified version of this License if you rename the license and remove
any references to the name of the license steward (except to note that
such modified license differs from this License).

10.4. Distributing Source Code Form that is Incompatible With Secondary
Licenses

If You choose to distribute Source Code Form that is Incompatible With
Secondary Licenses under the terms of this version of the License, the
notice described in Exhibit B of this License must be attached.

Exhibit A - Source Code Form License Notice
-------------------------------------------

  This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

If it is not possible or desirable to put the notice in a particular
file, then You may include the notice in a location (such as a LICENSE
file in a relevant directory) where a recipient would be likely to look
for such a notice.

You may add additional accurate notices of copyright ownership.

Exhibit B - "Incompatible With Secondary Licenses" Notice
---------------------------------------------------------

  This Source Code Form is "Incompatible With Secondary Licenses", as
  defined by the Mozilla Public License, v. 2.0.
```

### K. CC0 1.0 Universal: SipHash's LICENSE

Source: V8's `third_party/siphash/LICENSE`.

```
CC0 1.0 Universal

Statement of Purpose

The laws of most jurisdictions throughout the world automatically confer
exclusive Copyright and Related Rights (defined below) upon the creator and
subsequent owner(s) (each and all, an "owner") of an original work of
authorship and/or a database (each, a "Work").

Certain owners wish to permanently relinquish those rights to a Work for the
purpose of contributing to a commons of creative, cultural and scientific
works ("Commons") that the public can reliably and without fear of later
claims of infringement build upon, modify, incorporate in other works, reuse
and redistribute as freely as possible in any form whatsoever and for any
purposes, including without limitation commercial purposes. These owners may
contribute to the Commons to promote the ideal of a free culture and the
further production of creative, cultural and scientific works, or to gain
reputation or greater distribution for their Work in part through the use and
efforts of others.

For these and/or other purposes and motivations, and without any expectation
of additional consideration or compensation, the person associating CC0 with a
Work (the "Affirmer"), to the extent that he or she is an owner of Copyright
and Related Rights in the Work, voluntarily elects to apply CC0 to the Work
and publicly distribute the Work under its terms, with knowledge of his or her
Copyright and Related Rights in the Work and the meaning and intended legal
effect of CC0 on those rights.

1. Copyright and Related Rights. A Work made available under CC0 may be
protected by copyright and related or neighboring rights ("Copyright and
Related Rights"). Copyright and Related Rights include, but are not limited
to, the following:

  i. the right to reproduce, adapt, distribute, perform, display, communicate,
  and translate a Work;

  ii. moral rights retained by the original author(s) and/or performer(s);

  iii. publicity and privacy rights pertaining to a person's image or likeness
  depicted in a Work;

  iv. rights protecting against unfair competition in regards to a Work,
  subject to the limitations in paragraph 4(a), below;

  v. rights protecting the extraction, dissemination, use and reuse of data in
  a Work;

  vi. database rights (such as those arising under Directive 96/9/EC of the
  European Parliament and of the Council of 11 March 1996 on the legal
  protection of databases, and under any national implementation thereof,
  including any amended or successor version of such directive); and

  vii. other similar, equivalent or corresponding rights throughout the world
  based on applicable law or treaty, and any national implementations thereof.

2. Waiver. To the greatest extent permitted by, but not in contravention of,
applicable law, Affirmer hereby overtly, fully, permanently, irrevocably and
unconditionally waives, abandons, and surrenders all of Affirmer's Copyright
and Related Rights and associated claims and causes of action, whether now
known or unknown (including existing as well as future claims and causes of
action), in the Work (i) in all territories worldwide, (ii) for the maximum
duration provided by applicable law or treaty (including future time
extensions), (iii) in any current or future medium and for any number of
copies, and (iv) for any purpose whatsoever, including without limitation
commercial, advertising or promotional purposes (the "Waiver"). Affirmer makes
the Waiver for the benefit of each member of the public at large and to the
detriment of Affirmer's heirs and successors, fully intending that such Waiver
shall not be subject to revocation, rescission, cancellation, termination, or
any other legal or equitable action to disrupt the quiet enjoyment of the Work
by the public as contemplated by Affirmer's express Statement of Purpose.

3. Public License Fallback. Should any part of the Waiver for any reason be
judged legally invalid or ineffective under applicable law, then the Waiver
shall be preserved to the maximum extent permitted taking into account
Affirmer's express Statement of Purpose. In addition, to the extent the Waiver
is so judged Affirmer hereby grants to each affected person a royalty-free,
non transferable, non sublicensable, non exclusive, irrevocable and
unconditional license to exercise Affirmer's Copyright and Related Rights in
the Work (i) in all territories worldwide, (ii) for the maximum duration
provided by applicable law or treaty (including future time extensions), (iii)
in any current or future medium and for any number of copies, and (iv) for any
purpose whatsoever, including without limitation commercial, advertising or
promotional purposes (the "License"). The License shall be deemed effective as
of the date CC0 was applied by Affirmer to the Work. Should any part of the
License for any reason be judged legally invalid or ineffective under
applicable law, such partial invalidity or ineffectiveness shall not
invalidate the remainder of the License, and in such case Affirmer hereby
affirms that he or she will not (i) exercise any of his or her remaining
Copyright and Related Rights in the Work or (ii) assert any associated claims
and causes of action with respect to the Work, in either case contrary to
Affirmer's express Statement of Purpose.

4. Limitations and Disclaimers.

  a. No trademark or patent rights held by Affirmer are waived, abandoned,
  surrendered, licensed or otherwise affected by this document.

  b. Affirmer offers the Work as-is and makes no representations or warranties
  of any kind concerning the Work, express, implied, statutory or otherwise,
  including without limitation warranties of title, merchantability, fitness
  for a particular purpose, non infringement, or the absence of latent or
  other defects, accuracy, or the present or absence of errors, whether or not
  discoverable, all to the greatest extent permissible under applicable law.

  c. Affirmer disclaims responsibility for clearing rights of other persons
  that may apply to the Work or any use thereof, including without limitation
  any person's Copyright and Related Rights in the Work. Further, Affirmer
  disclaims responsibility for obtaining any necessary consents, permissions
  or other rights required for any use of the Work.

  d. Affirmer understands and acknowledges that Creative Commons is not a
  party to this document and has no duty or obligation with respect to this
  CC0 or use of the Work.

For more information, please see
<http://creativecommons.org/publicdomain/zero/1.0/>
```

### L. Boost Software License 1.0: Dragonbox's LICENSE-Boost

Source: V8's `third_party/dragonbox/src/LICENSE-Boost`.

```
Boost Software License - Version 1.0 - August 17th, 2003

Permission is hereby granted, free of charge, to any person or organization
obtaining a copy of the software and accompanying documentation covered by
this license (the "Software") to use, reproduce, display, distribute,
execute, and transmit the Software, and to prepare derivative works of the
Software, and to permit third-parties to whom the Software is furnished to
do so, all subject to the following:

The copyright notices in the Software and this entire statement, including
the above license grant, this restriction and the following disclaimer,
must be included in all copies of the Software, in whole or in part, and
all derivative works of the Software, unless such copies or derivative
works are solely in the form of machine-executable object code generated by
a source language processor.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE, TITLE AND NON-INFRINGEMENT. IN NO EVENT
SHALL THE COPYRIGHT HOLDERS OR ANYONE DISTRIBUTING THE SOFTWARE BE LIABLE
FOR ANY DAMAGES OR OTHER LIABILITY, WHETHER IN CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### M. The Unlicense: memchr's UNLICENSE

Source: memchr 2.8.3's `UNLICENSE` (crates.io).

```
This is free and unencumbered software released into the public domain.

Anyone is free to copy, modify, publish, use, compile, sell, or
distribute this software, either in source code form or as a compiled
binary, for any purpose, commercial or non-commercial, and by any
means.

In jurisdictions that recognize copyright laws, the author or authors
of this software dedicate any and all copyright interest in the
software to the public domain. We make this dedication for the benefit
of the public at large and to the detriment of our heirs and
successors. We intend this dedication to be an overt act of
relinquishment in perpetuity of all present and future rights to this
software under copyright law.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS BE LIABLE FOR ANY CLAIM, DAMAGES OR
OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.

For more information, please refer to <http://unlicense.org/>
```

### N. curl's COPYING

Source: `COPYING` in Crane's curl fork at `e1dd47c73e11946adbb43de480cf85c544de72d6` (unchanged since `61f0347745309932face8da70290317158215df5`).

```
COPYRIGHT AND PERMISSION NOTICE

Copyright (c) 1996 - 2025, Daniel Stenberg, <daniel@haxx.se>, and many
contributors, see the THANKS file.

All rights reserved.

Permission to use, copy, modify, and distribute this software for any purpose
with or without fee is hereby granted, provided that the above copyright
notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF THIRD PARTY RIGHTS. IN
NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE
OR OTHER DEALINGS IN THE SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall not
be used in advertising or otherwise to promote the sale, use or other dealings
in this Software without prior written authorization of the copyright holder.
```

### O. The IJG License: libjpeg-turbo's README.ijg

Source: The LEGAL ISSUES section of `README.ijg` in libjpeg-turbo 3.1.3 (`af9c1c268520`), lines 114-163.

```
LEGAL ISSUES
============

In plain English:

1. We don't promise that this software works.  (But if you find any bugs,
   please let us know!)
2. You can use this software for whatever you want.  You don't have to pay us.
3. You may not pretend that you wrote this software.  If you use it in a
   program, you must acknowledge somewhere in your documentation that
   you've used the IJG code.

In legalese:

The authors make NO WARRANTY or representation, either express or implied,
with respect to this software, its quality, accuracy, merchantability, or
fitness for a particular purpose.  This software is provided "AS IS", and you,
its user, assume the entire risk as to its quality and accuracy.

This software is copyright (C) 1991-2020, Thomas G. Lane, Guido Vollbeding.
All Rights Reserved except as specified below.

Permission is hereby granted to use, copy, modify, and distribute this
software (or portions thereof) for any purpose, without fee, subject to these
conditions:
(1) If any part of the source code for this software is distributed, then this
README file must be included, with this copyright and no-warranty notice
unaltered; and any additions, deletions, or changes to the original files
must be clearly indicated in accompanying documentation.
(2) If only executable code is distributed, then the accompanying
documentation must state that "this software is based in part on the work of
the Independent JPEG Group".
(3) Permission for use of this software is granted only if the user accepts
full responsibility for any undesirable consequences; the authors accept
NO LIABILITY for damages of any kind.

These conditions apply to any software derived from or based on the IJG code,
not just to the unmodified library.  If you use our work, you ought to
acknowledge us.

Permission is NOT granted for the use of any IJG author's name or company name
in advertising or publicity relating to this software or products derived from
it.  This software may be referred to only as "the Independent JPEG Group's
software".

We specifically permit and encourage the use of this software as the basis of
commercial products, provided that all warranty or liability claims are
assumed by the product vendor.
```

### P. libjpeg-turbo's LICENSE.md

Source: `LICENSE.md` in libjpeg-turbo 3.1.3 (`af9c1c268520`).

```
libjpeg-turbo Licenses
======================

libjpeg-turbo is covered by two compatible BSD-style open source licenses:

- The IJG (Independent JPEG Group) License, which is listed in
  [README.ijg](README.ijg)

  This license applies to the libjpeg API library and associated programs,
  including any code inherited from libjpeg and any modifications to that
  code.  Note that the libjpeg-turbo SIMD source code bears the
  [zlib License](https://opensource.org/licenses/Zlib), but in the context of
  the overall libjpeg API library, the terms of the zlib License are subsumed
  by the terms of the IJG License.

- The Modified (3-clause) BSD License, which is listed below

  This license applies to the TurboJPEG API library and associated programs, as
  well as the build system.  Note that the TurboJPEG API library wraps the
  libjpeg API library, so in the context of the overall TurboJPEG API library,
  both the terms of the IJG License and the terms of the Modified (3-clause)
  BSD License apply.


Complying with the libjpeg-turbo Licenses
=========================================

This section provides a roll-up of the libjpeg-turbo licensing terms, to the
best of our understanding.  This is not a license in and of itself.  It is
intended solely for clarification.

1.  If you are distributing a modified version of the libjpeg-turbo source,
    then:

    1.  You cannot alter or remove any existing copyright or license notices
        from the source.

        **Origin**
        - Clause 1 of the IJG License
        - Clause 1 of the Modified BSD License
        - Clauses 1 and 3 of the zlib License

    2.  You must add your own copyright notice to the header of each source
        file you modified, so others can tell that you modified that file.  (If
        there is not an existing copyright header in that file, then you can
        simply add a notice stating that you modified the file.)

        **Origin**
        - Clause 1 of the IJG License
        - Clause 2 of the zlib License

    3.  You must include the IJG README file, and you must not alter any of the
        copyright or license text in that file.

        **Origin**
        - Clause 1 of the IJG License

2.  If you are distributing only libjpeg-turbo binaries without the source, or
    if you are distributing an application that statically links with
    libjpeg-turbo, then:

    1.  Your product documentation must include a message stating:

        This software is based in part on the work of the Independent JPEG
        Group.

        **Origin**
        - Clause 2 of the IJG license

    2.  If your binary distribution includes or uses the TurboJPEG API, then
        your product documentation must include the text of the Modified BSD
        License (see below.)

        **Origin**
        - Clause 2 of the Modified BSD License

3.  You cannot use the name of the IJG or The libjpeg-turbo Project or the
    contributors thereof in advertising, publicity, etc.

    **Origin**
    - IJG License
    - Clause 3 of the Modified BSD License

4.  The IJG and The libjpeg-turbo Project do not warrant libjpeg-turbo to be
    free of defects, nor do we accept any liability for undesirable
    consequences resulting from your use of the software.

    **Origin**
    - IJG License
    - Modified BSD License
    - zlib License


The Modified (3-clause) BSD License
===================================

Copyright (C)2009-2025 D. R. Commander.  All Rights Reserved.<br>
Copyright (C)2015 Viktor Szathmáry.  All Rights Reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

- Redistributions of source code must retain the above copyright notice,
  this list of conditions and the following disclaimer.
- Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.
- Neither the name of the libjpeg-turbo Project nor the names of its
  contributors may be used to endorse or promote products derived from this
  software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.


Why Two Licenses?
=================

The zlib License could have been used instead of the Modified (3-clause) BSD
License, and since the IJG License effectively subsumes the distribution
conditions of the zlib License, this would have effectively placed
libjpeg-turbo binary distributions under the IJG License.  However, the IJG
License specifically refers to the Independent JPEG Group and does not extend
attribution and endorsement protections to other entities.  Thus, it was
desirable to choose a license that granted us the same protections for new code
that were granted to the IJG for code derived from their software.
```

### Q. zlib's LICENSE

Source: `LICENSE` in Chromium's zlib at `2ca6c6d74020a2b02b80741c68843ff121490186`; the one in V8's `third_party/zlib` is the same file.

```
Copyright notice:

 (C) 1995-2026 Jean-loup Gailly and Mark Adler

  This software is provided 'as-is', without any express or implied
  warranty.  In no event will the authors be held liable for any damages
  arising from the use of this software.

  Permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. The origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. If you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. Altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. This notice may not be removed or altered from any source distribution.

  Jean-loup Gailly        Mark Adler
  jloup@gzip.org          madler@alumni.caltech.edu
```

### R. NanoSVG's LICENSE.txt

Source: `LICENSE.txt` in NanoSVG at `239e102ec2c6`.

```
Copyright (c) 2013-14 Mikko Mononen memon@inside.org

This software is provided 'as-is', without any express or implied
warranty.  In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not
claim that you wrote the original software. If you use this software
in a product, an acknowledgment in the product documentation would be
appreciated but is not required.
2. Altered source versions must be plainly marked as such, and must not be
misrepresented as being the original software.
3. This notice may not be removed or altered from any source distribution.
```

### S. Brotli's LICENSE

Source: `LICENSE` in Brotli 1.2.1 (`db24a98aed38`).

```
Copyright (c) 2009, 2010, 2013-2016 by the Brotli Authors.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### T. Expat's COPYING

Source: `COPYING` in libexpat at `13360303a004`.

```
Copyright (c) 1998-2000 Thai Open Source Software Center Ltd and Clark Cooper
Copyright (c) 2001-2026 Expat maintainers

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### U. nghttp2's COPYING

Source: `COPYING` in Crane's nghttp2 fork at `c62429a6f83c`.

```
The MIT License

Copyright (c) 2012, 2014, 2015, 2016 Tatsuhiro Tsujikawa
Copyright (c) 2012, 2014, 2015, 2016 nghttp2 contributors

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### V. FP16's LICENSE

Source: V8's `third_party/fp16/LICENSE`.

```
The MIT License (MIT)

Copyright (c) 2017 Facebook Inc.
Copyright (c) 2017 Georgia Institute of Technology
Copyright 2019 Google LLC

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### W. fast_float's LICENSE-MIT

Source: V8's `third_party/fast_float/src/LICENSE-MIT`.

```
MIT License

Copyright (c) 2021 The fast_float authors

Permission is hereby granted, free of charge, to any
person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the
Software without restriction, including without
limitation the rights to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software
is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice
shall be included in all copies or substantial portions
of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF
ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT
SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### X. simdutf's LICENSE

Source: V8's `third_party/simdutf/LICENSE`.

```
Copyright 2021 The simdutf authors

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### Y. The UTF-8 decoder's LICENSE

Source: V8's `third_party/utf8-decoder/LICENSE`.

```
Copyright (c) 2008-2009 Bjoern Hoehrmann <bjoern@hoehrmann.de>

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Z. core_maths' LICENSE

Source: core_maths 0.1.1's `LICENSE` (V8's `third_party/rust/chromium_crates_io/vendor/core_maths-v0_1/LICENSE`).

```
MIT License

Copyright (c) 2024 Robert Bastian

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### AA. libm's LICENSE.txt

Source: libm 0.2.16's `LICENSE.txt` (V8's `third_party/rust/chromium_crates_io/vendor/libm-v0_2/LICENSE.txt`).

```
rust-lang/libm as a whole is available for use under the MIT license:

------------------------------------------------------------------------------
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
------------------------------------------------------------------------------

As a contributor, you agree that your code can be used under either the MIT
license or the Apache-2.0 license:

------------------------------------------------------------------------------
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
------------------------------------------------------------------------------

This Rust library contains the following copyrights:

    Copyright (c) 2018 Jorge Aparicio

Portions of this software are derived from third-party works licensed under
terms compatible with the above MIT license:

* musl libc https://www.musl-libc.org/. This library contains the following
  copyright:

      Copyright © 2005-2020 Rich Felker, et al.

* The CORE-MATH project https://core-math.gitlabpages.inria.fr/. CORE-MATH
  routines are available under the MIT license on a per-file basis.

The musl libc COPYRIGHT file also includes the following notice relevant to
math portions of the library:

------------------------------------------------------------------------------
Much of the math library code (src/math/* and src/complex/*) is
Copyright © 1993,2004 Sun Microsystems or
Copyright © 2003-2011 David Schultz or
Copyright © 2003-2009 Steven G. Kargl or
Copyright © 2003-2009 Bruce D. Evans or
Copyright © 2008 Stephen L. Moshier or
Copyright © 2017-2018 Arm Limited
and labelled as such in comments in the individual source files. All
have been licensed under extremely permissive terms.
------------------------------------------------------------------------------

Copyright notices are retained in src/* files where relevant.
```

### AB. Zig's LICENSE

Source: `LICENSE` in ziglang/zig at `0.17.1`.

```
The MIT License (Expat)

Copyright (c) Zig contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### AC. musl's COPYRIGHT

Source: `lib/libc/musl/COPYRIGHT` in the Zig toolchain (0.17.1).

```
musl as a whole is licensed under the following standard MIT license:

----------------------------------------------------------------------
Copyright © 2005-2020 Rich Felker, et al.

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
----------------------------------------------------------------------

Authors/contributors include:

A. Wilcox
Ada Worcester
Alex Dowad
Alex Suykov
Alexander Monakov
Andre McCurdy
Andrew Kelley
Anthony G. Basile
Aric Belsito
Arvid Picciani
Bartosz Brachaczek
Benjamin Peterson
Bobby Bingham
Boris Brezillon
Brent Cook
Chris Spiegel
Clément Vasseur
Daniel Micay
Daniel Sabogal
Daurnimator
David Carlier
David Edelsohn
Denys Vlasenko
Dmitry Ivanov
Dmitry V. Levin
Drew DeVault
Emil Renner Berthing
Fangrui Song
Felix Fietkau
Felix Janda
Gianluca Anzolin
Hauke Mehrtens
He X
Hiltjo Posthuma
Isaac Dunham
Jaydeep Patil
Jens Gustedt
Jeremy Huntwork
Jo-Philipp Wich
Joakim Sindholt
John Spencer
Julien Ramseier
Justin Cormack
Kaarle Ritvanen
Khem Raj
Kylie McClain
Leah Neukirchen
Luca Barbato
Luka Perkov
M Farkas-Dyck (Strake)
Mahesh Bodapati
Markus Wichmann
Masanori Ogino
Michael Clark
Michael Forney
Mikhail Kremnyov
Natanael Copa
Nicholas J. Kain
orc
Pascal Cuoq
Patrick Oppenlander
Petr Hosek
Petr Skocik
Pierre Carrier
Reini Urban
Rich Felker
Richard Pennington
Ryan Fairfax
Samuel Holland
Segev Finer
Shiz
sin
Solar Designer
Stefan Kristiansson
Stefan O'Rear
Szabolcs Nagy
Timo Teräs
Trutz Behn
Valentin Ochs
Will Dietz
William Haddon
William Pitcock

Portions of this software are derived from third-party works licensed
under terms compatible with the above MIT license:

The TRE regular expression implementation (src/regex/reg* and
src/regex/tre*) is Copyright © 2001-2008 Ville Laurikari and licensed
under a 2-clause BSD license (license text in the source files). The
included version has been heavily modified by Rich Felker in 2012, in
the interests of size, simplicity, and namespace cleanliness.

Much of the math library code (src/math/* and src/complex/*) is
Copyright © 1993,2004 Sun Microsystems or
Copyright © 2003-2011 David Schultz or
Copyright © 2003-2009 Steven G. Kargl or
Copyright © 2003-2009 Bruce D. Evans or
Copyright © 2008 Stephen L. Moshier or
Copyright © 2017-2018 Arm Limited
and labelled as such in comments in the individual source files. All
have been licensed under extremely permissive terms.

The ARM memcpy code (src/string/arm/memcpy.S) is Copyright © 2008
The Android Open Source Project and is licensed under a two-clause BSD
license. It was taken from Bionic libc, used on Android.

The AArch64 memcpy and memset code (src/string/aarch64/*) are
Copyright © 1999-2019, Arm Limited.

The implementation of DES for crypt (src/crypt/crypt_des.c) is
Copyright © 1994 David Burren. It is licensed under a BSD license.

The implementation of blowfish crypt (src/crypt/crypt_blowfish.c) was
originally written by Solar Designer and placed into the public
domain. The code also comes with a fallback permissive license for use
in jurisdictions that may not recognize the public domain.

The smoothsort implementation (src/stdlib/qsort.c) is Copyright © 2011
Valentin Ochs and is licensed under an MIT-style license.

The x86_64 port was written by Nicholas J. Kain and is licensed under
the standard MIT terms.

The mips and microblaze ports were originally written by Richard
Pennington for use in the ellcc project. The original code was adapted
by Rich Felker for build system and code conventions during upstream
integration. It is licensed under the standard MIT terms.

The mips64 port was contributed by Imagination Technologies and is
licensed under the standard MIT terms.

The powerpc port was also originally written by Richard Pennington,
and later supplemented and integrated by John Spencer. It is licensed
under the standard MIT terms.

All other files which have no copyright comments are original works
produced specifically for use as part of this library, written either
by Rich Felker, the main author of the library, or by one or more
contibutors listed above. Details on authorship of individual files
can be found in the git version control history of the project. The
omission of copyright and license comments in each file is in the
interest of source tree size.

In addition, permission is hereby granted for all public header files
(include/* and arch/*/bits/*) and crt files intended to be linked into
applications (crt/*, ldso/dlstart.c, and arch/*/crt_arch.h) to omit
the copyright notice and permission notice otherwise required by the
license, and to use these files without any requirement of
attribution. These files include substantial contributions from:

Bobby Bingham
John Spencer
Nicholas J. Kain
Rich Felker
Richard Pennington
Stefan Kristiansson
Szabolcs Nagy

all of whom have explicitly granted such permission.

This file previously contained text expressing a belief that most of
the files covered by the above exception were sufficiently trivial not
to be subject to copyright, resulting in confusion over whether it
negated the permissions granted in the license. In the spirit of
permissive licensing, and of not having licensing issues being an
obstacle to adoption, that text has been removed.
```

### AD. The GNU C Library's start files: their notice

Source: The notice at the top of `lib/libc/glibc/sysdeps/x86_64/start.S` in the pinned Zig toolchain (the other start files carry the same permission).

```
/* Startup code compliant to the ELF x86-64 ABI.
   Copyright (C) 2001-2026 Free Software Foundation, Inc.
   This file is part of the GNU C Library.

   The GNU C Library is free software; you can redistribute it and/or
   modify it under the terms of the GNU Lesser General Public
   License as published by the Free Software Foundation; either
   version 2.1 of the License, or (at your option) any later version.

   In addition to the permissions in the GNU Lesser General Public
   License, the Free Software Foundation gives you unlimited
   permission to link the compiled version of this file with other
   programs, and to distribute those programs without any restriction
   coming from the use of this file. (The GNU Lesser General Public
   License restrictions do apply in other respects; for example, they
   cover modification of the file, and distribution when not linked
   into another program.)

   Note that people who make modified versions of this file are not
   obligated to grant this special exception for their modified
   versions; it is their choice whether to do so. The GNU Lesser
   General Public License gives permission to release a modified
   version without this exception; this exception also makes it
   possible to release a modified version which carries forward this
   exception.

   The GNU C Library is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
   Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public
   License along with the GNU C Library; if not, see
   <https://www.gnu.org/licenses/>.  */
```

### AE. inspector_protocol's LICENSE

Source: V8's `third_party/inspector_protocol/LICENSE`.

```
// Copyright 2016 The Chromium Authors
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//    * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//    * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//    * Neither the name of Google Inc. nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AF. The DevTools protocol definitions' LICENSE

Source: `specs/devtools-protocol/LICENSE`, from the `devtools-protocol` npm package 0.0.1717327.

```
// Copyright 2014 The Chromium Authors. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//    * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//    * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//    * Neither the name of Google Inc. nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AG. V8's LICENSE

Source: V8 16.0.141.32's `LICENSE`.

```
This license applies to all parts of V8 that are not externally
maintained libraries.  The externally maintained libraries used by V8
are:

  - PCRE test suite, located in
    test/mjsunit/third_party/regexp-pcre/regexp-pcre.js.  This is based on the
    test suite from PCRE-7.3, which is copyrighted by the University
    of Cambridge and Google, Inc.  The copyright notice and license
    are embedded in regexp-pcre.js.

  - Layout tests, located in test/mjsunit/third_party/object-keys.  These are
    based on layout tests from webkit.org which are copyrighted by
    Apple Computer, Inc. and released under a 3-clause BSD license.

  - Strongtalk assembler, the basis of the files assembler-arm-inl.h,
    assembler-arm.cc, assembler-arm.h, assembler-ia32-inl.h,
    assembler-ia32.cc, assembler-ia32.h, assembler-x64-inl.h,
    assembler-x64.cc, assembler-x64.h, assembler.cc and assembler.h.
    This code is copyrighted by Sun Microsystems Inc. and released
    under a 3-clause BSD license.

  - Valgrind client API header, located at third_party/valgrind/valgrind.h
    This is released under the BSD license.

  - The Wasm C/C++ API headers, located at third_party/wasm-api/wasm.{h,hh}
    This is released under the Apache license. The API's upstream prototype
    implementation also formed the basis of V8's implementation in
    src/wasm/c-api.cc.

These libraries have their own licenses; we recommend you read them,
as their terms may differ from the terms below.

Further license information can be found in LICENSE files located in
sub-directories.

Copyright 2014, the V8 project authors. All rights reserved.
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AH. V8's LICENSE.v8

Source: V8 16.0.141.32's `LICENSE.v8`.

```
Copyright 2006-2011, the V8 project authors. All rights reserved.
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AI. V8's LICENSE.strongtalk

Source: V8 16.0.141.32's `LICENSE.strongtalk`.

```
Copyright (c) 1994-2006 Sun Microsystems Inc.
All Rights Reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

- Redistributions of source code must retain the above copyright notice,
this list of conditions and the following disclaimer.

- Redistribution in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of Sun Microsystems or the names of contributors may
be used to endorse or promote products derived from this software without
specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AJ. V8's LICENSE.fdlibm

Source: V8 16.0.141.32's `LICENSE.fdlibm`.

```
Copyright (C) 1993-2004 by Sun Microsystems, Inc. All rights reserved.

Developed at SunSoft, a Sun Microsystems, Inc. business.
Permission to use, copy, modify, and distribute this
software is freely granted, provided that this notice
is preserved.
```

### AK. Valgrind's LICENSE (valgrind.h)

Source: V8's `third_party/valgrind/LICENSE`.

```
----------------------------------------------------------------

Notice that the following BSD-style license applies to this one
file (valgrind.h) only.  The rest of Valgrind is licensed under the
terms of the GNU General Public License, version 2, unless
otherwise indicated.  See the COPYING file in the source
distribution for details.

----------------------------------------------------------------

This file is part of Valgrind, a dynamic binary instrumentation
framework.

Copyright (C) 2000-2010 Julian Seward.  All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.

2. The origin of this software must not be misrepresented; you must
   not claim that you wrote the original software.  If you use this
   software in a product, an acknowledgment in the product
   documentation would be appreciated but is not required.

3. Altered source versions must be plainly marked as such, and must
   not be misrepresented as being the original software.

4. The name of the author may not be used to endorse or promote
   products derived from this software without specific prior written
   permission.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS
OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE
GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

----------------------------------------------------------------

Notice that the above BSD-style license applies to this one file
(valgrind.h) only.  The entire rest of Valgrind is licensed under
the terms of the GNU General Public License, version 2.  See the
COPYING file in the source distribution for details.

----------------------------------------------------------------
```

### AL. rapidhash's LICENSE

Source: V8's `third_party/rapidhash-v8/LICENSE`.

```
/*
 * rapidhash - Very fast, high quality, platform independant hashing algorithm.
 * Copyright (C) 2024 Nicolas De Carli
 *
 * Based on 'wyhash', by Wang Yi <godspeed_china@yeah.net>
 *
 * BSD 2-Clause License (https://www.opensource.org/licenses/bsd-license.php)
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 *    * Redistributions of source code must retain the above copyright
 *      notice, this list of conditions and the following disclaimer.
 *    * Redistributions in binary form must reproduce the above
 *      copyright notice, this list of conditions and the following disclaimer
 *      in the documentation and/or other materials provided with the
 *      distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * You can contact the author at:
 *   - rapidhash source repository: https://github.com/Nicoshev/rapidhash
 */
```

### AM. BSD-3-Clause and CC BY 4.0: the WHATWG standards

Source: the "Intellectual property rights" statement of every WHATWG standard (here the HTML Standard's, the Fullscreen API Standard's and the Encoding Standard's, read 2026-12-15), and the BSD 3-Clause License as SPDX publishes it (https://spdx.org/licenses/BSD-3-Clause.html, `text/BSD-3-Clause.txt` in spdx/license-list-data) with the WHATWG's copyright line. The CC BY 4.0 license is at https://creativecommons.org/licenses/by/4.0/.

```
Copyright © WHATWG (Apple, Google, Mozilla, Microsoft). This work is licensed under a Creative Commons Attribution 4.0 International License. To the extent portions of it are incorporated into source code, such portions in the source code are licensed under the BSD 3-Clause License instead.
```

```
Copyright © WHATWG (Apple, Google, Mozilla, Microsoft).

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AN. SQLite's blessing

Source: the head of `sqlite3.c` in SQLite 3.54.1's amalgamation (lines 33-40 of the file).

```
** 2001 September 15
**
** The author disclaims copyright to this source code.  In place of
** a legal notice, here is a blessing:
**
**    May you do good and not evil.
**    May you find forgiveness for yourself and forgive others.
**    May you share freely, never taking more than you give.
```

### AO. Python's LICENSE: the PSF License Agreement

Source: V8's `third_party/v8/builtins/LICENSE` at V8 16.0.141.32, CPython's `LICENSE`, which covers `array-sort.tq`.

```
A. HISTORY OF THE SOFTWARE
==========================

Python was created in the early 1990s by Guido van Rossum at Stichting
Mathematisch Centrum (CWI, see http://www.cwi.nl) in the Netherlands
as a successor of a language called ABC.  Guido remains Python's
principal author, although it includes many contributions from others.

In 1995, Guido continued his work on Python at the Corporation for
National Research Initiatives (CNRI, see http://www.cnri.reston.va.us)
in Reston, Virginia where he released several versions of the
software.

In May 2000, Guido and the Python core development team moved to
BeOpen.com to form the BeOpen PythonLabs team.  In October of the same
year, the PythonLabs team moved to Digital Creations, which became
Zope Corporation.  In 2001, the Python Software Foundation (PSF, see
https://www.python.org/psf/) was formed, a non-profit organization
created specifically to own Python-related Intellectual Property.
Zope Corporation was a sponsoring member of the PSF.

All Python releases are Open Source (see http://www.opensource.org for
the Open Source Definition).  Historically, most, but not all, Python
releases have also been GPL-compatible; the table below summarizes
the various releases.

    Release         Derived     Year        Owner       GPL-
                    from                                compatible? (1)

    0.9.0 thru 1.2              1991-1995   CWI         yes
    1.3 thru 1.5.2  1.2         1995-1999   CNRI        yes
    1.6             1.5.2       2000        CNRI        no
    2.0             1.6         2000        BeOpen.com  no
    1.6.1           1.6         2001        CNRI        yes (2)
    2.1             2.0+1.6.1   2001        PSF         no
    2.0.1           2.0+1.6.1   2001        PSF         yes
    2.1.1           2.1+2.0.1   2001        PSF         yes
    2.1.2           2.1.1       2002        PSF         yes
    2.1.3           2.1.2       2002        PSF         yes
    2.2 and above   2.1.1       2001-now    PSF         yes

Footnotes:

(1) GPL-compatible doesn't mean that we're distributing Python under
    the GPL.  All Python licenses, unlike the GPL, let you distribute
    a modified version without making your changes open source.  The
    GPL-compatible licenses make it possible to combine Python with
    other software that is released under the GPL; the others don't.

(2) According to Richard Stallman, 1.6.1 is not GPL-compatible,
    because its license has a choice of law clause.  According to
    CNRI, however, Stallman's lawyer has told CNRI's lawyer that 1.6.1
    is "not incompatible" with the GPL.

Thanks to the many outside volunteers who have worked under Guido's
direction to make these releases possible.


B. TERMS AND CONDITIONS FOR ACCESSING OR OTHERWISE USING PYTHON
===============================================================

PYTHON SOFTWARE FOUNDATION LICENSE VERSION 2
--------------------------------------------

1. This LICENSE AGREEMENT is between the Python Software Foundation
("PSF"), and the Individual or Organization ("Licensee") accessing and
otherwise using this software ("Python") in source or binary form and
its associated documentation.

2. Subject to the terms and conditions of this License Agreement, PSF hereby
grants Licensee a nonexclusive, royalty-free, world-wide license to reproduce,
analyze, test, perform and/or display publicly, prepare derivative works,
distribute, and otherwise use Python alone or in any derivative version,
provided, however, that PSF's License Agreement and PSF's notice of copyright,
i.e., "Copyright (c) 2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010,
2011, 2012, 2013, 2014, 2015, 2016, 2017, 2018 Python Software Foundation; All
Rights Reserved" are retained in Python alone or in any derivative version
prepared by Licensee.

3. In the event Licensee prepares a derivative work that is based on
or incorporates Python or any part thereof, and wants to make
the derivative work available to others as provided herein, then
Licensee hereby agrees to include in any such work a brief summary of
the changes made to Python.

4. PSF is making Python available to Licensee on an "AS IS"
basis.  PSF MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, PSF MAKES NO AND
DISCLAIMS ANY REPRESENTATION OR WARRANTY OF MERCHANTABILITY OR FITNESS
FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF PYTHON WILL NOT
INFRINGE ANY THIRD PARTY RIGHTS.

5. PSF SHALL NOT BE LIABLE TO LICENSEE OR ANY OTHER USERS OF PYTHON
FOR ANY INCIDENTAL, SPECIAL, OR CONSEQUENTIAL DAMAGES OR LOSS AS
A RESULT OF MODIFYING, DISTRIBUTING, OR OTHERWISE USING PYTHON,
OR ANY DERIVATIVE THEREOF, EVEN IF ADVISED OF THE POSSIBILITY THEREOF.

6. This License Agreement will automatically terminate upon a material
breach of its terms and conditions.

7. Nothing in this License Agreement shall be deemed to create any
relationship of agency, partnership, or joint venture between PSF and
Licensee.  This License Agreement does not grant permission to use PSF
trademarks or trade name in a trademark sense to endorse or promote
products or services of Licensee, or any third party.

8. By copying, installing or otherwise using Python, Licensee
agrees to be bound by the terms and conditions of this License
Agreement.


BEOPEN.COM LICENSE AGREEMENT FOR PYTHON 2.0
-------------------------------------------

BEOPEN PYTHON OPEN SOURCE LICENSE AGREEMENT VERSION 1

1. This LICENSE AGREEMENT is between BeOpen.com ("BeOpen"), having an
office at 160 Saratoga Avenue, Santa Clara, CA 95051, and the
Individual or Organization ("Licensee") accessing and otherwise using
this software in source or binary form and its associated
documentation ("the Software").

2. Subject to the terms and conditions of this BeOpen Python License
Agreement, BeOpen hereby grants Licensee a non-exclusive,
royalty-free, world-wide license to reproduce, analyze, test, perform
and/or display publicly, prepare derivative works, distribute, and
otherwise use the Software alone or in any derivative version,
provided, however, that the BeOpen Python License is retained in the
Software, alone or in any derivative version prepared by Licensee.

3. BeOpen is making the Software available to Licensee on an "AS IS"
basis.  BEOPEN MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, BEOPEN MAKES NO AND
DISCLAIMS ANY REPRESENTATION OR WARRANTY OF MERCHANTABILITY OR FITNESS
FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF THE SOFTWARE WILL NOT
INFRINGE ANY THIRD PARTY RIGHTS.

4. BEOPEN SHALL NOT BE LIABLE TO LICENSEE OR ANY OTHER USERS OF THE
SOFTWARE FOR ANY INCIDENTAL, SPECIAL, OR CONSEQUENTIAL DAMAGES OR LOSS
AS A RESULT OF USING, MODIFYING OR DISTRIBUTING THE SOFTWARE, OR ANY
DERIVATIVE THEREOF, EVEN IF ADVISED OF THE POSSIBILITY THEREOF.

5. This License Agreement will automatically terminate upon a material
breach of its terms and conditions.

6. This License Agreement shall be governed by and interpreted in all
respects by the law of the State of California, excluding conflict of
law provisions.  Nothing in this License Agreement shall be deemed to
create any relationship of agency, partnership, or joint venture
between BeOpen and Licensee.  This License Agreement does not grant
permission to use BeOpen trademarks or trade names in a trademark
sense to endorse or promote products or services of Licensee, or any
third party.  As an exception, the "BeOpen Python" logos available at
http://www.pythonlabs.com/logos.html may be used according to the
permissions granted on that web page.

7. By copying, installing or otherwise using the software, Licensee
agrees to be bound by the terms and conditions of this License
Agreement.


CNRI LICENSE AGREEMENT FOR PYTHON 1.6.1
---------------------------------------

1. This LICENSE AGREEMENT is between the Corporation for National
Research Initiatives, having an office at 1895 Preston White Drive,
Reston, VA 20191 ("CNRI"), and the Individual or Organization
("Licensee") accessing and otherwise using Python 1.6.1 software in
source or binary form and its associated documentation.

2. Subject to the terms and conditions of this License Agreement, CNRI
hereby grants Licensee a nonexclusive, royalty-free, world-wide
license to reproduce, analyze, test, perform and/or display publicly,
prepare derivative works, distribute, and otherwise use Python 1.6.1
alone or in any derivative version, provided, however, that CNRI's
License Agreement and CNRI's notice of copyright, i.e., "Copyright (c)
1995-2001 Corporation for National Research Initiatives; All Rights
Reserved" are retained in Python 1.6.1 alone or in any derivative
version prepared by Licensee.  Alternately, in lieu of CNRI's License
Agreement, Licensee may substitute the following text (omitting the
quotes): "Python 1.6.1 is made available subject to the terms and
conditions in CNRI's License Agreement.  This Agreement together with
Python 1.6.1 may be located on the Internet using the following
unique, persistent identifier (known as a handle): 1895.22/1013.  This
Agreement may also be obtained from a proxy server on the Internet
using the following URL: http://hdl.handle.net/1895.22/1013".

3. In the event Licensee prepares a derivative work that is based on
or incorporates Python 1.6.1 or any part thereof, and wants to make
the derivative work available to others as provided herein, then
Licensee hereby agrees to include in any such work a brief summary of
the changes made to Python 1.6.1.

4. CNRI is making Python 1.6.1 available to Licensee on an "AS IS"
basis.  CNRI MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, CNRI MAKES NO AND
DISCLAIMS ANY REPRESENTATION OR WARRANTY OF MERCHANTABILITY OR FITNESS
FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF PYTHON 1.6.1 WILL NOT
INFRINGE ANY THIRD PARTY RIGHTS.

5. CNRI SHALL NOT BE LIABLE TO LICENSEE OR ANY OTHER USERS OF PYTHON
1.6.1 FOR ANY INCIDENTAL, SPECIAL, OR CONSEQUENTIAL DAMAGES OR LOSS AS
A RESULT OF MODIFYING, DISTRIBUTING, OR OTHERWISE USING PYTHON 1.6.1,
OR ANY DERIVATIVE THEREOF, EVEN IF ADVISED OF THE POSSIBILITY THEREOF.

6. This License Agreement will automatically terminate upon a material
breach of its terms and conditions.

7. This License Agreement shall be governed by the federal
intellectual property law of the United States, including without
limitation the federal copyright law, and, to the extent such
U.S. federal law does not apply, by the law of the Commonwealth of
Virginia, excluding Virginia's conflict of law provisions.
Notwithstanding the foregoing, with regard to derivative works based
on Python 1.6.1 that incorporate non-separable material that was
previously distributed under the GNU General Public License (GPL), the
law of the Commonwealth of Virginia shall govern this License
Agreement only as to issues arising under or with respect to
Paragraphs 4, 5, and 7 of this License Agreement.  Nothing in this
License Agreement shall be deemed to create any relationship of
agency, partnership, or joint venture between CNRI and Licensee.  This
License Agreement does not grant permission to use CNRI trademarks or
trade name in a trademark sense to endorse or promote products or
services of Licensee, or any third party.

8. By clicking on the "ACCEPT" button where indicated, or by copying,
installing or otherwise using Python 1.6.1, Licensee agrees to be
bound by the terms and conditions of this License Agreement.

        ACCEPT


CWI LICENSE AGREEMENT FOR PYTHON 0.9.0 THROUGH 1.2
--------------------------------------------------

Copyright (c) 1991 - 1995, Stichting Mathematisch Centrum Amsterdam,
The Netherlands.  All rights reserved.

Permission to use, copy, modify, and distribute this software and its
documentation for any purpose and without fee is hereby granted,
provided that the above copyright notice appear in all copies and that
both that copyright notice and this permission notice appear in
supporting documentation, and that the name of Stichting Mathematisch
Centrum or CWI not be used in advertising or publicity pertaining to
distribution of the software without specific, written prior
permission.

STICHTING MATHEMATISCH CENTRUM DISCLAIMS ALL WARRANTIES WITH REGARD TO
THIS SOFTWARE, INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS, IN NO EVENT SHALL STICHTING MATHEMATISCH CENTRUM BE LIABLE
FOR ANY SPECIAL, INDIRECT OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT
OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```

### AP. LLVM libc's LICENSE.TXT: its legacy University of Illinois/NCSA part

Source: V8's `third_party/llvm-libc/src/LICENSE.TXT` at `97e60a1e7f7180965cc84e22ddde9f1d4ffd640f`. Its first part, the Apache License 2.0 with LLVM Exceptions and the note on third-party software, is text H's first part word for word; this is the rest of the file.

```
==============================================================================
Legacy LLVM License (https://llvm.org/docs/DeveloperPolicy.html#legacy):
==============================================================================
University of Illinois/NCSA
Open Source License

Copyright (c) 2007-2019 University of Illinois at Urbana-Champaign.
All rights reserved.

Developed by:

    LLVM Team

    University of Illinois at Urbana-Champaign

    http://llvm.org

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal with
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

    * Redistributions of source code must retain the above copyright notice,
      this list of conditions and the following disclaimers.

    * Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimers in the
      documentation and/or other materials provided with the distribution.

    * Neither the names of the LLVM Team, University of Illinois at
      Urbana-Champaign, nor the names of its contributors may be used to
      endorse or promote products derived from this Software without specific
      prior written permission.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
CONTRIBUTORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS WITH THE
SOFTWARE.
```

### AQ. libwebp's COPYING

Source: `COPYING` in libwebp at `c24a727bd26d`.

```
Copyright (c) 2010, Google Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AR. libwebp's PATENTS

Source: `PATENTS` in libwebp at `c24a727bd26d`.

```
Additional IP Rights Grant (Patents)
------------------------------------

"These implementations" means the copyrightable works that implement the WebM
codecs distributed by Google as part of the WebM Project.

Google hereby grants to you a perpetual, worldwide, non-exclusive, no-charge,
royalty-free, irrevocable (except as stated in this section) patent license to
make, have made, use, offer to sell, sell, import, transfer, and otherwise
run, modify and propagate the contents of these implementations of WebM, where
such license applies only to those patent claims, both currently owned by
Google and acquired in the future, licensable by Google that are necessarily
infringed by these implementations of WebM. This grant does not include claims
that would be infringed only as a consequence of further modification of these
implementations. If you or your agent or exclusive licensee institute or order
or agree to the institution of patent litigation or any other patent
enforcement activity against any entity (including a cross-claim or
counterclaim in a lawsuit) alleging that any of these implementations of WebM
or any code incorporated within any of these implementations of WebM
constitute direct or contributory patent infringement, or inducement of
patent infringement, then any patent rights granted to you under this License
for these implementations of WebM shall terminate as of the date such
litigation is filed.
```

### AS. dav1d's COPYING

Source: `COPYING` in dav1d 1.5.5.

```
Copyright © 2018-2025, VideoLAN and dav1d authors
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AT. dav1d's PATENTS

Source: `doc/PATENTS` in dav1d 1.5.5.

```
Alliance for Open Media Patent License 1.0

1. License Terms.

1.1. Patent License. Subject to the terms and conditions of this License, each
     Licensor, on behalf of itself and successors in interest and assigns,
     grants Licensee a non-sublicensable, perpetual, worldwide, non-exclusive,
     no-charge, royalty-free, irrevocable (except as expressly stated in this
     License) patent license to its Necessary Claims to make, use, sell, offer
     for sale, import or distribute any Implementation.

1.2. Conditions.

1.2.1. Availability. As a condition to the grant of rights to Licensee to make,
       sell, offer for sale, import or distribute an Implementation under
       Section 1.1, Licensee must make its Necessary Claims available under
       this License, and must reproduce this License with any Implementation
       as follows:

       a. For distribution in source code, by including this License in the
          root directory of the source code with its Implementation.

       b. For distribution in any other form (including binary, object form,
          and/or hardware description code (e.g., HDL, RTL, Gate Level Netlist,
          GDSII, etc.)), by including this License in the documentation, legal
          notices, and/or other written materials provided with the
          Implementation.

1.2.2. Additional Conditions. This license is directly from Licensor to
       Licensee.  Licensee acknowledges as a condition of benefiting from it
       that no rights from Licensor are received from suppliers, distributors,
       or otherwise in connection with this License.

1.3. Defensive Termination. If any Licensee, its Affiliates, or its agents
     initiates patent litigation or files, maintains, or voluntarily
     participates in a lawsuit against another entity or any person asserting
     that any Implementation infringes Necessary Claims, any patent licenses
     granted under this License directly to the Licensee are immediately
     terminated as of the date of the initiation of action unless 1) that suit
     was in response to a corresponding suit regarding an Implementation first
     brought against an initiating entity, or 2) that suit was brought to
     enforce the terms of this License (including intervention in a third-party
     action by a Licensee).

1.4. Disclaimers. The Reference Implementation and Specification are provided
     "AS IS" and without warranty. The entire risk as to implementing or
     otherwise using the Reference Implementation or Specification is assumed
     by the implementer and user. Licensor expressly disclaims any warranties
     (express, implied, or otherwise), including implied warranties of
     merchantability, non-infringement, fitness for a particular purpose, or
     title, related to the material. IN NO EVENT WILL LICENSOR BE LIABLE TO
     ANY OTHER PARTY FOR LOST PROFITS OR ANY FORM OF INDIRECT, SPECIAL,
     INCIDENTAL, OR CONSEQUENTIAL DAMAGES OF ANY CHARACTER FROM ANY CAUSES OF
     ACTION OF ANY KIND WITH RESPECT TO THIS LICENSE, WHETHER BASED ON BREACH
     OF CONTRACT, TORT (INCLUDING NEGLIGENCE), OR OTHERWISE, AND WHETHER OR
     NOT THE OTHER PARTRY HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

2. Definitions.

2.1. Affiliate.  “Affiliate” means an entity that directly or indirectly
     Controls, is Controlled by, or is under common Control of that party.

2.2. Control. “Control” means direct or indirect control of more than 50% of
     the voting power to elect directors of that corporation, or for any other
     entity, the power to direct management of such entity.

2.3. Decoder.  "Decoder" means any decoder that conforms fully with all
     non-optional portions of the Specification.

2.4. Encoder.  "Encoder" means any encoder that produces a bitstream that can
     be decoded by a Decoder only to the extent it produces such a bitstream.

2.5. Final Deliverable.  “Final Deliverable” means the final version of a
     deliverable approved by the Alliance for Open Media as a Final
     Deliverable.

2.6. Implementation.  "Implementation" means any implementation, including the
     Reference Implementation, that is an Encoder and/or a Decoder. An
     Implementation also includes components of an Implementation only to the
     extent they are used as part of an Implementation.

2.7. License. “License” means this license.

2.8. Licensee. “Licensee” means any person or entity who exercises patent
     rights granted under this License.

2.9. Licensor.  "Licensor" means (i) any Licensee that makes, sells, offers
     for sale, imports or distributes any Implementation, or (ii) a person
     or entity that has a licensing obligation to the Implementation as a
     result of its membership and/or participation in the Alliance for Open
     Media working group that developed the Specification.

2.10. Necessary Claims.  "Necessary Claims" means all claims of patents or
      patent applications, (a) that currently or at any time in the future,
      are owned or controlled by the Licensor, and (b) (i) would be an
      Essential Claim as defined by the W3C Policy as of February 5, 2004
      (https://www.w3.org/Consortium/Patent-Policy-20040205/#def-essential)
      as if the Specification was a W3C Recommendation; or (ii) are infringed
      by the Reference Implementation.

2.11. Reference Implementation. “Reference Implementation” means an Encoder
      and/or Decoder released by the Alliance for Open Media as a Final
      Deliverable.

2.12. Specification. “Specification” means the specification designated by
      the Alliance for Open Media as a Final Deliverable for which this
      License was issued.
```

### AU. BSD-2-Clause (Apple Inc.), as it appears in `svg_smil_element.cc`

Source: the head of the file named in the title. The files that point here have the same words, each with its own copyright lines.

```
Copyright (C) 2008 Apple Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AV. BSD-2-Clause (Apple Inc. and its contributors), as it appears in `MemoryPressureMonitor.cpp`

Source: the head of the file named in the title. The files that point here have the same words, each with its own copyright lines.

```
Copyright (C) 2016, 2018, 2020 Igalia S.L.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
THE POSSIBILITY OF SUCH DAMAGE.
```

### AW. BSD-3-Clause (Apple), as it appears in `inspector_dom_agent.cc`

Source: the head of the file named in the title. The files that point here have the same words, each with its own copyright lines.

```
Copyright (C) 2009 Apple Inc. All rights reserved.
Copyright (C) 2011 Google Inc. All rights reserved.
Copyright (C) 2009 Joseph Pecoraro

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

1.  Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.
2.  Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in the
    documentation and/or other materials provided with the distribution.
3.  Neither the name of Apple Computer, Inc. ("Apple") nor the names of
    its contributors may be used to endorse or promote products derived
    from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### AX. woff2's LICENSE

Source: `LICENSE` of https://github.com/google/woff2 at 116d85cea28f27754acda0d0469ff8c0cc92e593.

```
Copyright (c) 2013-2017 by the WOFF2 Authors.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### AY. The W3C Software and Document License

Source: https://www.w3.org/copyright/software-license-2023/, read on December 29, 2026.

```
This work is being provided by the copyright holders under the following license.

License

By obtaining and/or copying this work, you (the licensee) agree that you have read, understood, and will comply with the following terms and conditions.

Permission to copy, modify, and distribute this work, with or without modification, for any purpose and without fee or royalty is hereby granted, provided that you include the following on ALL copies of the work or portions thereof, including modifications:

- The full text of this NOTICE in a location viewable to users of the redistributed or derivative work.
- Any pre-existing intellectual property disclaimers, notices, or terms and conditions. If none exist, the W3C software and document short notice should be included.
- Notice of any changes or modifications, through a copyright statement on the new code or document such as "This software or document includes material copied from or derived from [title and URI of the W3C document]. Copyright © [$year-of-document] World Wide Web Consortium. https://www.w3.org/copyright/software-license-2023/"

Disclaimers

THIS WORK IS PROVIDED "AS IS," AND COPYRIGHT HOLDERS MAKE NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO, WARRANTIES OF MERCHANTABILITY OR FITNESS FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF THE SOFTWARE OR DOCUMENT WILL NOT INFRINGE ANY THIRD PARTY PATENTS, COPYRIGHTS, TRADEMARKS OR OTHER RIGHTS.

COPYRIGHT HOLDERS WILL NOT BE LIABLE FOR ANY DIRECT, INDIRECT, SPECIAL OR CONSEQUENTIAL DAMAGES ARISING OUT OF ANY USE OF THE SOFTWARE OR DOCUMENT.

The name and trademarks of copyright holders may NOT be used in advertising or publicity pertaining to the work without specific, written prior permission. Title to copyright in this work will at all times remain with copyright holders.
```

### AZ. HarfBuzz's notice in its files

Source: the head of `src/hb-ot-shaper-arabic.cc` and of `src/hb-ot-shape-fallback.cc` in HarfBuzz, the two revisions named above, without their copyright lines, which are named there.

```
Permission is hereby granted, without written agreement and without
license or royalty fees, to use, copy, modify, and distribute this
software and its documentation for any purpose, provided that the
above copyright notice and the following two paragraphs appear in
all copies of this software.

IN NO EVENT SHALL THE COPYRIGHT HOLDER BE LIABLE TO ANY PARTY FOR
DIRECT, INDIRECT, SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES
ARISING OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION, EVEN
IF THE COPYRIGHT HOLDER HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH
DAMAGE.

THE COPYRIGHT HOLDER SPECIFICALLY DISCLAIMS ANY WARRANTIES, INCLUDING,
BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS FOR A PARTICULAR PURPOSE.  THE SOFTWARE PROVIDED HEREUNDER IS
ON AN "AS IS" BASIS, AND THE COPYRIGHT HOLDER HAS NO OBLIGATION TO
PROVIDE MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.
```

### BA. HarfBuzz's COPYING

```
HarfBuzz is licensed under the so-called "Old MIT" license.  Details follow.
For parts of HarfBuzz that are licensed under different licenses see individual
files names COPYING in subdirectories where applicable.

Copyright © 2010-2022  Google, Inc.
Copyright © 2015-2020  Ebrahim Byagowi
Copyright © 2019,2020  Facebook, Inc.
Copyright © 2012,2015  Mozilla Foundation
Copyright © 2011  Codethink Limited
Copyright © 2008,2010  Nokia Corporation and/or its subsidiary(-ies)
Copyright © 2009  Keith Stribley
Copyright © 2011  Martin Hosken and SIL International
Copyright © 2007  Chris Wilson
Copyright © 2005,2006,2020,2021,2022,2023  Behdad Esfahbod
Copyright © 2004,2007,2008,2009,2010,2013,2021,2022,2023  Red Hat, Inc.
Copyright © 1998-2005  David Turner and Werner Lemberg
Copyright © 2016  Igalia S.L.
Copyright © 2022  Matthias Clasen
Copyright © 2018,2021  Khaled Hosny
Copyright © 2018,2019,2020  Adobe, Inc
Copyright © 2013-2015  Alexei Podtelezhnikov

For full copyright notices consult the individual files in the package.


Permission is hereby granted, without written agreement and without
license or royalty fees, to use, copy, modify, and distribute this
software and its documentation for any purpose, provided that the
above copyright notice and the following two paragraphs appear in
all copies of this software.

IN NO EVENT SHALL THE COPYRIGHT HOLDER BE LIABLE TO ANY PARTY FOR
DIRECT, INDIRECT, SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES
ARISING OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION, EVEN
IF THE COPYRIGHT HOLDER HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH
DAMAGE.

THE COPYRIGHT HOLDER SPECIFICALLY DISCLAIMS ANY WARRANTIES, INCLUDING,
BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS FOR A PARTICULAR PURPOSE.  THE SOFTWARE PROVIDED HEREUNDER IS
ON AN "AS IS" BASIS, AND THE COPYRIGHT HOLDER HAS NO OBLIGATION TO
PROVIDE MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.
```

### BB. MIT (Microsoft), HarfBuzz's `src/ms-use/COPYING`

```
MIT License

Copyright (c) Microsoft Corporation.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE
```

### BC. MIT (chardetng), chardetng's `LICENSE-MIT`

```
Copyright Mozilla Foundation

Permission is hereby granted, free of charge, to any
person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the
Software without restriction, including without
limitation the rights to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software
is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice
shall be included in all copies or substantial portions
of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF
ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT
SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### BD. SIL Open Font License 1.1: the Liberation Fonts' LICENSE

Source: `LICENSE` in the Liberation Fonts 2.1.5.

```
Digitized data copyright (c) 2010 Google Corporation
	with Reserved Font Arimo, Tinos and Cousine.
Copyright (c) 2012 Red Hat, Inc.
	with Reserved Font Name Liberation.

This Font Software is licensed under the SIL Open Font License,
Version 1.1.

This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL

SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007

PREAMBLE The goals of the Open Font License (OFL) are to stimulate
worldwide development of collaborative font projects, to support the font
creation efforts of academic and linguistic communities, and to provide
a free and open framework in which fonts may be shared and improved in
partnership with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves.
The fonts, including any derivative works, can be bundled, embedded,
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works.  The fonts and derivatives,
however, cannot be released under any other type of license.  The
requirement for fonts to remain under this license does not apply to
any document created using the fonts or their derivatives.

 

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such.
This may include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components
as distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting ? in part or in whole ?
any of the components of the Original Version, by changing formats or
by porting the Font Software to a new environment.

"Author" refers to any designer, engineer, programmer, technical writer
or other person who contributed to the Font Software.


PERMISSION & CONDITIONS

Permission is hereby granted, free of charge, to any person obtaining a
copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,in
   Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
   redistributed and/or sold with any software, provided that each copy
   contains the above copyright notice and this license. These can be
   included either as stand-alone text files, human-readable headers or
   in the appropriate machine-readable metadata fields within text or
   binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
   Name(s) unless explicit written permission is granted by the
   corresponding Copyright Holder. This restriction only applies to the
   primary font name as presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
   Software shall not be used to promote, endorse or advertise any
   Modified Version, except to acknowledge the contribution(s) of the
   Copyright Holder(s) and the Author(s) or with their explicit written
   permission.

5) The Font Software, modified or unmodified, in part or in whole, must
   be distributed entirely under this license, and must not be distributed
   under any other license. The requirement for fonts to remain under
   this license does not apply to any document created using the Font
   Software.


 
TERMINATION
This license becomes null and void if any of the above conditions are not met.

 

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT.  IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM OTHER
DEALINGS IN THE FONT SOFTWARE.
```

### BE. The DejaVu Fonts' LICENSE

Source: `LICENSE` in the DejaVu Fonts 2.37.

```
Fonts are (c) Bitstream (see below). DejaVu changes are in public domain.
Glyphs imported from Arev fonts are (c) Tavmjong Bah (see below)


Bitstream Vera Fonts Copyright
------------------------------

Copyright (c) 2003 by Bitstream, Inc. All Rights Reserved. Bitstream Vera is
a trademark of Bitstream, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of the fonts accompanying this license ("Fonts") and associated
documentation files (the "Font Software"), to reproduce and distribute the
Font Software, including without limitation the rights to use, copy, merge,
publish, distribute, and/or sell copies of the Font Software, and to permit
persons to whom the Font Software is furnished to do so, subject to the
following conditions:

The above copyright and trademark notices and this permission notice shall
be included in all copies of one or more of the Font Software typefaces.

The Font Software may be modified, altered, or added to, and in particular
the designs of glyphs or characters in the Fonts may be modified and
additional glyphs or characters may be added to the Fonts, only if the fonts
are renamed to names not containing either the words "Bitstream" or the word
"Vera".

This License becomes null and void to the extent applicable to Fonts or Font
Software that has been modified and is distributed under the "Bitstream
Vera" names.

The Font Software may be sold as part of a larger software package but no
copy of one or more of the Font Software typefaces may be sold by itself.

THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF COPYRIGHT, PATENT,
TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL BITSTREAM OR THE GNOME
FOUNDATION BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, INCLUDING
ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL DAMAGES,
WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF
THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM OTHER DEALINGS IN THE
FONT SOFTWARE.

Except as contained in this notice, the names of Gnome, the Gnome
Foundation, and Bitstream Inc., shall not be used in advertising or
otherwise to promote the sale, use or other dealings in this Font Software
without prior written authorization from the Gnome Foundation or Bitstream
Inc., respectively. For further information, contact: fonts at gnome dot
org.

Arev Fonts Copyright
------------------------------

Copyright (c) 2006 by Tavmjong Bah. All Rights Reserved.

Permission is hereby granted, free of charge, to any person obtaining
a copy of the fonts accompanying this license ("Fonts") and
associated documentation files (the "Font Software"), to reproduce
and distribute the modifications to the Bitstream Vera Font Software,
including without limitation the rights to use, copy, merge, publish,
distribute, and/or sell copies of the Font Software, and to permit
persons to whom the Font Software is furnished to do so, subject to
the following conditions:

The above copyright and trademark notices and this permission notice
shall be included in all copies of one or more of the Font Software
typefaces.

The Font Software may be modified, altered, or added to, and in
particular the designs of glyphs or characters in the Fonts may be
modified and additional glyphs or characters may be added to the
Fonts, only if the fonts are renamed to names not containing either
the words "Tavmjong Bah" or the word "Arev".

This License becomes null and void to the extent applicable to Fonts
or Font Software that has been modified and is distributed under the 
"Tavmjong Bah Arev" names.

The Font Software may be sold as part of a larger software package but
no copy of one or more of the Font Software typefaces may be sold by
itself.

THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL
TAVMJONG BAH BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.

Except as contained in this notice, the name of Tavmjong Bah shall not
be used in advertising or otherwise to promote the sale, use or other
dealings in this Font Software without prior written authorization
from Tavmjong Bah. For further information, contact: tavmjong @ free
. fr.

TeX Gyre DJV Math
-----------------
Fonts are (c) Bitstream (see below). DejaVu changes are in public domain.

Math extensions done by B. Jackowski, P. Strzelczyk and P. Pianowski
(on behalf of TeX users groups) are in public domain.

Letters imported from Euler Fraktur from AMSfonts are (c) American
Mathematical Society (see below).
Bitstream Vera Fonts Copyright
Copyright (c) 2003 by Bitstream, Inc. All Rights Reserved. Bitstream Vera
is a trademark of Bitstream, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of the fonts accompanying this license (“Fonts”) and associated
documentation
files (the “Font Software”), to reproduce and distribute the Font Software,
including without limitation the rights to use, copy, merge, publish,
distribute,
and/or sell copies of the Font Software, and to permit persons  to whom
the Font Software is furnished to do so, subject to the following
conditions:

The above copyright and trademark notices and this permission notice
shall be
included in all copies of one or more of the Font Software typefaces.

The Font Software may be modified, altered, or added to, and in particular
the designs of glyphs or characters in the Fonts may be modified and
additional
glyphs or characters may be added to the Fonts, only if the fonts are
renamed
to names not containing either the words “Bitstream” or the word “Vera”.

This License becomes null and void to the extent applicable to Fonts or
Font Software
that has been modified and is distributed under the “Bitstream Vera”
names.

The Font Software may be sold as part of a larger software package but
no copy
of one or more of the Font Software typefaces may be sold by itself.

THE FONT SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF COPYRIGHT, PATENT,
TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL BITSTREAM OR THE GNOME
FOUNDATION
BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, INCLUDING ANY GENERAL,
SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL DAMAGES, WHETHER IN AN
ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF THE USE OR
INABILITY TO USE
THE FONT SOFTWARE OR FROM OTHER DEALINGS IN THE FONT SOFTWARE.
Except as contained in this notice, the names of GNOME, the GNOME
Foundation,
and Bitstream Inc., shall not be used in advertising or otherwise to promote
the sale, use or other dealings in this Font Software without prior written
authorization from the GNOME Foundation or Bitstream Inc., respectively.
For further information, contact: fonts at gnome dot org.

AMSFonts (v. 2.2) copyright

The PostScript Type 1 implementation of the AMSFonts produced by and
previously distributed by Blue Sky Research and Y&Y, Inc. are now freely
available for general use. This has been accomplished through the
cooperation
of a consortium of scientific publishers with Blue Sky Research and Y&Y.
Members of this consortium include:

Elsevier Science IBM Corporation Society for Industrial and Applied
Mathematics (SIAM) Springer-Verlag American Mathematical Society (AMS)

In order to assure the authenticity of these fonts, copyright will be
held by
the American Mathematical Society. This is not meant to restrict in any way
the legitimate use of the fonts, such as (but not limited to) electronic
distribution of documents containing these fonts, inclusion of these fonts
into other public domain or commercial font collections or computer
applications, use of the outline data to create derivative fonts and/or
faces, etc. However, the AMS does require that the AMS copyright notice be
removed from any derivative versions of the fonts which have been altered in
any way. In addition, to ensure the fidelity of TeX documents using Computer
Modern fonts, Professor Donald Knuth, creator of the Computer Modern faces,
has requested that any alterations which yield different font metrics be
given a different name.

$Id$
```

### BF. SIL Open Font License 1.1: the STIX fonts' OFL.txt

Source: `OFL.txt` in the STIX fonts 2.13 b171.

```
Copyright 2001-2021 The STIX Fonts Project Authors (https://github.com/stipub/stixfonts), with Reserved Font Name "TM Math". STIX Fonts™ is a trademark of The Institute of Electrical and Electronics Engineers, Inc.

This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL

-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded, 
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
```
