//! HTML Parser with Incremental DOM Conversion
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html
//! HTML Standard §13 "Parsing HTML documents"
//!
//! This module provides HTML parsing with incremental DOM node creation,
//! which is essential for script execution during parsing. When a script
//! element is encountered, DOM nodes that were parsed before it are already
//! available for `document.querySelector()` and similar DOM APIs.
//!
//! ## Why This Exists
//!
//! The standard `parseHTML()` in HTMLParser impl converts the entire TreeNode
//! tree to DOM *after* parsing is complete. This doesn't work for scripting
//! because scripts need access to DOM nodes during parsing.
//!
//! This module solves that by:
//! 1. Creating the Document before parsing begins
//! 2. Using DomTreeAdapter to convert TreeNodes to DOM nodes incrementally
//! 3. Scripts can access DOM nodes as they're created
//!
//! ## Usage
//!
//! ```zig
//! const scripted_parser = @import("html").scripted_parser;
//!
//! const doc = try scripted_parser.parseHTMLWithScripting(
//!     allocator,
//!     ctx,
//!     html_content,
//!     .{ .scripting_enabled = true },
//! );
//! defer interfaces.Document.deinit(doc);
//! ```

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

// Import runtime for DOM types
const runtime = @import("runtime");
const engine = @import("engine");

// Import interfaces for DOM operations (this module is allowed to use interfaces)
const interfaces = @import("interfaces");

// Import DOM internals for document state access (Golden Rule #12 compliant)
const dom = @import("dom");
const document_internals = dom.document_internals;

// Import html_core for parser types
const html_core = @import("html_core");
const Tokenizer = html_core.parser.Tokenizer;
const TreeBuilder = html_core.parser.TreeBuilder;
const TreeNode = html_core.parser.TreeNode;
const QuirksMode = html_core.parser.QuirksMode;
const InputStreamManager = html_core.parser.document_write.InputStreamManager;
const StreamedBody = html_core.navigation.fetch_integration.StreamedBody;

// The adapter that builds the DOM as the tree builder builds its tree, and
// the parser's script end-tag steps.
const parser_scripts = @import("parser_script_execution.zig");
const parser_mutation = @import("parser_dom_mutation.zig");
const speculative_fetch = @import("speculative_fetch.zig");
const script_execution = @import("script_execution.zig");
const DomTreeAdapter = parser_scripts.DomTreeAdapter;
const ParserScriptContext = parser_scripts.ParserScriptContext;

/// Error type for HTML parsing operations
pub const ParseError = error{
    OutOfMemory,
    InvalidStateError,
    TokenizerError,
    TreeBuilderError,
    InvalidInput,
};

/// Options for HTML parsing
pub const ParseOptions = struct {
    /// Enable scripting (affects parser behavior for <noscript>)
    scripting_enabled: bool = false,

    /// Set when callbacks detach this parser before its end. The returned
    /// document may have been replaced or destroyed; its caller must skip
    /// this parser's loading-completion steps and all document access.
    parser_canceled: ?*bool = null,

    /// Optional window to set as defaultView BEFORE parsing starts
    window: ?*runtime.Instance = null,

    /// The document to parse into. Navigation creates it, and makes it the
    /// window's associated Document, before the parser exists (HTML "create
    /// and initialize a Document object" steps 9-10) - so the page's own
    /// scripts, run by this parser, see the document they are in. Null
    /// creates one here.
    document: ?*runtime.Instance = null,

    /// The document's URL, which relative URLs are resolved against until a
    /// base element says otherwise.
    base_url: []const u8 = "",

    /// The input is the document's byte stream - a navigation's response
    /// body - to decode with the encoding HTML's encoding sniffing algorithm
    /// determines, rather than characters already decoded. Null for a parse
    /// of characters (document.open(), DOMParser), whose document keeps its
    /// encoding.
    byte_stream: ?ByteStream = null,

    /// The rest of a navigation's response body, still arriving (HTML 7.5.1
    /// "load an HTML document": the networking tasks fill the parser's input
    /// byte stream as the bytes come). The parser takes it - it is the
    /// body's reader from here, until the body ends or the parser stops -
    /// and the input given with these options is empty. Implies a byte
    /// stream: `byte_stream`'s Content-Type and parent encoding still apply.
    body_stream: ?*StreamedBody = null,

    /// The tree builder's "parser cannot change the mode flag": set by "load
    /// a text document" steps 2-3 ("Set document's parser cannot change the
    /// mode flag to true. Set document's mode to "no-quirks"") before the
    /// parse - and by the media document Crane parses from synthesized markup
    /// ("load a media document" step 2's no-quirks) - so the markup's missing
    /// DOCTYPE leaves the mode alone.
    parser_cannot_change_mode: bool = false,
};

/// What the encoding sniffing algorithm knows about a byte stream besides
/// its bytes (HTML §13.2.3.2).
pub const ByteStream = struct {
    /// The response's Content-Type, as received: its charset parameter is the
    /// encoding the transport layer specifies (step 4).
    content_type: ?[]const u8 = null,
    /// The name of the container document's encoding, when the document is
    /// in a child navigable whose container document is same origin with it
    /// (step 6).
    parent_encoding: ?[]const u8 = null,
};

const PageInput = @import("xml_document_parser.zig").PageInput;
const encoding_sniffing = html_core.parser.encoding_sniffing;
const meta_charset_scan = html_core.parser.meta_charset_scan;
const log = std.log.scoped(.scripted_parser);

/// A document's active parser. Its tokenizer, tree construction state and
/// DOM adapter have stable addresses across a stylesheet wait or a write.
/// Navigation supplies complete input; document.open waits for close's EOF.
///
/// Design: WebKit HTMLDocumentParser::insert / finish / shouldDelayEnd:
/// https://github.com/WebKit/WebKit/blob/main/Source/WebCore/html/parser/HTMLDocumentParser.cpp
pub const DocumentParser = struct {
    allocator: Allocator,
    ctx: runtime.Context,
    document: *runtime.Instance,
    document_generation: u64,
    document_epoch: u64 = 0,
    had_engine: bool,
    input_stream: InputStreamManager,
    tokenizer: Tokenizer,
    tree_builder: TreeBuilder,
    adapter: DomTreeAdapter,
    script_context: ParserScriptContext,
    base_url: []u8,
    /// A navigation body's first bytes, held undecoded until its encoding is
    /// decided: while the BOM and XML-declaration prefix checks are
    /// unresolved (`NetworkInput.prefix_checked`), then while the meta
    /// charset scan runs (`NetworkInput.meta_done`); released once decoded.
    raw_bytes: std.ArrayListUnmanaged(u8) = .empty,
    /// The response body this navigation parser reads as it arrives, or null
    /// for input given whole (`ParseOptions.body_stream`).
    network: ?NetworkInput = null,
    /// An XML document's parse (HTML 14.2), in place of the characters that
    /// the tokenizer reads and the tree builder that builds from them: both
    /// are here and empty. Null for an HTML document's.
    xml: ?*PageInput = null,
    /// Only active native calls root the Document; a suspended parser keeps
    /// no independent root, so an unreachable Document/parser graph collects.
    active_calls: usize = 0,
    /// The outermost active call's hold on the Document (refcount step 5a: a
    /// step that can run script holds what it works on, as WebKit's
    /// protect-across-a-call does), and on its wrapper, once it has one. The
    /// parser's own link to its Document stays raw: the Document owns the
    /// parser (WebKit HTMLConstructionSite `WeakRef<Document> m_document`).
    active_document: dom.node_holds.ReachableHold = .{},
    /// While a call runs (`active_calls` > 0), this parser is linked into its
    /// Document's `parsers_on_stack`, so the Document traces what it holds
    /// even after document.open() replaced it (the wrapper redesign's P6).
    on_stack: bool = false,
    next_on_stack: ?*DocumentParser = null,
    /// A terminal failure (an allocation in node creation):
    /// input is discarded and parsing never resumes.
    trace_failure: ?anyerror = null,
    failed_processor_calls: usize = 0,
    /// Document owns one reference. Initiation and each write/close/resume
    /// hold another across callbacks and insertion-limit restoration.
    references: usize = 1,
    pump_depth: usize = 0,
    detached: bool = false,
    document_destroyed: bool = false,
    eof_processed: bool = false,
    on_finished: *const fn (*runtime.Instance, *DocumentParser) void,
    /// What owns a fragment parser that runs over time (streaming HTML:
    /// html.stream_html's parser), for its `on_finished`; null for a
    /// document's own parser.
    owner: ?*anyopaque = null,
    /// A fragment parser that runs over time hears when something it waits
    /// on after its end is ready (a deferred script: html.stream_html's
    /// "execute the deferred scripts"), its input stream processed again
    /// after it stopped parsing (`afterProcess`). Null for a document's own.
    on_resumed_after_end: ?*const fn (*DocumentParser) void = null,
    /// A fragment parser's owner resumes it once its pending
    /// parsing-blocking script is ready (html.stream_html: "execute the
    /// pending parsing-blocking scripts", then "run a fragment parser").
    /// Null: the input stream's inserted characters are processed again.
    on_blocking_script_ready: ?*const fn (*DocumentParser) void = null,
    /// HTML 13.2.8: this parser's speculative HTML parser - active while the
    /// parser waits for a pending parsing-blocking script, kept between waits
    /// while it is still ahead of the parser (speculative_fetch.Speculation).
    /// Null: none started, or stopped.
    speculation: ?*speculative_fetch.Speculation = null,
    /// A task to run the speculation's next slice is queued (`SpeculationTask`).
    speculation_queued: bool = false,

    pub fn create(
        allocator: Allocator,
        ctx: runtime.Context,
        document: *runtime.Instance,
        scripting_enabled: bool,
        on_finished: *const fn (*runtime.Instance, *DocumentParser) void,
    ) !*DocumentParser {
        return createWithInput(allocator, ctx, document, "", .{ .scripting_enabled = scripting_enabled }, true, on_finished);
    }

    /// Copies all input retained beyond initiation. A byte stream is decoded
    /// whole with the encoding the sniffing algorithm decides: no meta the
    /// tree builder meets later changes it (encoding_sniffing.zig, the
    /// browser deviation).
    pub fn createComplete(allocator: Allocator, ctx: runtime.Context, document: *runtime.Instance, html: []const u8, options: ParseOptions) !*DocumentParser {
        var decoded: ?[]u8 = null;
        defer if (decoded) |input| allocator.free(input);
        if (options.byte_stream) |stream| {
            const result = try meta_charset_scan.sniff(allocator, html, .{
                .transport = if (stream.content_type) |ct| encoding_sniffing.transportEncoding(allocator, ct) else null,
                .parent = if (stream.parent_encoding) |name| encoding_sniffing.lookup(name) else null,
                .guess_from = guessFrom(document),
            });
            try document_internals.setEncoding(document, encoding_sniffing.canonicalName(result.encoding));
            decoded = try encoding_sniffing.decode(allocator, html, result.encoding);
        }
        return createWithInput(allocator, ctx, document, decoded orelse html, options, false, &navigationFinished);
    }

    /// Where `document` is from, for a guess of its encoding.
    fn guessFrom(document: *runtime.Instance) encoding_sniffing.Origin {
        return .of(document_internals.documentURL(document) orelse "");
    }

    /// A navigation parser that reads its input from `options.body_stream`
    /// as the response body arrives (HTML 7.5.1 "load an HTML document").
    /// Takes the body even when it fails. The parser is not script-created:
    /// its insertion point is undefined. Its input is not complete until the
    /// body ends, so the tokenizer suspends at the end of what has arrived
    /// and "the end" waits for the body's end (the implied EOF).
    ///
    /// Design: Blink's DocumentLoader::BodyDataReceived ->
    /// HTMLDocumentParser::AppendBytes and WebKit's DocumentLoader::
    /// dataReceived -> DocumentWriter::addData hand each received chunk to
    /// the document's parser; here the parser itself is the body's reader,
    /// so the body, its decoding state and EOF share the parser's lifetime
    /// (docs/lessons/architecture-complete-input-can-still-suspend-its-parser.md).
    pub fn createStreaming(allocator: Allocator, ctx: runtime.Context, document: *runtime.Instance, options: ParseOptions) !*DocumentParser {
        const body = options.body_stream orelse return error.InvalidInput;
        var body_owned = true;
        errdefer if (body_owned) body.release();
        const pipe = body.reader() orelse return error.InvalidInput;
        const stream = options.byte_stream orelse ByteStream{};
        // The sniffing algorithm's inputs other than the bytes, resolved now:
        // the slices they come from are the caller's.
        const transport = if (stream.content_type) |ct| encoding_sniffing.transportEncoding(allocator, ct) else null;
        const parent = if (stream.parent_encoding) |name| encoding_sniffing.lookup(name) else null;
        const self = try createWithInput(allocator, ctx, document, "", options, false, &navigationFinished);
        errdefer self.release();
        self.input_stream.complete = false;
        self.network = .{ .body = body, .transport = transport, .parent = parent };
        body_owned = false;
        body.handTo(.{ .context = self, .alive = &NetworkInput.holds });
        pipe.consumer = .{ .context = self, .notify = &NetworkInput.notify };
        return self;
    }

    /// The parser of a navigation's XML document, whose characters `source`
    /// is (OWNED by the parser from here, failing or not): HTML 14.2. The XML
    /// parser reads where the tokenizer does for HTML; what the parser waits
    /// for, how it goes on, and how it is stopped, left and freed are one for
    /// both.
    ///
    /// Design: Gecko has one nsParser for both, with a tokenizer that is
    /// expat's (nsExpatDriver), and suspends it at a script (expat's
    /// XML_StopParser). Blink and WebKit have two classes below one
    /// ScriptableDocumentParser, and queue what libxml2 goes on to report
    /// (XMLDocumentParser::PauseParsing).
    pub fn createXml(allocator: Allocator, ctx: runtime.Context, document: *runtime.Instance, source: []u8, options: ParseOptions) !*DocumentParser {
        const self = createWithInput(allocator, ctx, document, "", options, false, &navigationFinished) catch |err| {
            allocator.free(source);
            return err;
        };
        errdefer self.release();
        self.xml = try PageInput.create(self, source, .{ .scripting = options.scripting_enabled });
        return self;
    }

    /// How many scripts of this parser are under way (HTML "script nesting
    /// level"): the XML parser counts its own there.
    pub fn scriptNestingLevel(self: *DocumentParser) *u32 {
        return &self.tree_builder.script_nesting_level;
    }

    /// A script-created parser - it reaches the end of its input only at an
    /// explicit EOF - for `document`, a fragment parser's Document (HTML
    /// "initialize an HTML fragment parser" step 5, for streaming HTML): the
    /// caller sets up the fragment case on its tree builder and tokenizer
    /// (dom_parser.FragmentCase) and associates it with the document.
    pub fn createFragment(
        allocator: Allocator,
        ctx: runtime.Context,
        document: *runtime.Instance,
        scripting_enabled: bool,
        on_finished: *const fn (*runtime.Instance, *DocumentParser) void,
    ) !*DocumentParser {
        return createWithInput(allocator, ctx, document, "", .{ .scripting_enabled = scripting_enabled }, true, on_finished);
    }

    fn navigationFinished(document: *runtime.Instance, self: *DocumentParser) void {
        dom.document_lifecycle.parserFinished(document, self);
    }

    fn createWithInput(allocator: Allocator, ctx: runtime.Context, document: *runtime.Instance, input: []const u8, options: ParseOptions, script_created: bool, on_finished: *const fn (*runtime.Instance, *DocumentParser) void) !*DocumentParser {
        // HTML "load an HTML document" step 1 initializes text/html before
        // creating the parser. A browser singleton may still have no type;
        // supply it before script preparation checks render eligibility.
        // Keep explicit XML/text types when this parser is used as a fallback.
        if (document_internals.getContentType(document)) |content_type| {
            if (content_type.len == 0) try document_internals.setContentType(document, "text/html");
        }
        const self = try allocator.create(DocumentParser);
        errdefer allocator.destroy(self);
        const base_url = try allocator.dupe(u8, options.base_url);
        errdefer allocator.free(base_url);
        self.* = .{
            .allocator = allocator,
            .ctx = ctx,
            .document = document,
            .document_generation = runtime.SlabAllocator.generationOf(document),
            .had_engine = ctx.hasEngine(),
            .input_stream = try InputStreamManager.init(allocator, input),
            .tokenizer = undefined,
            .tree_builder = undefined,
            .adapter = undefined,
            .script_context = undefined,
            .base_url = base_url,
            .on_finished = on_finished,
        };
        errdefer self.input_stream.deinit();
        // HTML 8.4.1 steps 16-17: no implicit EOF, insertion just before
        // the end of an initially empty input stream.
        self.input_stream.complete = !script_created;
        self.input_stream.insertion_point = if (script_created) 0 else null;
        self.tokenizer = Tokenizer.initWithStreamManager(allocator, &self.input_stream);
        errdefer self.tokenizer.deinit();
        self.input_stream.attach(&self.tokenizer);
        self.tree_builder = try TreeBuilder.initWithStreamManager(allocator, &self.tokenizer, &self.input_stream);
        errdefer self.tree_builder.deinit();
        // The tree nodes from the builder's node arena (lane parse2 B2), as the fragment
        // parser's and DOMParser's: they live until the builder's deinit either way - each
        // made with the general allocator and freed at the end cost about 13 M of the 150 M
        // a document.write of 400 posts costs. The builder stays where it is (this parser is
        // allocated), as the arena's allocator needs.
        self.tree_builder.useNodeArena();
        self.tree_builder.scripting_enabled = options.scripting_enabled;
        self.input_stream.script_nesting_level = &self.tree_builder.script_nesting_level;
        self.adapter = DomTreeAdapter.init(allocator, ctx, document);
        errdefer self.adapter.deinit();
        self.adapter.mapDocument(self.tree_builder.document);
        self.tree_builder.setDomAdapterCallbacks(
            @ptrCast(&self.adapter),
            &nodeCreated,
            &parser_scripts.domAdapterOnChildAppended,
            &parser_scripts.domAdapterOnTextContentChanged,
        );
        self.tree_builder.setDomAdapterAttributeCallback(&parser_scripts.domAdapterOnAttributeAdded);
        self.tree_builder.setDomAdapterTreeMutationCallbacks(
            &parser_scripts.domAdapterOnInserted,
            &parser_scripts.domAdapterOnRemoved,
            &parser_scripts.domAdapterOnChildrenMoved,
        );
        self.tree_builder.setDomAdapterModeCallback(&parser_scripts.domAdapterOnModeSet);
        self.tree_builder.setDomAdapterPoppedCallback(&parser_scripts.domAdapterOnElementPopped);
        self.tree_builder.setDomAdapterFinishedCallback(&parser_scripts.domAdapterOnChildrenFinished);
        // The builder's structures hold their DOM nodes counted (refcount
        // step 5a; WebKit HTMLStackItem / HTMLConstructionSite m_form).
        self.tree_builder.setDomAdapterStructureHoldCallbacks(
            &parser_scripts.domAdapterOnStructureHold,
            &parser_scripts.domAdapterOnStructureRelease,
        );
        self.tree_builder.setDomAdapterDeclarativeShadowCallback(&parser_scripts.domAdapterAttachDeclarativeShadow);
        // "Insert a character" appends to the LIVE DOM's previous sibling.
        self.tree_builder.setDomAdapterTextBeforeCallback(&parser_scripts.domAdapterTextBefore);
        // A <template for> finds its markers in, and patches, the live DOM.
        self.tree_builder.setDomAdapterContentPatchingCallbacks(
            &parser_scripts.domAdapterPrepareContentPatching,
            &parser_scripts.domAdapterFinishContentPatching,
        );
        // Simple markup goes into the DOM a stretch at a time.
        self.tree_builder.dom_adapter_runs = .{ .may_start = &parser_scripts.domAdapterMayStartRun, .insert = &parser_scripts.domAdapterOnInsertRun };
        // A script the input ended inside is already started.
        self.tree_builder.dom_adapter_on_unclosed_script = &parser_scripts.domAdapterOnUnclosedScript;
        // The parser's "allow declarative shadow roots" is its document's:
        // navigation's document and document.open (step 16) create it so.
        self.tree_builder.allow_declarative_shadow_roots = document_internals.allowsDeclarativeShadowRoots(document);
        self.adapter.notifies_children_finished = true;
        // (A page that a navigation makes has its address in its realm.)
        if (document_internals.documentURL(document)) |url| self.tree_builder.iframe_srcdoc = matchesAboutSrcdoc(url);
        // "Load a text document" steps 2-3 / "load a media document" step 2.
        self.tree_builder.parser_cannot_change_mode = options.parser_cannot_change_mode;
        self.script_context = ParserScriptContext.init(
            allocator,
            ctx,
            document,
            &self.adapter,
            &self.tree_builder,
            options.scripting_enabled,
        );
        // Every document parser - navigation's, a frame's, a popup's and a
        // script-created one - is Document-owned and survives a wait, so a
        // parser-blocking classic script is fetched asynchronously and the
        // parser waits at its end tag while the event loop spins (HTML "an
        // end tag whose tag name is script": "spin the event loop until ...
        // the script's ready to be parser-executed"). The fetch's task marks
        // the script ready, and that resumes this parser (script_execution
        // markReadyNow -> input_stream.processInserted -> pump).
        self.script_context.can_suspend = true;
        self.script_context.setBaseUrl(self.base_url);
        self.tree_builder.setScriptEndCheckpointCallback(&parser_scripts.parserScriptEndCheckpoint, &self.script_context);
        if (options.scripting_enabled) self.tree_builder.setScriptExecutionCallback(&parser_scripts.parserScriptCallback, &self.script_context);
        self.input_stream.processor = .{
            .context = self,
            .process = &process,
            .retain = &retainProcessor,
            .release = &releaseProcessor,
            .after_process = &afterProcess,
            .abort = &abortProcessor,
            .resume_after_blocking_script = &resumeAfterBlockingScript,
        };
        return self;
    }

    fn nodeCreated(node: *TreeNode, context: ?*anyopaque) void {
        const adapter: *DomTreeAdapter = @ptrCast(@alignCast(context orelse return));
        const self: *DocumentParser = @fieldParentPtr("adapter", adapter);
        if (self.trace_failure != null) return;
        // No wrapper and no engine call per node: the parser's structures are
        // its holds (design 5.1).
        adapter.onNodeCreated(node) catch |err| {
            self.failedNode(node, err);
            return;
        };
        if (dom.inspector_probes.titlesObserved() and node.node_type == .element and node.hasTagName("style")) {
            if (node.dom_node) |opaque_node| {
                const instance: *runtime.Instance = @ptrCast(@alignCast(opaque_node));
                const at = self.tokenizer.input.location();
                dom.inspector_probes.styleElementCreated(instance, at.line -| 1, at.column -| 1);
            }
        }
    }

    fn failedNode(self: *DocumentParser, node: *TreeNode, err: anyerror) void {
        // The callback cannot return an error. Revoke this node's published
        // mapping before later callbacks for the same token can use it. An
        // unwrapped orphan stays with the adapter; a made wrapper is GC-owned.
        if (node.dom_node) |opaque_node| {
            const instance: *runtime.Instance = @ptrCast(@alignCast(opaque_node));
            if (runtime.SlabAllocator.generationOf(instance) == node.dom_generation and engine.hasWrapper(instance))
                self.adapter.removeOrphan(node);
        }
        // Its counted references go with the mapping.
        self.adapter.dropReferences(node);
        node.dom_revoked = true;
        self.trace_failure = err;
        self.input_stream.discardInput();
    }

    /// Protect native parser state across an entire call, including
    /// callbacks, input-limit restoration and final native cleanup. The
    /// outermost call roots the Document; a suspended parser roots nothing.
    pub const ActiveCall = struct {
        parser: *DocumentParser,

        pub fn deinit(self: ActiveCall) void {
            const parser = self.parser;
            invariant.assert(parser.active_calls > 0, @src());
            parser.active_calls -= 1;
            var document: dom.node_holds.ReachableHold = .{};
            if (parser.active_calls == 0) {
                parser.leaveStack();
                document = parser.active_document;
                parser.active_document = .{};
            }
            // release may destroy parser. The extracted hold stays through
            // adapter cleanup; nothing below dereferences parser.
            parser.release();
            document.release();
        }
    };

    /// Fallibly acquire active-call ownership before anything can run script.
    /// Nested calls share the outer root, but each owns a native reference.
    pub fn protect(self: *DocumentParser) !ActiveCall {
        if (self.trace_failure) |err| return err;
        return self.protectForCleanup();
    }

    /// Acquire only cleanup ownership after a parse failure. This does not
    /// clear that failure or permit the input processor to resume parsing.
    pub fn protectForCleanup(self: *DocumentParser) !ActiveCall {
        if (self.active_calls == 0 and !self.isCurrent()) return error.InvalidStateError;
        if (self.active_calls == 0) {
            self.active_document.take(self.document, dom.instance_bridge.getNodeBase(self.document) orelse return error.InvalidStateError);
            self.enterStack();
        }
        self.active_calls += 1;
        self.retain();
        return .{ .parser = self };
    }

    /// The outermost call starts: the Document traces this parser's nodes
    /// until it ends (`parsers_on_stack`), replaced or not. The call holds
    /// the Document.
    fn enterStack(self: *DocumentParser) void {
        invariant.assert(!self.on_stack, @src());
        const internal = document_internals.getInternal(self.document) orelse return;
        self.next_on_stack = internal.parsers_on_stack;
        internal.parsers_on_stack = self;
        self.on_stack = true;
    }

    /// The outermost call ends: off the Document's list - unless the
    /// Document went under the call (a forced realm end), which took the
    /// list with it.
    fn leaveStack(self: *DocumentParser) void {
        if (!self.on_stack) return;
        self.on_stack = false;
        defer self.next_on_stack = null;
        if (runtime.SlabAllocator.generationOf(self.document) != self.document_generation) return;
        const internal = document_internals.getInternal(self.document) orelse return;
        var link = &internal.parsers_on_stack;
        while (link.*) |parser| : (link = &parser.next_on_stack) {
            if (parser != self) continue;
            link.* = self.next_on_stack;
            return;
        }
    }

    pub fn retain(self: *DocumentParser) void {
        self.references += 1;
    }

    pub fn release(self: *DocumentParser) void {
        self.references -= 1;
        if (self.references != 0) return;
        invariant.assert(self.pump_depth == 0, @src());
        invariant.assert(self.active_calls == 0, @src());
        if (self.xml) |page| page.destroy();
        // The structures' counted references end while the adapter that
        // took them is still here.
        self.tree_builder.releaseStructureHolds();
        self.adapter.deinit();
        self.tree_builder.deinit();
        self.input_stream.deinit();
        self.tokenizer.deinit();
        self.stopSpeculation();
        self.releaseNetworkInput();
        if (self.network) |*input| {
            input.releaseScanner();
            if (input.guess) |*guess| guess.text.deinit(self.allocator);
        }
        self.raw_bytes.deinit(self.allocator);
        self.allocator.free(self.base_url);
        self.allocator.destroy(self);
    }

    /// Stop an old parser without freeing a pump a script has reentered.
    /// The document clears its association before dropping its reference.
    pub fn detach(self: *DocumentParser) void {
        if (self.detached) return;
        // Holds stay until release: frames still unwinding through this
        // parser may work on its stack - abort step 4 pops it after a
        // readiness listener replaced the parser (design 5.6; Blink's
        // HTMLConstructionSite::Detach keeps the stack "because
        // HTMLConstructionSite might be on the callstack"). Its Document
        // traces only its active parser: a detached one's nodes are kept by
        // their counted holds, their wrappers by script's own reach.
        self.detached = true;
        self.input_stream.aborted = true;
        self.input_stream.insertion_point = null;
        // HTML "abort a parser" step 4: "Stop the speculative HTML parser for
        // this HTML parser."
        self.stopSpeculation();
        @import("script_parse.zig").Ahead.dropLeft(self.document);
        // HTML "abort a document": any further data received from the
        // network is discarded - the body's transfer stops.
        self.releaseNetworkInput();
    }

    /// The Document is being destroyed: nothing of it is touched from here.
    pub fn detachForDocumentDestruction(self: *DocumentParser) void {
        self.document_destroyed = true;
        // Teardown never runs parser callbacks or script. Destroying the
        // private tree below releases its stack storage without observable
        // finished-parsing-children steps against a retired document.
        self.detached = true;
        self.input_stream.aborted = true;
        self.input_stream.insertion_point = null;
        self.stopSpeculation();
        // Releasing the body only cancels its transfer: native, no script.
        self.releaseNetworkInput();
    }

    /// The node `tree_node` names, as the DOM's tree node, if it is alive.
    fn heldBase(self: *const DocumentParser, tree_node: *TreeNode) ?*dom.NodeBase {
        const instance = self.adapter.getDomNode(tree_node) orelse return null;
        if (instance == self.document) return null;
        return dom.instance_bridge.getNodeBase(instance);
    }

    /// HTML "is on a stack of open elements of an HTML parser whose
    /// associated Document is doc" for this parser (Document asks its
    /// active one; WebKit's HTMLDocumentParser::isOnStackOfOpenElements).
    /// The element the tree builder is inserting counts as on the stack: it
    /// pushes it right after the insertion (HTML "insert a foreign element"
    /// steps 3-4), WebKit pushes before its queued attach runs, and Blink's
    /// insertion steps skip an element whose children are not parsed yet - a
    /// parsed expect link's target unblocks when the parser POPS it.
    /// O(stack depth).
    pub fn isOnStackOfOpenElements(self: *const DocumentParser, element: *runtime.Instance) bool {
        if (self.document_destroyed or !self.adapter.isAlive()) return false;
        if (self.adapter.inserting) |tree_node| {
            if (self.adapter.getDomNode(tree_node) == element) return true;
        }
        for (self.tree_builder.heldNodes().stack) |tree_node| {
            if (self.adapter.getDomNode(tree_node) == element) return true;
        }
        return false;
    }

    /// The nodes this parser's structures hold, named to the collector (the
    /// wrapper redesign's P6, design 4.4 "Holders"; refcount step 9a): the
    /// stack of open elements, the head and form element pointers, the list
    /// of active formatting elements, and a patching template's target and
    /// markers - each node's own wrapper and every wrapper of its trees
    /// (dom.wrapper_tracing.traceHeld). Blink's Document::Trace visits its
    /// parser_, whose HTMLConstructionSite::Trace visits open_elements_,
    /// active_formatting_elements_, head_ and form_ (core/html/parser/
    /// html_construction_site.cc, Chromium 131.0.6778.0), and keeps a
    /// patch's parent_ strongly. Called from the Document's own trace while
    /// the collector marks, in its atomic pause: reads only. The stack is
    /// normally a parent chain, so an entry whose parent is the previous
    /// entry is in a tree already named and is not looked up again: O(stack
    /// depth).
    pub fn traceHeldNodes(self: *const DocumentParser, tracer: *engine.Tracer) void {
        if (self.document_destroyed or !self.adapter.isAlive()) return;
        if (self.xml) |page| page.trace(tracer);
        const held = self.tree_builder.heldNodes();
        var previous: ?*dom.NodeBase = null;
        for (held.stack) |tree_node| {
            const base = self.heldBase(tree_node) orelse continue;
            defer previous = base;
            if (previous != null and base.parent_node == previous) continue;
            dom.wrapper_tracing.traceHeld(base, tracer);
        }
        for ([_]?*TreeNode{ held.head, held.form }) |pointer| {
            const base = self.heldBase(pointer orelse continue) orelse continue;
            dom.wrapper_tracing.traceHeld(base, tracer);
        }
        for (held.formatting) |entry| switch (entry) {
            .marker => {},
            .element => |element| {
                const base = self.heldBase(element.node) orelse continue;
                dom.wrapper_tracing.traceHeld(base, tracer);
            },
        };
        for (held.stack) |tree_node| {
            const patch = tree_node.content_patch orelse continue;
            const nodes = [_]struct { ?*anyopaque, u64 }{
                .{ patch.target, patch.target_generation },
                .{ patch.start, patch.start_generation },
                .{ patch.end, patch.end_generation },
            };
            for (nodes) |node| {
                const instance = parser_mutation.liveNode(node[0], node[1]) orelse continue;
                const base = dom.instance_bridge.getNodeBase(instance) orelse continue;
                dom.wrapper_tracing.traceHeld(base, tracer);
            }
        }
    }

    fn retainProcessor(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        _ = self.protect() catch |err| {
            // Processor's callback cannot fail. Keep its native storage for
            // restoration, but never enter parsing after root acquisition failed.
            self.retain();
            self.failed_processor_calls += 1;
            self.trace_failure = err;
            self.input_stream.discardInput();
            return;
        };
    }

    fn releaseProcessor(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        if (self.failed_processor_calls != 0) {
            self.failed_processor_calls -= 1;
            self.release();
        } else (ActiveCall{ .parser = self }).deinit();
    }

    fn afterProcess(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        if (self.eof_processed) {
            if (self.on_resumed_after_end) |resumed| resumed(self);
            return;
        }
        self.finishIfPossible() catch |err| log.warn("document.close(): the parser stopped: {}", .{err});
    }

    fn resumeAfterBlockingScript(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        if (self.on_blocking_script_ready) |resumed| return resumed(self);
        self.input_stream.processInserted();
    }

    /// HTML "execute the pending parsing-blocking scripts" for this parser,
    /// alone: the parser does not read on (its owner runs it after).
    pub fn executePendingParsingBlockingScripts(self: *DocumentParser) void {
        if (self.trace_failure != null or self.detached or self.eof_processed) return;
        if (!self.isCurrent()) return;
        const call = self.protect() catch return;
        defer call.deinit();
        parser_scripts.resumeAfterBlockingScript(&self.script_context);
    }

    fn abortProcessor(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        if (self.trace_failure != null) return;
        if (self.xml) |page| page.abort();
        self.tree_builder.abort();
    }

    fn process(context: *anyopaque) void {
        const self: *DocumentParser = @ptrCast(@alignCast(context));
        self.pump() catch |err| log.warn("document.write(): the parser stopped: {}", .{err});
    }

    fn pump(self: *DocumentParser) !void {
        if (self.trace_failure) |err| return err;
        if (self.detached or self.eof_processed) return;
        if (!self.isCurrent()) {
            self.detach();
            return;
        }
        const call = try self.protect();
        defer call.deinit();
        self.pump_depth += 1;
        defer self.pump_depth -= 1;
        // "Execute the pending parsing-blocking scripts" step 7: the wait is
        // over - "stop the speculative HTML parser" - before the script runs.
        if (self.pump_depth == 1 and script_execution.pendingParserBlockingScriptReady(self.document)) self.pauseSpeculation();
        parser_scripts.resumeAfterBlockingScript(&self.script_context);
        if (self.detached or !self.isCurrent()) return;
        if (self.xml) |page| return self.readXml(page);
        // A page may arrive whole, and no turn of the event loop comes while its nodes are made.
        dom.refcount_teardown.makeRoomFor(self.ctx, self.input_stream.unread());
        const traced = self.traceBegins();
        try self.tree_builder.parse();
        if (traced) |from| self.traceEnds(&from);
        if (self.trace_failure) |err| return err;
        if (self.pump_depth == 1) self.speculateWhileWaiting();
    }

    /// Where a client's trace has the parser's work from, and when it began; null: nobody records it, as a rule.
    const Traced = struct { line: u32, ns: i64 };

    fn traceBegins(self: *DocumentParser) ?Traced {
        if (dom.trace.on(runtime.BrowserScope.ofInstance(self.document), .parse_html) == null) return null;
        return .{ .line = self.traceLine(), .ns = dom.frame_timing.nowNs(self.document) };
    }

    fn traceEnds(self: *DocumentParser, from: *const Traced) void {
        const recorder = dom.trace.on(runtime.BrowserScope.ofInstance(self.document), .parse_html) orelse return;
        const url = interfaces.Document.get_URL(self.document) catch return;
        defer self.document.ctx.allocator.free(url);
        recorder.span(.{ .parse_html = .{ .frame = dom.trace.frameOf(self.document), .url = url, .start_line = from.line, .end_line = self.traceLine() } }, from.ns, dom.frame_timing.nowNs(self.document));
    }

    /// The line that the parser is at, from 0.
    fn traceLine(self: *DocumentParser) u32 {
        return @intCast(self.tokenizer.input.location().line -| 1);
    }

    /// The XML document's next stretch: to a script that it has to wait for,
    /// or to its end, which is the end of the input.
    fn readXml(self: *DocumentParser, page: *PageInput) void {
        if (self.input_stream.eof_processed) return;
        if (script_execution.pendingParsingBlockingScript(self.document) == null) {
            self.input_stream.eof_processed = page.proceed() catch |err| ended: {
                // Out of memory: the page has what was read, and ends.
                log.warn("an XML document's parser stopped: {}", .{err});
                page.abort();
                break :ended true;
            };
        }
        if (self.isCurrent()) self.tree_builder.waiting_for_parser_blocking_script = script_execution.pendingParsingBlockingScript(self.document) != null;
    }

    /// "Execute the pending parsing-blocking scripts" step 3, "start the
    /// speculative HTML parser for parser", when this parser has stopped to
    /// wait for its document's pending parsing-blocking script: a
    /// speculative parser starts at the parser's next input character "with
    /// the same state as parser", reads to the end of the input there is,
    /// and fetches what it finds (speculative_fetch). One still ahead of the
    /// parser over an unchanged stream goes on instead (Speculation.covers).
    /// Step 2: never for a fragment parser (streaming HTML's - `owner`); "an
    /// element created in an inert Document" fetches nothing, which the
    /// speculation checks; with scripting disabled no script waits.
    fn speculateWhileWaiting(self: *DocumentParser) void {
        if (self.owner != null or !self.tree_builder.scripting_enabled) return;
        if (self.detached or self.eof_processed or !self.isCurrent()) return;
        if (!self.tree_builder.waiting_for_parser_blocking_script or self.tree_builder.script_nesting_level != 0) return;
        if (script_execution.pendingParsingBlockingScript(self.document) == null) return;
        if (script_execution.pendingParserBlockingScriptReady(self.document)) return;
        const stream = &self.input_stream;
        const position = self.tokenizer.nextInputPosition();
        if (self.speculation) |current| {
            if (!current.covers(position, stream.insertions)) self.stopSpeculation();
        }
        if (self.speculation == null) {
            const options: @import("speculative_parser.zig").Options = .{
                .input = stream.buffer.items[@min(position, stream.buffer.items.len)..],
                .complete = stream.complete,
                .scripting = self.tree_builder.scripting_enabled,
                .media = dom.style.hooks.mediaValues(self.document),
                .in_body = (interfaces.Document.get_body(self.document) catch null) != null,
                .base_known = document_internals.getFrozenBaseURL(self.document) != null,
            };
            self.speculation = speculative_fetch.Speculation.create(self.allocator, self.document, options, position, stream.insertions) catch return;
        }
        self.speculation.?.active = true;
        self.queueSpeculationSlice(.give_way);
    }

    /// What a speculation task does when it runs.
    const SpeculationStep = enum {
        /// Queue the slice behind what was queued meanwhile: the event loop's
        /// network step queues a response's task after the tasks of its turn,
        /// so a slice queued in that turn would run ahead of it - and the
        /// pending parsing-blocking script's response, a cache hit's
        /// included, would wait for a slice it does not need.
        give_way,
        /// Read one slice.
        scan,
    };

    /// The speculative parser reads on in slices, a task each, while the
    /// parser waits (speculative_fetch.Speculation.scanSlice), each slice
    /// behind a task that gives way to what the network delivered; with no
    /// event loop, at once.
    fn queueSpeculationSlice(self: *DocumentParser, step: SpeculationStep) void {
        const speculation = self.speculation orelse return;
        if (!speculation.active or self.speculation_queued) return;
        const loop = self.ctx.getOptionalEventLoop() orelse {
            _ = speculation.scanSlice(std.math.maxInt(usize));
            return;
        };
        const task = self.allocator.create(SpeculationTask) catch return;
        task.* = .{ .parser = self, .step = step };
        self.speculation_queued = true;
        self.retain();
        // A task on the networking task source given the document's relevant
        // global, as the parser's own reads are (HTML 7.5.1).
        loop.queueTask(.{
            .callback = &SpeculationTask.run,
            .context = task,
            .drop = &SpeculationTask.drop,
            .document = self.document,
            .document_generation = self.document_generation,
            .source = .internal,
        });
    }

    const SpeculationTask = struct {
        parser: *DocumentParser,
        step: SpeculationStep,

        fn run(context: ?*anyopaque) void {
            const self: *SpeculationTask = @ptrCast(@alignCast(context.?));
            const parser = self.parser;
            const step = self.step;
            parser.allocator.destroy(self);
            defer parser.release();
            parser.speculation_queued = false;
            if (parser.detached or parser.eof_processed or !parser.isCurrent()) return;
            const speculation = parser.speculation orelse return;
            switch (step) {
                .give_way => parser.queueSpeculationSlice(.scan),
                .scan => if (speculation.scanSlice(speculative_fetch.Speculation.slice_bytes)) parser.queueSpeculationSlice(.give_way),
            }
        }

        fn drop(context: ?*anyopaque) void {
            const self: *SpeculationTask = @ptrCast(@alignCast(context.?));
            const parser = self.parser;
            parser.allocator.destroy(self);
            parser.speculation_queued = false;
            parser.release();
        }
    };

    /// The wait is over (step 7): the speculation stops reading. It is kept
    /// while it is ahead of the parser, for the next wait.
    fn pauseSpeculation(self: *DocumentParser) void {
        if (self.speculation) |speculation| speculation.active = false;
    }

    /// "Stop the speculative HTML parser": its input and what it found to
    /// fetch go (the fetches it started run on, for the document's map).
    fn stopSpeculation(self: *DocumentParser) void {
        const speculation = self.speculation orelse return;
        self.speculation = null;
        speculation.destroy();
    }

    /// The step that lets go of what the speculative parser fetched and no element took, once the microtasks that are queued by now have run: an image asks for its
    /// file in one (HTML 4.8.4.3.5, step 8), so the last of a page had not asked when the parser stopped, and its server was asked twice (GitHub #2268).
    const DropAhead = struct {
        allocator: Allocator,
        realm: runtime.Context,
        document: *runtime.Instance,
        generation: u64,

        fn queue(parser: *DocumentParser) void {
            const loop = parser.document.ctx.getOptionalEventLoop() orelse return drop(parser.document);
            const self = parser.allocator.create(DropAhead) catch return drop(parser.document);
            self.* = .{ .allocator = parser.allocator, .realm = parser.document.ctx, .document = parser.document, .generation = parser.document_generation };
            loop.queueMicrotask(.{ .callback = run, .context = self, .drop = dropped, .realm = parser.document.ctx });
        }

        fn run(context: ?*anyopaque) void {
            const self: *DropAhead = @ptrCast(@alignCast(context.?));
            const its = self.*;
            self.allocator.destroy(self);
            // (The realm first: with it the document may be gone, and what says so of the document.)
            if (!its.realm.hasEngine() or runtime.SlabAllocator.generationOf(its.document) != its.generation) return;
            drop(its.document);
        }

        /// It never runs: the document's resources go with the document.
        fn dropped(context: ?*anyopaque) void {
            const self: *DropAhead = @ptrCast(@alignCast(context.?));
            self.allocator.destroy(self);
        }

        fn drop(document: *runtime.Instance) void {
            if (dom.document_resources.of(document)) |resources| resources.dropSpeculative();
        }
    };

    pub fn isCurrent(self: *const DocumentParser) bool {
        if (self.detached or self.document_destroyed or (self.had_engine and !self.ctx.hasEngine())) return false;
        if (runtime.SlabAllocator.generationOf(self.document) != self.document_generation) return false;
        const internal = document_internals.getInternal(self.document) orelse return false;
        // HTML open steps 16-17 may associate a new parser with a retained
        // document after its navigable was destroyed. That lifecycle flag
        // governs activity, not native ownership; destruction already detached
        // the preceding parser. Keep the association/epoch/generation checks.
        return internal.active_parser == self and internal.parser_epoch == self.document_epoch;
    }

    /// Called after the input stream restored a write's stop position. A
    /// nested close only marks EOF; the outermost write finishes the parser.
    pub fn finishIfPossible(self: *DocumentParser) !void {
        if (self.trace_failure) |err| return err;
        if (self.detached or self.eof_processed or !self.input_stream.complete or self.pump_depth != 0) return;
        if (!self.isCurrent()) return;
        const internal = document_internals.getInternal(self.document) orelse return;
        if (internal.scripts.pending_parsing_blocking_script != null) return;
        const call = try self.protect();
        defer call.deinit();
        try self.pump();
        if (self.detached or !self.isCurrent() or !self.input_stream.eof_processed) return;
        self.eof_processed = true;
        // "Stop parsing" step 1: "If the active speculative HTML parser is not
        // null, then stop the speculative HTML parser" - and what it fetched
        // that no element took leaves the document's map (Blink
        // Document::FinishedParsing -> ClearPreloads(kClearSpeculativeMarkupPreloads)).
        if (self.speculation != null) {
            self.stopSpeculation();
            DropAhead.queue(self);
        }
        @import("script_parse.zig").Ahead.dropLeft(self.document);
        // The parse is over: the document's shared attribute blocks have
        // one run less (dom.attribute_block_cache).
        self.adapter.finishedParsing();
        self.on_finished(self.document, self);
    }

    /// The networking task of a body still arriving: what has arrived goes
    /// into the input byte stream, and the parser processes it (HTML 7.5.1
    /// "load an HTML document"). Once the body has ended, the input is
    /// complete: the parser processes the implied EOF, which runs "the end"
    /// once no parsing-blocking script holds it. A parser that stopped (a
    /// document.open, an abort, a destroyed document) lets the body go.
    pub fn readNetworkInput(self: *DocumentParser) void {
        self.retain();
        defer self.release();
        self.readArrived() catch |err| {
            log.warn("navigation body: the parser stopped reading: {}", .{err});
            self.releaseNetworkInput();
            self.input_stream.complete = true;
            self.finishIfPossible() catch {};
        };
    }

    fn readArrived(self: *DocumentParser) !void {
        const input = if (self.network) |*n| n else return;
        const body = input.body orelse return;
        const pipe = body.reader() orelse return;
        if (self.trace_failure != null or self.detached or self.eof_processed or !self.isCurrent()) {
            self.releaseNetworkInput();
            return;
        }
        // Coalesce all chunks currently sitting in the pipe before calling
        // receiveBytes so that a single networking task scans all already-
        // arrived bytes ahead of decoding (zero extra copy for the common
        // single-chunk case). Taking may let a paused transfer deliver more.
        const pipe_alloc = pipe.allocator;
        var batch: std.ArrayListUnmanaged(u8) = .empty;
        defer batch.deinit(self.allocator);
        var first_chunk: ?[]u8 = null;
        defer if (first_chunk) |c| pipe_alloc.free(c);
        while (pipe.hasBytes()) {
            const bytes = try pipe.take();
            input.received += bytes.len;
            if (first_chunk == null and batch.items.len == 0) {
                first_chunk = bytes;
            } else {
                if (first_chunk) |c| {
                    try batch.appendSlice(self.allocator, c);
                    pipe_alloc.free(c);
                    first_chunk = null;
                }
                defer pipe_alloc.free(bytes);
                try batch.appendSlice(self.allocator, bytes);
            }
        }
        const ended = pipe.state != .open;
        const arrived: []const u8 = if (first_chunk) |c| c else batch.items;
        if (ended) {
            // HTML 7.5.1: "When no more bytes are available", the implied
            // EOF. A body that failed part-way ends the same way, with what
            // arrived: Blink's DocumentLoader::BodyLoadingFinished finishes
            // the parser on an error after data (FinishedLoading), and
            // WebKit's DocumentLoader::mainReceivedError ->
            // FrameLoader::receivedMainResourceError commits what was
            // received; both then fire load.
            self.releaseNetworkInput();
        }
        const no_more_text = if (self.network) |*n| n.waits_for_text and n.no_more_text else false;
        if (arrived.len > 0 or ended or no_more_text) try self.receiveBytes(arrived, ended);
        if (ended) {
            self.input_stream.complete = true;
            // The navigation timing entry was made with the body arriving;
            // its sizes are the body's now (fetch decoded any content coding,
            // so both are what arrived, as for a body read whole).
            dom.performance_timeline.navigationBodyEnded(self.ctx, input.received, input.received);
        }
        if (ended) if (self.speculation) |speculation| speculation.complete();
        // A parsing-blocking script holds the parser: the bytes wait in the
        // input stream until the script's ready task resumes it - and the
        // speculative parser reads them.
        if (self.pump_depth != 0) return;
        const internal = document_internals.getInternal(self.document) orelse return;
        if (internal.scripts.pending_parsing_blocking_script != null) {
            self.queueSpeculationSlice(.give_way);
            return;
        }
        if (ended) try self.finishIfPossible() else try self.pump();
    }

    /// The byte stream's next `bytes` (`last`: its end), decoded into the
    /// input stream once the encoding is decided.
    ///
    /// HTML 13.2.3.2: a BOM (step 1), the transport layer's encoding (step 4)
    /// or a UTF-16 XML declaration (the prescan's step 2) decides at once,
    /// confidence certain. Otherwise the bytes are HELD, undecoded, while the
    /// meta charset scan (step 5, parser/meta_charset_scan.zig) reads them -
    /// step 3 lets the user agent wait, and no timer ends the wait - and are
    /// decoded once, whole, when the scan ends: in the encoding of the meta it
    /// found (confidence certain), else in the XML declaration's, the
    /// same-origin parent's (step 6), one guessed from the text (step 8,
    /// `guessed`) or the default (step 9), tentative.
    ///
    /// Golden rule 2, no newer spec merged, browser majority (ruling of main,
    /// 12:27 PM ET 2026-11-28): Firefox and Safari hold the bytes, Chrome
    /// does not.
    /// - WebKit (ef4af54523, Source/WebCore/loader/TextResourceDecoder.cpp):
    ///   `checkForHeadCharset` buffers and `decode` returns an empty string
    ///   until HTMLMetaCharsetParser decides, then decodes the buffer whole.
    /// - Gecko (firefox 0a8b275f07, parser/html/nsHtml5StreamParser.cpp):
    ///   `SniffStreamBytes` sends the tree ops to a speculation, no flush
    ///   timer runs while it speculates (`DoDataAvailable`), and the ops reach
    ///   the document only at encoding commitment
    ///   (`ContinueAfterScriptsOrEncodingCommitment`); a meta that disagrees
    ///   discards the speculation and re-decodes the held bytes
    ///   (`ProcessLookingForMetaCharset`, `SwitchDecoderIfAsciiSoFar`).
    /// - Chrome differs: Blink (chromium e256b00939,
    ///   core/html/parser/text_resource_decoder.cc `TextResourceDecoder::
    ///   Decode`) scans each chunk, then decodes it at once; a later meta
    ///   switches the codec for what follows and re-decodes only the title
    ///   (core/dom/document.cc `Document::SetEncodingData`).
    /// - Probes (tmp/plans/prescan2-evidence/; Chrome 157, Firefox 161, Safari
    ///   27): a first chunk's script ran at 6-19 ms in Chrome and at 1506-1542
    ///   ms - when the rest came, 1.5 s later - in Firefox and Safari (6 s
    ///   after a 6 s gap); a meta in the window decoded the title, a head
    ///   attribute and body text and attributes before it in Firefox and
    ///   Safari, Chrome keeping all but the title in the first encoding; a
    ///   long-poll head (16 script chunks 200 ms apart, the head ending with
    ///   the last at ~3.2 s) held all 16 scripts until the head ended (3541
    ///   ms in Firefox, 3290 ms in Safari; Chrome ran each on arrival), and
    ///   the same chunks after <body> were held until the 1024th byte came
    ///   (s0-s5 together at 1025-1035 ms), then ran as they came - the
    ///   scan's end, not a timer (probe-*-lp.txt). wpt.fyi 67903cd58b,
    ///   html/syntax/speculative-charset/speculative-script.tentative.html:
    ///   Chrome ran the script before the meta under the first encoding.
    /// - whatwg/html#6962 and its open PR #7205 specify the same ("without
    ///   exposing the resulting tree").
    /// So "change the encoding" (13.2.3.4) never has decoded bytes to undo:
    /// its steps 5 and 6 (switch on the fly, or navigate again with
    /// replacement) are unreachable here, and no browser renavigates for a
    /// meta. A meta only the tree builder sees, after the scan, is ignored
    /// (tree_builder.zig, stated).
    ///
    /// Stated deviation (golden rule 2, single shipper): Firefox also
    /// tokenizes the held bytes speculatively and starts their fetches under
    /// the tentative encoding (speculative-script.tentative.html: Firefox 1/1,
    /// Chrome 0/1, Safari 0/1 at 67903cd58b); Crane, as Safari, starts nothing
    /// before the scan ends.
    fn receiveBytes(self: *DocumentParser, bytes: []const u8, last: bool) !void {
        const input = &self.network.?;
        var chars: std.ArrayListUnmanaged(u8) = .empty;
        defer chars.deinit(self.allocator);

        // Undecided: hold the bytes; `ready` is what is decoded now.
        const held = !input.prefix_checked or !input.meta_done or input.waits_for_text;
        input.waits_for_text = false;
        if (held) try self.raw_bytes.appendSlice(self.allocator, bytes);
        var ready: []const u8 = bytes;
        var to_scan: []const u8 = bytes;
        var text_start: usize = 0;

        if (!input.prefix_checked) {
            const prefix = self.raw_bytes.items;
            // Wait for the BOM (<=3 bytes) and an XML declaration (UTF-16
            // `<?x` or `<?xml...>`) to be told apart.
            if (!last and encoding_sniffing.mayStartBom(prefix)) return;
            const bom_len = encoding_sniffing.bomLength(prefix);
            if (bom_len == 0 and input.transport == null and !last and encoding_sniffing.mayStartXmlDeclaration(prefix)) {
                return;
            }

            // HTML 13.2.3.2's initial encoding:
            // Step 1: BOM -> certain (skip XML decl and meta scan).
            // Step 4: transport charset -> certain (skip XML decl and meta scan).
            // Step 5 (UTF-16 XML decl prefix) -> certain (skip meta scan).
            // Otherwise: XML encoding > same-origin non-UTF-16 parent > default
            // windows-1252, all tentative, held while the meta scan runs.
            if (bom_len != 0) {
                const sniffed = encoding_sniffing.sniff(prefix, .{});
                input.encoding = sniffed.encoding;
                input.confidence = .certain;
                input.meta_done = true;
            } else if (input.transport) |transport| {
                input.encoding = transport;
                input.confidence = .certain;
                input.meta_done = true;
            } else if (encoding_sniffing.utf16XmlDeclaration(prefix)) |utf16_enc| {
                input.encoding = utf16_enc;
                input.confidence = .certain;
                input.meta_done = true;
            } else {
                const said = encoding_sniffing.getXmlEncoding(prefix) orelse
                    (if (input.parent) |p| if (!encoding_sniffing.isUtf16(p)) p else null else null);
                input.encoding = said orelse encoding_sniffing.default_encoding;
                input.guess = if (said == null) .{} else null;
                input.confidence = .tentative;
                input.meta_done = false;
            }

            input.prefix_checked = true;
            try document_internals.setEncoding(self.document, encoding_sniffing.canonicalName(input.encoding));
            // Encoding "decode" steps 1-2: a BOM is not part of the text.
            text_start = bom_len;
            to_scan = prefix;
        }

        if (!input.meta_done) {
            const scanner = input.scanner orelse blk: {
                const created = try meta_charset_scan.Scanner.create(self.allocator);
                input.scanner = created;
                break :blk created;
            };
            switch (try scanner.feed(to_scan, last)) {
                .found => |found| {
                    // HTML 13.2.3.4 "change the encoding" before any byte is
                    // decoded (steps 1-3: MetaAttributes already mapped
                    // UTF-16 to UTF-8 and x-user-defined to windows-1252;
                    // the encoding in use is never UTF-16 here).
                    if (found != input.encoding) {
                        input.encoding = found;
                        try document_internals.setEncoding(self.document, encoding_sniffing.canonicalName(found));
                    }
                    input.confidence = .certain;
                    input.guess = null;
                },
                .none => {},
                // Still undecided: the bytes stay held. (At the end of the
                // stream the scan always decides.)
                .need_more => return,
            }
            input.meta_done = true;
            input.releaseScanner();
        }

        // Decided: the held bytes go to the decoder whole, then each chunk
        // as it comes.
        if (held) ready = self.raw_bytes.items[text_start..];
        defer if (!input.waits_for_text) self.raw_bytes.clearAndFree(self.allocator);
        if (input.guess != null and !try self.guessEncoding(ready, last, &chars)) {
            // Too little of the text to guess it by: held for more.
            input.waits_for_text = true;
            if (!held) try self.raw_bytes.appendSlice(self.allocator, bytes);
            dom.idle_periods.requestIdlePeriod(self.ctx, &NetworkInput.noMoreText);
            return;
        }
        // While a guess is open and has no text, all is ASCII: its own
        // characters in every encoding that can be guessed.
        const as_it_is = if (input.guess) |*guess| guess.text.items.len == 0 else false;
        if (!as_it_is) {
            if (input.decoder == null) input.decoder = encoding_sniffing.StreamDecoder.init(input.encoding);
            try input.decoder.?.decodeInto(self.allocator, &chars, ready, last);
        }
        if (last) {
            input.decoder = null;
            input.releaseScanner();
        }
        const arrived = if (as_it_is) ready else chars.items;
        if (arrived.len == 0) return;
        // Appended at the END of the input stream, past any insertion point:
        // the network's characters follow whatever script wrote.
        const stream = &self.input_stream;
        try stream.buffer.appendSlice(stream.allocator, arrived);
        stream.sync();
        // 13.2.8: "Bytes pushed into the HTML parser's input byte stream must
        // also be pushed into the speculative HTML parser's input byte stream."
        if (self.speculation) |speculation| speculation.append(arrived);
    }

    /// HTML 13.2.3.2 step 8, for a page that says its encoding nowhere: look
    /// at `ready`, the bytes that are decoded next (`last`: the stream ends
    /// with them), and take the encoding guessed from the text so far.
    ///
    /// ASCII is the same in every encoding that can be guessed: a page is
    /// parsed as before up to the piece with its first other byte, however
    /// late that is. From there on it is guessed from what is here, before a
    /// script of these bytes runs, and again with every piece that has more
    /// such bytes, until the guess has read all that it reads.
    ///
    /// One letter is no text: of texts in 37 languages a guess from the first
    /// letter alone is in 33 of 100 what the whole text gives, from ten bytes
    /// in 78, from `enough_text` in 99. And the network may cut a page behind
    /// any byte. So with less than that the piece is held (false: `ready` is
    /// not decoded) until more comes, the page ends, or the event loop has
    /// nothing else to do and no byte came, which is its idle period
    /// (`noMoreText`): a page that trickles in, or stops, shows what it has.
    ///
    /// A later guess that is another one is "change the encoding"
    /// (13.2.3.4). Step 5: it is taken, on the fly, where every byte so far
    /// is the same character in both ("(c) 2003" with its sign, the quotes
    /// that windows-125x share). A script that ran in between has seen the
    /// characters that stay, and another `document.characterSet`. Step 6:
    /// otherwise the new encoding is ignored, and the page stays in the first
    /// one to its end. So no text is ever decoded anew, there is no nonsense
    /// in front of right text, and `characterSet` is what all of it was
    /// decoded with. (Step 6 would rather load the page again.
    /// TODO: "whenever possible ... re-parsed from memory".)
    ///
    /// Asked on December 30, 2026, with the text 1.1 KB behind the start of
    /// the page and pieces that come a second apart:
    /// - Chrome 160 guesses once, from the piece that came first, and shows
    ///   it: a page whose first piece is ASCII is windows-1252 to its end, one
    ///   that begins with two letters of Russian is Chinese to its end.
    /// - Firefox 162 shows the piece in windows-1252, and loads the page a
    ///   second time when it has seen more (the server is asked twice).
    /// - Safari 27.3 does not guess.
    /// In Chrome and Firefox a script sees the guessed encoding as
    /// `document.characterSet`, and an external script without a charset is
    /// read in it, where the text came in the same piece. So it is here. A
    /// script that ran before the text came saw windows-1252 (Firefox: runs
    /// again).
    fn guessEncoding(self: *DocumentParser, ready: []const u8, last: bool, chars: *std.ArrayListUnmanaged(u8)) !bool {
        const input = &self.network.?;
        const guess = &input.guess.?;
        const decoded = guess.text.items.len;
        const first = encoding_sniffing.asciiPrefix(ready);
        if (first < ready.len and !last and !input.no_more_text) {
            const of_text = if (decoded == 0) ready.len - first else decoded - guess.first + ready.len;
            if (of_text < enough_text and self.ctx.getOptionalEventLoop() != null) return false;
        }
        input.no_more_text = false;
        if (decoded == 0) {
            if (first == ready.len) return true;
            // (Two bytes of what is before it, which the guess reads too.)
            const start = first -| 2;
            guess.first = first - start;
            try guess.add(self.allocator, ready[start..]);
        } else {
            try guess.add(self.allocator, ready);
            // What ASCII there is more says nothing new; its end may.
            if (first == ready.len and !last) return true;
        }

        const text = guess.text.items;
        const encoding = encoding_sniffing.guess(text, last and !guess.cut, guessFrom(self.document)) orelse encoding_sniffing.default_encoding;
        var done = last or text.len == guess.first + encoding_sniffing.guess_window;
        if (encoding != input.encoding) {
            if (try self.sameSoFar(text[0..decoded], encoding, chars)) |decoder| {
                input.decoder = decoder;
                input.encoding = encoding;
                try document_internals.setEncoding(self.document, encoding_sniffing.canonicalName(encoding));
            } else done = true;
        }
        if (done) {
            guess.text.deinit(self.allocator);
            input.guess = null;
        }
        return true;
    }

    /// From how many bytes of text, the first that is not ASCII and what
    /// follows it, an encoding is guessed without a wait for more.
    const enough_text = 256;

    /// "If all the bytes up to the last byte converted by the current decoder
    /// have the same Unicode interpretations in both the current encoding and
    /// the new encoding": a decoder of `encoding` that has read `bytes`, those
    /// that the current one has, or null. What it makes of them more than
    /// the current one, which may wait for the rest of a character, goes to
    /// `chars`.
    fn sameSoFar(self: *DocumentParser, bytes: []const u8, encoding: encoding_sniffing.Encoding, chars: *std.ArrayListUnmanaged(u8)) !?encoding_sniffing.StreamDecoder {
        var texts: [2]std.ArrayListUnmanaged(u8) = @splat(.empty);
        defer for (&texts) |*text| text.deinit(self.allocator);
        var decoders: [2]encoding_sniffing.StreamDecoder = .{ .init(self.network.?.encoding), .init(encoding) };
        for (&decoders, &texts) |*decoder, *text| try decoder.decodeInto(self.allocator, text, bytes, false);
        if (!std.mem.startsWith(u8, texts[1].items, texts[0].items)) return null;
        try chars.appendSlice(self.allocator, texts[1].items[texts[0].items.len..]);
        return decoders[1];
    }

    /// Stop reading the body: its transfer stops once no reader is left.
    fn releaseNetworkInput(self: *DocumentParser) void {
        const input = if (self.network) |*n| n else return;
        const body = input.body orelse return;
        input.body = null;
        body.release();
    }

    /// HTML 8.4.2 steps 4-6. EOF is explicit and can only be processed once.
    pub fn close(self: *DocumentParser) !void {
        self.input_stream.complete = true;
        try self.finishIfPossible();
    }
};

/// A navigation parser's response body, read as it arrives.
const NetworkInput = struct {
    /// The body and its reader; null once the body has ended or the parser
    /// let it go (`StreamedBody.release`).
    body: ?*StreamedBody,
    /// The transport layer's encoding and a same-origin container
    /// document's (the sniffing algorithm's steps 4 and 6).
    transport: ?encoding_sniffing.Encoding,
    parent: ?encoding_sniffing.Encoding,
    /// A networking task to read the body is queued.
    read_queued: bool = false,
    /// BOM and XML-declaration prefix checks have concluded: `encoding` is
    /// the initial one.
    prefix_checked: bool = false,
    /// The meta charset scan has finished (found a meta, exhausted its window,
    /// or was skipped because BOM / transport / UTF-16 XML decl decided):
    /// the held bytes have been decoded.
    meta_done: bool = false,
    /// The active character encoding and its HTML §13.2.3.2 confidence.
    encoding: encoding_sniffing.Encoding = encoding_sniffing.default_encoding,
    confidence: encoding_sniffing.Confidence = .tentative,
    /// The decoder of the body's bytes once the encoding is decided; null
    /// before and after EOF.
    decoder: ?encoding_sniffing.StreamDecoder = null,
    /// While nothing says the encoding and the text may still change the
    /// guess: what of it has come.
    guess: ?Guess = null,
    /// `raw_bytes` are held because they have too little text for a guess.
    waits_for_text: bool = false,
    /// The event loop was idle since, and no byte had come.
    no_more_text: bool = false,
    /// The incremental meta charset scanner while `!meta_done`.
    scanner: ?*meta_charset_scan.Scanner = null,
    /// The body's bytes received so far.
    received: u64 = 0,

    /// The text that an encoding is guessed from (`guessEncoding`).
    const Guess = struct {
        /// From two bytes before the first one that is not ASCII on, at most
        /// `guess_window` from that one; empty while all is ASCII.
        text: std.ArrayListUnmanaged(u8) = .empty,
        /// Where in `text` the first byte is that is not ASCII.
        first: usize = 0,
        /// There was more than the window: `text` does not end where the page
        /// does.
        cut: bool = false,

        fn add(self: *Guess, allocator: Allocator, bytes: []const u8) !void {
            const room = self.first + encoding_sniffing.guess_window - self.text.items.len;
            if (bytes.len > room) self.cut = true;
            try self.text.appendSlice(allocator, bytes[0..@min(room, bytes.len)]);
        }
    };

    /// An idle period of the event loop starts: what `realm`'s page holds for
    /// a guess of its encoding is read as it is, in a task of its own. (The
    /// steps of an idle period run no script.)
    fn noMoreText(realm: runtime.Context, _: dom.idle_periods.Period) void {
        if (!realm.hasEngine()) return;
        const document = dom.style.objects.associatedDocument(realm) orelse return;
        const internal = document_internals.getInternal(document) orelse return;
        const parser = internal.active_parser orelse return;
        const input = if (parser.network) |*input| input else return;
        if (!input.waits_for_text or input.read_queued) return;
        input.no_more_text = true;
        notify(parser);
    }

    fn releaseScanner(self: *NetworkInput) void {
        const scanner = self.scanner orelse return;
        self.scanner = null;
        scanner.destroy();
    }

    /// Whether the parser still reads the body (its fetch's holder): not
    /// once it stopped, nor once its realm ended - the agent's next sweep
    /// then terminates the fetch.
    fn holds(context: *anyopaque) bool {
        const parser: *DocumentParser = @ptrCast(@alignCast(context));
        if (parser.detached or parser.document_destroyed) return false;
        return !parser.had_engine or parser.ctx.hasEngine();
    }

    /// The pipe has something new - from the network's turn of the loop,
    /// where no script may run: queue the networking task that reads it,
    /// once until it runs.
    fn notify(context: *anyopaque) void {
        const parser: *DocumentParser = @ptrCast(@alignCast(context));
        const self = if (parser.network) |*input| input else return;
        if (self.read_queued) return;
        const loop = parser.ctx.getOptionalEventLoop() orelse return;
        const task = parser.allocator.create(ReadTask) catch return;
        task.* = .{ .parser = parser };
        self.read_queued = true;
        parser.retain();
        // A global task on the networking task source given the document's
        // relevant global (HTML 7.5.1): runnable while its document is
        // fully active.
        loop.queueTask(.{
            .callback = &ReadTask.run,
            .context = task,
            .drop = &ReadTask.drop,
            .document = parser.document,
            .document_generation = parser.document_generation,
            .source = .networking,
        });
    }

    const ReadTask = struct {
        parser: *DocumentParser,

        fn run(context: ?*anyopaque) void {
            const self: *ReadTask = @ptrCast(@alignCast(context.?));
            const parser = self.parser;
            parser.allocator.destroy(self);
            defer parser.release();
            if (parser.network) |*input| input.read_queued = false;
            parser.readNetworkInput();
        }

        fn drop(context: ?*anyopaque) void {
            const self: *ReadTask = @ptrCast(@alignCast(context.?));
            const parser = self.parser;
            parser.allocator.destroy(self);
            if (parser.network) |*input| input.read_queued = false;
            parser.release();
        }
    };
};

/// Parse an HTML document, building its DOM as it goes and running its
/// scripts at their end tags - the complete-input driver for the top-level
/// page (HTMLParser.parseHTMLWithScripting) and a frame (HTMLIFrameElement).
/// Both navigation and script-created documents retain these stages across
/// waits and successive writes. The Document owns eventual completion.
///
/// Spec: https://html.spec.whatwg.org/multipage/parsing.html
///
/// DOM nodes are created as the tree builder creates their tree nodes, so a
/// script sees everything parsed before it. The input is an input stream
/// document.write() inserts into: while the parser runs, the document holds
/// the stream, a script the parser runs has an insertion point, and what it
/// writes is parsed before write() returns (the document write steps, step
/// 11). Returning may mean a stylesheet wait; only actual EOF runs "the end".
/// Whether `url` matches about:srcdoc: "about:srcdoc", with nothing after it
/// but a query or a fragment.
///
/// Spec: https://html.spec.whatwg.org/multipage/urls-and-fetching.html#matches-about:srcdoc
fn matchesAboutSrcdoc(url: []const u8) bool {
    const prefix = "about:srcdoc";
    if (!std.mem.startsWith(u8, url, prefix)) return false;
    if (url.len == prefix.len) return true;
    return url[prefix.len] == '?' or url[prefix.len] == '#';
}

pub fn parseHTMLWithScripting(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    options: ParseOptions,
) ParseError!*runtime.Instance {
    if (options.parser_canceled) |canceled| canceled.* = false;
    // A body still arriving is this call's until its parser takes it.
    var body_stream = options.body_stream;
    defer if (body_stream) |pipe| pipe.release();
    // Step 1: Create DOM Document FIRST (before parsing), unless navigation
    // already did. It must exist before any DOM nodes are created.
    const owns_document = options.document == null;
    const document = options.document orelse (interfaces.Document.initWith(
        allocator,
        ctx,
        .{ .ready_state = ._loading_ },
    ) catch return error.OutOfMemory);
    errdefer if (owns_document) interfaces.Document.deinit(document);

    // Set document type to HTML
    document_internals.setDocumentType(document, .html) catch {};

    // Set defaultView if window was provided (for nested iframes)
    if (options.window) |window| {
        dom.document_browsing_context.setWindow(document, window);
    }

    const parser = (if (body_stream) |_| streaming: {
        // createStreaming takes the body, failing or not.
        body_stream = null;
        break :streaming DocumentParser.createStreaming(allocator, ctx, document, options);
    } else DocumentParser.createComplete(allocator, ctx, document, html, options)) catch return error.OutOfMemory;
    if (!try startParser(document, parser)) {
        if (options.parser_canceled) |canceled| canceled.* = true;
    }
    return document;
}

/// HTML 14.2 with XML scripting support, for a navigation: parse `source`, the
/// document's characters (OWNED by the parser from here, failing or not), into
/// `document`, which the navigation made. It returns with the parse begun: the
/// document has its parser until the end of it, and "the end" runs then.
pub fn parseXMLWithScripting(document: *runtime.Instance, source: []u8, scripting_enabled: bool) ParseError!void {
    const allocator = document.ctx.allocator;
    const parser = DocumentParser.createXml(allocator, document.ctx, document, source, .{ .scripting_enabled = scripting_enabled }) catch return error.OutOfMemory;
    _ = try startParser(document, parser);
}

/// Give `document` its navigation's `parser`, and run it until it ends or has
/// to wait. Whether the document still has it, or it came to its end: not when
/// a script opened, left or ended the document meanwhile.
///
/// The initiating call holds its own reference through callbacks. The
/// association acquires another, so either EOF or a reentrant open can
/// release Document's ownership without freeing this invocation's state.
fn startParser(document: *runtime.Instance, parser: *DocumentParser) ParseError!bool {
    const ctx = parser.ctx;
    const document_generation = parser.document_generation;
    const had_engine = parser.had_engine;
    var initiating_owner = true;
    defer if (initiating_owner) parser.release();
    if (!dom.document_lifecycle.associateParser(document, parser)) return error.InvalidStateError;
    const call: ?DocumentParser.ActiveCall = if (parser.isCurrent())
        parser.protect() catch {
            if ((!had_engine or ctx.hasEngine()) and
                runtime.SlabAllocator.generationOf(document) == document_generation)
                dom.document_lifecycle.discardParser(document, parser);
            return error.OutOfMemory;
        }
    else
        null;
    defer if (call) |held| held.deinit();
    // On failure detach while the active call still roots its graph; the
    // guard then releases final native state before those roots are dropped.
    errdefer if ((!had_engine or ctx.hasEngine()) and
        runtime.SlabAllocator.generationOf(document) == document_generation)
        dom.document_lifecycle.discardParser(document, parser);
    if (call != null) {
        // The guard replaces initiation's native reference and releases it
        // while its wrapper roots still protect final native cleanup.
        parser.release();
        initiating_owner = false;
    }
    // What is there of the document is parsed in this task, and its scripts
    // run in it: a page's, a frame's, a popup's. The task names no document,
    // for the one that a navigation's last task is of when it is queued goes
    // in it (navigation/apply_history_step.zig `JobTask`). From here it is
    // the new one's, and its time is taken as any other task's is (HTML
    // 8.1.7.3 steps 2.4 and 4.4; GitHub #1212). Nothing, inside a task whose
    // time is taken.
    const task = dom.script_timing.beginDocumentTask(document);
    defer dom.script_timing.endDocumentTask(task);
    parser.pump() catch return error.TreeBuilderError;
    parser.finishIfPossible() catch return error.TreeBuilderError;
    // What of the body arrived before the parser existed.
    if (parser.network != null) parser.readNetworkInput();

    // Actual EOF detaches normally; open/abort/destruction detach without
    // EOF. A returned loading document still owns its suspended parser.
    if ((had_engine and !ctx.hasEngine()) or runtime.SlabAllocator.generationOf(document) != document_generation or
        (parser.detached and !parser.eof_processed)) return false;
    const internal = document_internals.getInternal(document) orelse return true;
    return internal.parser_epoch == parser.document_epoch;
}

// =============================================================================
// Tests
// =============================================================================

// NOTE: Full integration tests for parseHTMLWithScripting require V8 runtime initialization
// and are run as part of the WPT runner tests, not as unit tests.
// The following tests only test components that don't require runtime context.

test "scripted_parser - ParseOptions defaults" {
    const options = ParseOptions{};
    try std.testing.expectEqual(false, options.scripting_enabled);
}

test "scripted_parser - ParseOptions with scripting" {
    const options = ParseOptions{ .scripting_enabled = true };
    try std.testing.expectEqual(true, options.scripting_enabled);
}
