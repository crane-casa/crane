//! HTML Parser DOM Integration
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html
//! HTML Standard §13 "Parsing HTML documents"
//!
//! This module provides the bridge between the full HTML tokenizer/tree builder
//! and the DOM layer, converting parsed TreeNodes into proper DOM nodes.
//!
//! The parsing uses:
//! - Full 84-state tokenizer (HTML Standard §13.2.5)
//! - Full 24-mode tree builder (HTML Standard §13.2.6)
//! - Proper DOM node creation for all node types
//!
//! ## Usage
//!
//! ```zig
//! const HTMLParser = @import("html").dom_parser;
//!
//! // Parse HTML string into a Document
//! const doc = try HTMLParser.parseHTML(allocator, ctx, "<html><body>Hello</body></html>");
//!
//! // Parse HTML fragment into a DocumentFragment
//! const frag = try HTMLParser.parseFragment(allocator, ctx, "<div>content</div>", context_element);
//! ```

const std = @import("std");
const log = std.log.scoped(.html_parser);
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const infra = @import("infra");

// Import the interface-free HTML core module
const html_core = @import("html_core");
const Tokenizer = html_core.parser.Tokenizer;
const TreeBuilder = html_core.parser.TreeBuilder;
const TreeNode = html_core.parser.TreeNode;
const DeclarativeShadow = html_core.parser.DeclarativeShadow;
const construction = @import("parser_construction.zig");
const QuirksMode = html_core.parser.QuirksMode;
const ParserNamespace = html_core.parser.Namespace;

// Import DOM internals for document state access (Golden Rule #12 compliant)
const dom = @import("dom");
const document_internals = dom.document_internals;

// Import script execution module from html module
const html_mod = @import("full.zig");
const node_document = @import("dom").node_document;

// Import parser script execution for incremental DOM building
const parser_script_execution = html_mod.parser_script_execution;
const DomTreeAdapter = parser_script_execution.DomTreeAdapter;
const ParserScriptContext = parser_script_execution.ParserScriptContext;

/// Error type for HTML parsing operations
pub const ParseError = error{
    OutOfMemory,
    InvalidStateError,
    TokenizerError,
    TreeBuilderError,
    InvalidInput,
    /// The XML fragment parsing algorithm met a well-formedness error
    /// (HTML §14.4 step 7).
    SyntaxError,
};

/// Options for HTML parsing
pub const ParseOptions = struct {
    /// Enable scripting (affects parser behavior for <noscript>)
    scripting_enabled: bool = false,
    /// Fragment parsing context element tag name (null for document parsing)
    context_element: ?[]const u8 = null,
    /// Fragment parsing context element namespace
    context_namespace: Namespace = .html,
    /// The new document's "allow declarative shadow roots", which its parser
    /// takes (HTML "parse HTML from a string" step 2): true for
    /// parseHTMLUnsafe, false for DOMParser.
    allow_declarative_shadow_roots: bool = false,
    /// The new document's origin: the record of the document whose origin
    /// it takes (parseHTMLUnsafe: this's relevant global object's associated
    /// Document's), or null for an origin of its own. BORROWED: the document
    /// retains it.
    origin: ?*dom.origin_record.OriginRecord = null,
    /// HTML lastModified: the source timestamp, if this parse has one.
    last_modified: ?@import("platform").WallTime = null,
    /// HTML "parse HTML from a string"'s configuration argument (default
    /// null): the parser's sanitizer configuration (step 2), which sanitizes
    /// the markup as it is parsed - Document.parseHTML and, given a
    /// sanitizer, parseHTMLUnsafe. BORROWED for the parse.
    parser_sanitizer: ?html_core.parser.ParserSanitizer = null,
    /// Build through the old tree-then-convert pass instead of the construction site (lane
    /// parse2): kept only for the differential test until the conversion is deleted.
    use_conversion: bool = false,
    /// TreeBuilder.content_runs, for the test that holds the runs to the parse without them.
    content_runs: bool = true,
    /// Set to what the parse took in content runs (test builds).
    run_counts: ?*html_core.parser.ContentRunCounts = null,
};

/// HTML 13.2.4.5 "parser scripting mode": the two the HTML fragment parsing
/// algorithm takes (its step 1 asserts one of them).
pub const ScriptingMode = enum {
    /// "Scripts are enabled, however they are marked as already started,
    /// essentially preventing them from executing." The algorithm's default:
    /// innerHTML, outerHTML, insertAdjacentHTML, setHTMLUnsafe.
    inert,
    /// "Scripts are executed as soon as they are inserted into the document
    /// as part of a the HTML fragment parsing algorithm": the parser leaves a
    /// script's parser document null and its already started false ("in
    /// head", script start tag, steps 3 and 5), so inserting it prepares it
    /// as script-inserted. createContextualFragment(), and setHTMLUnsafe's
    /// runScripts.
    fragment,
};

/// Options for the HTML fragment parsing algorithm.
pub const FragmentOptions = struct {
    /// Its allowDeclarativeShadowRoots argument (default false): true for
    /// setHTMLUnsafe ("set and filter HTML" step 7).
    allow_declarative_shadow_roots: bool = false,
    /// Its configuration argument (default null): the parser's sanitizer
    /// configuration (fragment step 9), for setHTML and for setHTMLUnsafe
    /// given a sanitizer. BORROWED for the parse.
    parser_sanitizer: ?html_core.parser.ParserSanitizer = null,
    /// Its scriptingMode argument (default Inert).
    scripting_mode: ScriptingMode = .inert,
    /// Build the fragment in an inert document - the context document's
    /// template contents owner document, which has no browsing context - with
    /// no custom element registry, instead of in the context's own document.
    /// Nothing the markup names is fetched, no event handler content
    /// attribute is compiled and no custom element is constructed until the
    /// nodes are inserted into a document that has a browsing context: the
    /// insertion adopts them (DOM "insert" step 7.1), their adopting steps
    /// run, and the connected ones upgrade.
    ///
    /// For "set and filter HTML" when a sanitizer filters the result
    /// (setHTML, and setHTMLUnsafe given a sanitizer), so that nothing the
    /// filter removes ever runs. The fragment parsing algorithm's own text
    /// builds in the target's document (step 16's fragment is the root
    /// insertion target), as innerHTML does in every browser; the inert
    /// document is the browsers' for the sanitizing entry points: Blink's
    /// FragmentParser::ParseHTMLFragmentInternal parses into
    /// context->GetDocument().EnsureTemplateDocument() with a null registry
    /// whenever a streaming sanitizer runs (ForceInertTemplate::kForce),
    /// Gecko's nsContentUtils::SetAndFilterHTML into
    /// CreateInertHTMLDocument(doc) ("We MUST NOT cause any requests during
    /// parsing"), and both insert the result with an ordinary append, which
    /// adopts it. WebKit's template contents owner document is the same kind
    /// of document (Document::ensureTemplateDocument).
    inert_document: bool = false,
    /// The caller inserts the fragment at once and then destroys it, before any script
    /// can reach it (parseFragmentForInsertion: innerHTML, outerHTML, insertAdjacentHTML).
    /// A fragment the fast fragment parser builds is then marked as holding unnotified
    /// children (dom.NodeBase.FragmentBits), and the insertion takes its children with the
    /// unlink alone (dom.mutation's forgetUnnotifiedChildren; GitHub #677, [rulings
    /// parse1-14, parse1-15]). Never for a fragment that goes to script: a
    /// MutationObserver or a range there must see its children's removal.
    for_insertion: bool = false,
    /// The fast fragment parser was asked already, and does not take the markup.
    fast_refused: bool = false,
    /// Build through the old tree-then-convert pass instead of the construction site (lane
    /// parse2): kept only for the differential test until the conversion is deleted.
    use_conversion: bool = false,
    /// TreeBuilder.content_runs, for the test that holds the runs to the parse without them.
    content_runs: bool = true,
    /// Set to what the parse took in content runs (test builds).
    run_counts: ?*html_core.parser.ContentRunCounts = null,
};

/// The shortest input whose parse takes its tree nodes from an arena
/// (TreeBuilder.useNodeArena). The arena's first block is one larger
/// allocation: for an empty insertAdjacentHTML it cost about 1.5 k
/// instructions more than the few small node allocations it replaced
/// (19.0 k against 18.2 k at the cost pin, Linux two-point; lane parse1),
/// while a 100-item list's parse saves far more. Below this many bytes a
/// parse makes only a handful of nodes.
const node_arena_min_input = 512;

/// Namespace enumeration matching the parser's namespace
pub const Namespace = enum {
    html,
    mathml,
    svg,

    pub fn toUri(self: Namespace) ?[]const u8 {
        return switch (self) {
            .html => "http://www.w3.org/1999/xhtml",
            .mathml => "http://www.w3.org/1998/Math/MathML",
            .svg => "http://www.w3.org/2000/svg",
        };
    }

    pub fn fromParserNamespace(ns: ParserNamespace) Namespace {
        return switch (ns) {
            .html => .html,
            .mathml => .mathml,
            .svg => .svg,
        };
    }
};

/// Parse an HTML string and return a DOM Document
///
/// This is the main entry point for parsing complete HTML documents.
/// Implements the HTML parsing algorithm from WHATWG HTML Standard §13.2.
///
/// Uses the full tokenizer (84 states) and tree builder (24 insertion modes)
/// to construct a TreeNode tree, then converts it to DOM nodes.
///
/// @param allocator Memory allocator for DOM nodes
/// @param ctx Runtime context for DOM instances
/// @param html The HTML string to parse
/// @param options Parsing options (scripting, etc.)
/// @return A Document instance containing the parsed DOM tree
pub fn parseHTML(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    options: ParseOptions,
) ParseError!*runtime.Instance {
    // Step 1: Create tokenizer with input
    // The tokenizer handles input stream internally
    var tokenizer = Tokenizer.init(allocator, html);
    defer tokenizer.deinit();

    // Step 2: Create tree builder
    var tree_builder = TreeBuilder.init(allocator, &tokenizer) catch return error.OutOfMemory;
    defer tree_builder.deinit();
    // The tree lives as long as the builder: its nodes from one arena - for
    // an input long enough to pay for the arena's first block.
    if (html.len >= node_arena_min_input) tree_builder.useNodeArena();

    // Configure tree builder
    tree_builder.scripting_enabled = options.scripting_enabled;
    tree_builder.allow_declarative_shadow_roots = options.allow_declarative_shadow_roots;
    // "Parse HTML from a string" step 2: the parser's sanitizer
    // configuration is the given configuration.
    tree_builder.parser_sanitizer = options.parser_sanitizer;

    if (!options.use_conversion) return parseHTMLThroughSite(allocator, ctx, &tree_builder, options);

    // Step 4: Parse the document using full algorithm
    tree_builder.parse() catch return error.TreeBuilderError;

    // Step 5: Create DOM Document from parsed tree
    const document = interfaces.Document.initWith(
        allocator,
        ctx,
        .{ .origin = options.origin, .ready_state = ._complete_, .last_modified = options.last_modified },
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(document);

    // Set document type to HTML
    document_internals.setDocumentType(document, .html) catch {};
    // A document parsed without a browsing context has disabled scripting;
    // serialization (notably noscript) consults this document state too.
    document_internals.setScriptingEnabled(document, options.scripting_enabled);
    document_internals.setAllowDeclarativeShadowRoots(document, options.allow_declarative_shadow_roots);

    // The document's mode, as the "initial" insertion mode set it. Nothing
    // runs script during this parse, so it can follow the parse.
    document_internals.setMode(document, parser_script_execution.documentMode(tree_builder.quirks_mode)) catch {};

    // Step 6: Convert TreeNode tree to DOM nodes
    var associations: PendingAssociations = .empty;
    defer associations.deinit(allocator);
    // The document's parse: its elements share attribute blocks through the
    // document's cache, which lives 10 s past this run (dom.
    // attribute_block_cache).
    var attribute_run = dom.element_attributes.ParserRun.begin(document, .document);
    defer attribute_run.end();
    try convertTreeNodeToDom(allocator, ctx, tree_builder.document, document, document, .{ .associations = &associations, .attribute_run = &attribute_run });
    associateParsedControls(associations.items) catch return error.OutOfMemory;

    return document;
}

/// `parseHTML` building its Document through the construction site (lane parse2, GitHub #651
/// B3): the tree builder's DOM nodes made and inserted as it parses, in the Document made
/// first - no tree converted after.
fn parseHTMLThroughSite(allocator: Allocator, ctx: runtime.Context, tree_builder: *TreeBuilder, options: ParseOptions) ParseError!*runtime.Instance {
    _ = allocator;
    const document = interfaces.Document.initWith(
        ctx.allocator,
        ctx,
        .{ .origin = options.origin, .ready_state = ._complete_, .last_modified = options.last_modified },
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(document);
    document_internals.setDocumentType(document, .html) catch {};
    // A document parsed without a browsing context has disabled scripting;
    // serialization (notably noscript) consults this document state too.
    document_internals.setScriptingEnabled(document, options.scripting_enabled);
    document_internals.setAllowDeclarativeShadowRoots(document, options.allow_declarative_shadow_roots);
    // The document's parse: its elements share attribute blocks through the
    // document's cache, which lives 10 s past this run (dom.attribute_block_cache).
    var attribute_run = dom.element_attributes.ParserRun.begin(document, .document);
    defer attribute_run.end();
    var site: construction.Site = .{
        .ctx = ctx,
        .document = document,
        .root = tree_builder.document,
        .root_node = document,
        .builder_document = tree_builder.document,
        .root_registry = .default,
        .fragment_case = false,
        .is_document = true,
        .attribute_run = &attribute_run,
    };
    site.attach(tree_builder);
    defer site.deinit();
    tree_builder.content_runs = options.content_runs;
    // Step 4: Parse the document using full algorithm
    tree_builder.parse() catch return error.TreeBuilderError;
    if (options.run_counts) |counts| counts.* = tree_builder.run_counts;
    site.finish(tree_builder) catch |err| return siteError(err);
    // The document's mode, as the "initial" insertion mode set it (the site set it then).
    document_internals.setMode(document, parser_script_execution.documentMode(tree_builder.quirks_mode)) catch {};
    return document;
}

/// A construction site's failure as the parser's error.
fn siteError(err: anyerror) ParseError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidStateError,
    };
}

/// Type-safe script loader for external script loading.
///
/// This generic provides compile-time type safety for script loader implementations.
/// Use `makeTypedLoader` to create a typed wrapper function that can be used with
/// the legacy ScriptLoader interface while maintaining type safety in implementation.
///
/// ## Example Usage
///
/// ```zig
/// const BrowserContext = struct {
///     allocator: std.mem.Allocator,
///     // ...
/// };
///
/// // Type-safe loader implementation - no anyopaque casts needed!
/// fn loadScript(ctx: *BrowserContext, url: []const u8) ?[]const u8 {
///     if (std.mem.endsWith(u8, url, "special.js")) {
///         return ctx.allocator.dupe(u8, "// special") catch null;
///     }
///     return null;
/// }
///
/// // Create legacy-compatible wrapper
/// const typedLoader = TypedScriptLoader(BrowserContext).makeTypedLoader(loadScript);
///
/// // Use with ScriptLoader interface
/// const loader = ScriptLoader{
///     .context = &my_context,
///     .loadScript = typedLoader,
///     .retain = &retainContext,
///     .release = &releaseContext,
/// };
/// ```
pub fn TypedScriptLoader(comptime Context: type) type {
    return struct {
        /// Create a legacy-compatible wrapper function from a typed callback.
        ///
        /// The returned function pointer can be used with ScriptLoader.loadScript
        /// while the actual implementation receives a properly typed context.
        pub fn makeTypedLoader(
            comptime typedFn: *const fn (*Context, []const u8) ?[]const u8,
        ) *const fn (?*anyopaque, []const u8) ?[]const u8 {
            return struct {
                fn wrapper(ctx: ?*anyopaque, url: []const u8) ?[]const u8 {
                    const typed: *Context = @ptrCast(@alignCast(ctx orelse return null));
                    return typedFn(typed, url);
                }
            }.wrapper;
        }
    };
}

/// Script loader interface for external script loading
/// Used during HTML parsing to load external scripts synchronously
///
/// For type-safe loading, prefer TypedScriptLoader(Context) which provides
/// compile-time type checking. This legacy interface is kept for compatibility
/// and for cases where the context type cannot be known at compile time.
pub const ScriptLoader = html_mod.scripted_parser.ScriptLoader;

/// Options for HTML parsing with scripting support
pub const ScriptingParseOptions = struct {
    /// Set when parser callbacks cancel the parse. The caller must skip
    /// any further access to the returned document, whose realm may be gone.
    parser_canceled: ?*bool = null,
    /// Enable scripting (executes scripts during parsing)
    scripting_enabled: bool = true,
    /// Base URL for resolving relative URLs
    base_url: []const u8 = "",
    /// Script loader for external scripts (null = no external script loading)
    script_loader: ?ScriptLoader = null,
    /// The document to parse into, which navigation made for this load and
    /// already made its window's (HTML "create and initialize a Document
    /// object" steps 9-10) - so the page's scripts, run by this parser, see
    /// the document they are in. A NEW document, every time: a parser never
    /// empties a document to reuse it (a parser of the old one may still be
    /// on the native stack, naming its nodes). Null creates one here.
    document: ?*runtime.Instance = null,
    /// The input is the page's byte stream, decoded with the encoding HTML's
    /// encoding sniffing algorithm determines (see
    /// html.scripted_parser.ByteStream); null when it is characters.
    byte_stream: ?html_mod.scripted_parser.ByteStream = null,
};

/// Parse an HTML document with scripting support: the top-level page's parse.
///
/// The parse itself is html's `scripted_parser` - the one parser every
/// document with scripting uses, with the input stream document.write()
/// inserts into. This adds what is the top-level page's own: the document
/// navigation made for the load (registered in V8 before parsing, so the
/// page's scripts see it), the embedder's script loader for external scripts,
/// and "the end" when the parser has stopped.
///
/// @param allocator Memory allocator for DOM nodes
/// @param ctx Runtime context for DOM instances
/// @param html The HTML string to parse
/// @param options Scripting parse options
/// @return The Document, possibly still loading while its parser waits.
pub fn parseHTMLWithScripting(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    options: ScriptingParseOptions,
) ParseError!*runtime.Instance {
    if (options.parser_canceled) |canceled| canceled.* = false;

    // The parse: html_mod.scripted_parser is the one parser every document
    // with scripting uses - this page's, a frame's, a script-created one's -
    // with its input stream for document.write().
    var parser_canceled = false;
    const document = html_mod.scripted_parser.parseHTMLWithScripting(allocator, ctx, html, .{
        .scripting_enabled = options.scripting_enabled,
        .parser_canceled = &parser_canceled,
        .document = options.document,
        .script_loader = options.script_loader,
        .base_url = options.base_url,
        .byte_stream = options.byte_stream,
    }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidStateError => error.InvalidStateError,
        error.TokenizerError => error.TokenizerError,
        error.TreeBuilderError => error.TreeBuilderError,
        error.InvalidInput => error.InvalidInput,
    };

    if (parser_canceled) {
        if (options.parser_canceled) |canceled| canceled.* = true;
        return document;
    }

    // A stylesheet wait can return before EOF. Document's active parser
    // owns both continuation and eventual "the end"; initiation does not.
    return document;
}

/// Parse an HTML fragment and return a DocumentFragment
///
/// Implements the HTML fragment parsing algorithm from WHATWG HTML Standard §13.4.
/// Used by innerHTML, outerHTML, insertAdjacentHTML, etc.
///
/// @param allocator Memory allocator for DOM nodes
/// @param ctx Runtime context for DOM instances
/// @param html The HTML fragment string to parse
/// @param context_element The context element for fragment parsing (optional)
/// @return A DocumentFragment containing the parsed nodes
pub fn parseFragment(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    target: ?*runtime.Instance,
) ParseError!*runtime.Instance {
    return parseFragmentIn(allocator, ctx, html, target, .inert);
}

/// Whether the fragment parsing algorithm, given `markup` and the element `context`, makes one Text
/// with `markup`'s own characters: they are plain text ("in body" inserts each where the last went),
/// in a context whose fragment case starts "in body" with the tokenizer in the data state, and the
/// fast fragment parser's own rules say so (html_core.parser.fast_fragment).
pub fn isOnlyText(context: *runtime.Instance, markup: []const u8) bool {
    if (!html_core.parser.fast_fragment.isPlainText(markup)) return false;
    const node = dom.instance_bridge.getNodeBase(context) orelse return false;
    return (fastModel(node) orelse return false) == .flow and xmlFragmentContext(context) == null;
}

/// What the children of a fragment parsed for `context` start in, or null for a context the fast
/// fragment parser does not take: any but an HTML element with no prefix, of a tag it knows or of
/// none of HTML's. The second is a custom element nearly always. The parser asks of a context's
/// name which tokenizer state it begins in and which insertion mode (HTML 13.4, steps 10 and 15),
/// and each name with an answer of its own is one of HTML's: another gives the data state and "in
/// body", as a div does.
fn fastModel(context: *const dom.NodeBase) ?html_core.parser.fast_fragment.Model {
    if (context.node_type != dom.NodeBase.ELEMENT_NODE) return null;
    const name = dom.element_data.ofElement(context).name;
    const tag = html_core.parser.tag_name_intern.htmlTagId(name);
    if (tag == html_core.parser.tag_name_intern.unknown_tag and name.namespace == .html and name.prefix == null) return .flow;
    return html_core.parser.fast_fragment.contextModel(tag);
}

/// Where the sink of `parseFragmentForInsertion` puts what the parse made.
pub const Into = enum {
    /// Somewhere: it takes the fragment.
    fragment,
    /// At the end of the context element itself. Where that is in no document and nobody is told of its
    /// new children, they are made there: the fragment, its insertion and the walk over the nodes it
    /// brings would do nothing more.
    context,
};

/// `parseFragment` for a caller that inserts the fragment at once and then destroys it,
/// before any script can reach it - the legacy sinks' parse (innerHTML, outerHTML,
/// insertAdjacentHTML: html_insertion.legacyParse with no options from a default policy):
/// FragmentOptions.for_insertion. Never for a fragment that goes to script
/// (createContextualFragment's). Null for `.context` alone (`Into`): the nodes are in `target`.
pub fn parseFragmentForInsertion(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    target: *runtime.Instance,
    into: Into,
) ParseError!?*runtime.Instance {
    const by_list = try listForInsertion(ctx, html, target, into);
    switch (by_list) {
        .made => |made| return made,
        .in_place => return null,
        .refused, .untried => {},
    }
    // As parseFragmentIn's step 2: an XML document's context takes the XML fragment
    // parsing algorithm.
    if (xmlFragmentContext(target)) |context| {
        return @import("xml_document_parser.zig").parseFragment(context, html) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.SyntaxError => error.SyntaxError,
            else => error.InvalidStateError,
        };
    }
    return parseFragmentWith(allocator, ctx, html, target, .{ .for_insertion = true, .fast_refused = by_list == .refused });
}

/// HTML 8.5 "the fragment parsing algorithm steps" with their optional
/// scriptingMode (default Inert): Fragment for createContextualFragment().
pub fn parseFragmentIn(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    target: ?*runtime.Instance,
    scripting_mode: ScriptingMode,
) ParseError!*runtime.Instance {
    // HTML §8.5 "the fragment parsing algorithm steps" step 2: "If
    // context's node document is an XML document, then set algorithm to the
    // XML fragment parsing algorithm."
    if (target) |value| if (xmlFragmentContext(value)) |context| {
        return @import("xml_document_parser.zig").parseFragment(context, html) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.SyntaxError => error.SyntaxError,
            else => error.InvalidStateError,
        };
    };
    // Step 3: the HTML fragment parsing algorithm, given target, markup,
    // false, and scriptingMode.
    return parseFragmentWith(allocator, ctx, html, target, .{ .scripting_mode = scripting_mode });
}

/// The element a fragment parse into `target` takes as its context - a
/// shadow root's host - when its node document is an XML document; null
/// for an HTML document's.
fn xmlFragmentContext(target: *runtime.Instance) ?*runtime.Instance {
    const context = if (target.stateAs(interfaces.ShadowRoot.State) != null)
        interfaces.ShadowRoot.get_host(target) catch return null
    else
        target;
    const document = (interfaces.Node.get_ownerDocument(context) catch return null) orelse return null;
    return if (document_internals.getDocumentType(document) == .xml) context else null;
}

/// The HTML fragment parsing algorithm with its optional arguments.
pub fn parseFragmentWith(
    allocator: Allocator,
    ctx: runtime.Context,
    html: []const u8,
    target: ?*runtime.Instance,
    options: FragmentOptions,
) ParseError!*runtime.Instance {
    // Fragment steps 2 and 13: a shadow root supplies the registry, while
    // its host supplies tokenizer context and the ancestor form pointer.
    const is_shadow = if (target) |value| value.stateAs(interfaces.ShadowRoot.State) != null else false;
    const is_template = if (target) |value| value.stateAs(interfaces.HTMLTemplateElement.State) != null else false;
    const context_element = if (is_shadow)
        interfaces.ShadowRoot.get_host(target.?) catch return error.InvalidStateError
    else
        target;
    // Fragment parsing step 17 makes the root insertion target a
    // DocumentFragment. For a template context that fragment is its inert
    // content: create-for-token step 6 finds no registry there, even if the
    // template element itself has the document's global registry. An inert
    // build looks no registry up either (Blink passes a null registry with
    // ForceInertTemplate::kForce: "we shouldn't run custom element
    // callbacks. Those will be run whenever the result template will be
    // inserted into the final document").
    const registry: dom.custom_elements.RegistrySelection = if (is_template or options.inert_document)
        .{ .explicit = null }
    else if (target) |value|
        .{ .explicit = if (is_shadow)
            interfaces.ShadowRoot.get_customElementRegistry(value) catch return error.InvalidStateError
        else
            interfaces.Element.get_customElementRegistry(value) catch return error.InvalidStateError }
    else
        .default;
    // The fragment's elements share attribute blocks through the cache of
    // the context element's node document (dom.attribute_block_cache: Blink's
    // Element::ParserSetAttributes reads GetDocument().GetElementDataCache()
    // for a fragment parser's elements too) - a template's contents and an
    // inert build's nodes, made in that document's template contents owner
    // document, included.
    const context_document: ?*runtime.Instance = if (context_element) |elem| interfaces.Node.get_ownerDocument(elem) catch null else null;
    var attribute_run = dom.element_attributes.ParserRun.begin(context_document, .fragment);
    defer attribute_run.end();
    var conversion = Conversion{ .fragment = true, .registry = registry, .scripting_mode = options.scripting_mode, .attribute_run = &attribute_run };
    // Simple markup takes the fast fragment parser (html_core.parser.fast_fragment, [ruling
    // parse1-2] R1): validated whole first, then built here, node by node, exactly as the
    // conversion below builds the full parser's tree - or rejected, and parsed below.
    if (!is_shadow and !is_template and !options.inert_document and !options.fast_refused and options.parser_sanitizer == null) {
        if (context_element) |context| if (context_document) |document| {
            if (try fastFragment(allocator, ctx, html, context, document, conversion, options.for_insertion)) |fragment| return fragment;
        };
    }
    // Step 1: Create tokenizer with input
    var tokenizer = Tokenizer.init(allocator, html);
    defer tokenizer.deinit();

    // Step 2: Create tree builder for fragment parsing
    var tree_builder = TreeBuilder.init(allocator, &tokenizer) catch return error.OutOfMemory;
    defer tree_builder.deinit();
    // The tree lives as long as the builder: its nodes from one arena - for
    // an input long enough to pay for the arena's first block.
    if (html.len >= node_arena_min_input) tree_builder.useNodeArena();
    // Step 8: "Create a new HTML parser whose allow declarative shadow roots
    // is allowDeclarativeShadowRoots".
    tree_builder.allow_declarative_shadow_roots = options.allow_declarative_shadow_roots;

    // HTML "initialize an HTML fragment parser" steps 3-4, 10-11 and 13-19.
    var fragment_case = try FragmentCase.setUp(allocator, &tree_builder, &tokenizer, context_element, context_document);
    defer fragment_case.deinit(&tree_builder);
    // Step 10's Disabled mode, for the scripts: the parser sets their
    // parser document ("in head", script start tag, step 3), so DOM
    // insertion never prepares them - none runs, as with Inert's already
    // started.
    if (context_document != null and !tree_builder.scripting_enabled) conversion.scripting_mode = .inert;

    // Step 9: the parser's sanitizer configuration.
    tree_builder.parser_sanitizer = options.parser_sanitizer;

    if (!options.use_conversion) if (context_document) |document| {
        // The fragment's node document - and the one its nodes are made in when nothing
        // else gives one: the context's, or for a template context and an inert build that
        // document's template contents owner document (see below).
        const owner = if (options.inert_document or is_template)
            dom.template_contents.ownerDocument(document) catch return error.InvalidStateError
        else
            document;
        const fragment = interfaces.DocumentFragment.init(allocator, ctx) catch return error.OutOfMemory;
        errdefer dom.node_creation.destroyUninserted(fragment);
        node_document.set(fragment, owner) catch return error.InvalidStateError;
        var site: construction.Site = .{
            .ctx = ctx,
            .document = owner,
            .root = fragment_case.root,
            .root_node = fragment,
            .builder_document = tree_builder.document,
            .root_registry = registry,
            .fragment_case = true,
            .fragment_scripts = conversion.scripting_mode == .fragment,
            .is_document = false,
            .attribute_run = &attribute_run,
        };
        site.attach(&tree_builder);
        defer site.deinit();
        tree_builder.content_runs = options.content_runs;
        // Steps 22-23: Parse the fragment using the full algorithm, its DOM built as it goes.
        tree_builder.parse() catch return error.TreeBuilderError;
        if (options.run_counts) |counts| counts.* = tree_builder.run_counts;
        site.finish(&tree_builder) catch |err| return siteError(err);
        return fragment;
    };

    // Steps 22–23: Parse the fragment using the full algorithm.
    tree_builder.parse() catch return error.TreeBuilderError;

    // Step 6: Create DocumentFragment
    const fragment = interfaces.DocumentFragment.init(
        allocator,
        ctx,
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(fragment);

    // Get owner document for node creation
    var owner_doc: ?*runtime.Instance = context_document;
    // The inert build's document: the context document's template contents
    // owner document (HTML 4.12.3 "appropriate template contents owner
    // document"), which has no browsing context. The fragment is its node
    // too, so inserting it adopts every node into the target's document.
    //
    // A template context builds there too: its fragment is the template's
    // contents' (innerHTML "replace all"s into them, which would adopt every
    // node into that document anyway). Built in the template's own document
    // first, an img would schedule a load and an onclick attribute compile a
    // handler before that adoption - Crane compiles at set time - where the
    // spec's tree, adopted, has neither. Blink's FragmentParser
    // (IsA<HTMLTemplateElement>(*context_element) ->
    // GetDocument().EnsureTemplateDocument()) and WebKit's
    // createFragmentForMarkup (contextElement.hasTagName(templateTag) ->
    // ensureTemplateDocument()) build there directly, and Gecko parses into
    // the template's content fragment.
    if (options.inert_document or is_template) if (owner_doc) |doc| {
        owner_doc = dom.template_contents.ownerDocument(doc) catch return error.InvalidStateError;
    };

    if (owner_doc) |doc| node_document.set(fragment, doc) catch return error.InvalidStateError;

    // Step 16 (per HTML Standard §13.4): Return the children of root
    // The root element is the html element we created earlier
    const parsed_root = tree_builder.document;

    // Find the root html element - it should be the first child of document
    const root_element = parsed_root.first_child orelse return fragment;

    // Convert children of the root (html) element to fragment
    // Per spec, we return children of root, not the root itself
    var tree_child = root_element.first_child;
    while (tree_child) |tc| {
        const dom_node = try createDomNodeFromTreeNode(allocator, ctx, tc, owner_doc, conversion);
        // Use interface instead of impl (per Golden Rule #13)
        _ = interfaces.Node.call_appendChild(fragment, dom_node) catch return error.InvalidStateError;

        // Recursively convert children
        try convertChildrenToDom(allocator, ctx, tc, dom_node, owner_doc, childConversion(tc, conversion));
        finishScript(allocator, tc, dom_node, conversion);

        tree_child = tc.next_sibling;
    }

    return fragment;
}

/// What building a fragment from the fast fragment parser's list needs beside the list: the lists'
/// first room and the births' state, which its caller declares.
const ListRoom = struct {
    scratch: [html_core.parser.fast_fragment.scratch_bytes]u8 align(16),
    births: construction.Births,
};

/// The HTML fragment parsing algorithm by the fast fragment parser: null when its context or
/// its markup is not one the fast parser takes. The nodes are what parseFragmentWith's conversion
/// makes of the full parser's tree, made and linked as a list (html.parser_construction.Births) or,
/// where something is told of each node, one by one, a parent before its children: appended without
/// insert step 7.7, which runs when the fragment reaches its target (dom.mutation.appendParserBuilt).
///
/// `for_insertion` (FragmentOptions.for_insertion): the caller inserts the fragment at once, and
/// that insertion is the only step anything sees. The fragment is marked as holding unnotified
/// children.
fn fastFragment(allocator: Allocator, ctx: runtime.Context, html: []const u8, context: *runtime.Instance, document: *runtime.Instance, conversion: Conversion, for_insertion: bool) ParseError!?*runtime.Instance {
    // The room without ReleaseSafe's 0xaa fill, which costs a small parse more than its nodes'
    // text (the user's approval of 2026-11-06 for a buffer's declaration on a hot path):
    // `fastFragmentIn`, which uses it, keeps every check.
    @setRuntimeSafety(false);
    var room: ListRoom = undefined;
    return fastFragmentIn(&room, allocator, ctx, html, context, document, conversion, for_insertion);
}

fn fastFragmentIn(room: *ListRoom, allocator: Allocator, ctx: runtime.Context, html: []const u8, context: *runtime.Instance, document: *runtime.Instance, conversion: Conversion, for_insertion: bool) ParseError!?*runtime.Instance {
    const model = fastModel(dom.instance_bridge.getNodeBase(context) orelse return null) orelse return null;
    // No markup: the fragment the fast parser's empty list builds, with nothing to validate
    // (in a context the fast path takes, the full parser makes no node from it either).
    if (html.len == 0) return try emptyFragment(allocator, ctx, document);
    var parser = html_core.parser.fast_fragment.Parser.initWith(allocator, &room.scratch);
    defer parser.deinit();
    if (!(parser.parseIn(html, model) catch return error.OutOfMemory)) return null;
    const fragment = made: {
        if (room.births.begin(document, conversion.registry)) {
            if (try listFragment(allocator, ctx, &room.births, &parser, document, conversion.attribute_run)) |made| break :made made;
        }
        break :made try createEach(allocator, ctx, &parser, document, conversion.registry, conversion.attribute_run);
    };
    if (for_insertion) try holdUnnotified(fragment);
    return fragment;
}

/// `fragment`, which holds the fast parser's nodes, goes to a sink that inserts it at once
/// (FragmentOptions.for_insertion): its children's removal from it is not told.
fn holdUnnotified(fragment: *runtime.Instance) ParseError!void {
    const root = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    // An empty fragment has no child to take: its insertion returns at insert step 3.
    if (root.firstChild() != null) root.fragmentBits().holds_unnotified_children = true;
}

/// The fast fragment parser's part of a legacy sink's parse (parseFragmentForInsertion), all it asks of
/// the context element and its document read from their own bases, once.
const ForInsertion = union(enum) {
    /// The fragment's one child, or the fragment.
    made: *runtime.Instance,
    /// The nodes are at the end of the context element (`Into.context`).
    in_place,
    /// The markup is not the fast parser's.
    refused,
    /// Not looked at: a context another parse takes - an element of an XML document or
    /// of no tag the fast parser knows - or nodes that are created one by one.
    untried,
};

fn listForInsertion(ctx: runtime.Context, html: []const u8, context: *runtime.Instance, into: Into) ParseError!ForInsertion {
    // As fastFragment: the room without its fill.
    @setRuntimeSafety(false);
    var room: ListRoom = undefined;
    return listForInsertionIn(&room, ctx, html, context, into);
}

fn listForInsertionIn(room: *ListRoom, ctx: runtime.Context, html: []const u8, context: *runtime.Instance, into: Into) ParseError!ForInsertion {
    const context_base = dom.instance_bridge.getNodeBase(context) orelse return .untried;
    if (html.len == 0) return .untried;
    // "The fragment parsing algorithm steps" step 1: a shadow root's text is read as its host's children are. That is all its
    // host says: the nodes are the shadow root's, in its registry.
    const is_shadow = context.stateAs(interfaces.ShadowRoot.State) != null;
    const read_for = if (is_shadow) dom.instance_bridge.getNodeBase(interfaces.ShadowRoot.get_host(context) catch return .untried) orelse return .untried else context_base;
    const model = fastModel(read_for) orelse return .untried;
    const document = (context_base.documentBase() orelse return .untried).registeredInstance() orelse return .untried;
    // HTML 8.5 "the fragment parsing algorithm steps" step 2: the XML fragment parsing algorithm's.
    if (document_internals.getDocumentType(document) == .xml) return .untried;
    var parser = html_core.parser.fast_fragment.Parser.initWith(ctx.allocator, &room.scratch);
    defer parser.deinit();
    if (!(parser.parseIn(html, model) catch return error.OutOfMemory)) return .refused;
    if (!(if (is_shadow) room.births.begin(document, .{ .explicit = interfaces.ShadowRoot.get_customElementRegistry(context) catch return .untried }) else room.births.beginFor(context_base, document))) return .untried;
    var attribute_run = dom.element_attributes.ParserRun.begin(document, .fragment);
    defer attribute_run.end();
    if (into == .context) if (room.births.linksUnderUnheard(context_base)) |links| {
        const last = context_base.lastChild();
        const made = room.births.makeUnder(&links, context_base, &parser, 0, &attribute_run);
        // The figures are given before anything made could be freed.
        room.births.settle();
        made catch |err| {
            // A fragment that could not be made would have left the element as it was.
            links.takeBack(context_base, last);
            return siteError(err);
        };
        if (dom.inspector_probes.active()) for (parser.nodes.items) |*node| {
            if (node.parent == html_core.parser.fast_fragment.Node.top_level) links.tellAgents(node.base);
        };
        return .in_place;
    };
    if (try onlyChild(&room.births, &parser, &attribute_run)) |child| return .{ .made = child };
    const fragment = try listFragment(ctx.allocator, ctx, &room.births, &parser, document, &attribute_run) orelse return .untried;
    try holdUnnotified(fragment);
    return .{ .made = fragment };
}

fn emptyFragment(allocator: Allocator, ctx: runtime.Context, document: *runtime.Instance) ParseError!*runtime.Instance {
    const fragment = interfaces.DocumentFragment.init(allocator, ctx) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(fragment);
    node_document.set(fragment, document) catch return error.InvalidStateError;
    return fragment;
}

/// The DocumentFragment of `parser`'s nodes, made and linked as a list. Null, and nothing made, where
/// some step of "append" may be for them.
fn listFragment(allocator: Allocator, ctx: runtime.Context, births: *construction.Births, parser: *html_core.parser.fast_fragment.Parser, document: *runtime.Instance, attribute_run: ?*dom.element_attributes.ParserRun) ParseError!?*runtime.Instance {
    const fragment = try emptyFragment(allocator, ctx, document);
    errdefer dom.node_creation.destroyUninserted(fragment);
    const root = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    const links = births.linksUnderNew(root) orelse {
        dom.node_creation.destroyUninserted(fragment);
        return null;
    };
    // The figures are given before anything made could be freed.
    defer births.settle();
    births.makeUnder(&links, root, parser, 0, attribute_run) catch |err| return siteError(err);
    return fragment;
}

/// The DocumentFragment of `parser`'s nodes, each created and appended by itself.
fn createEach(allocator: Allocator, ctx: runtime.Context, parser: *html_core.parser.fast_fragment.Parser, document: *runtime.Instance, registry: dom.custom_elements.RegistrySelection, attribute_run: ?*dom.element_attributes.ParserRun) ParseError!*runtime.Instance {
    const fragment = try emptyFragment(allocator, ctx, document);
    errdefer dom.node_creation.destroyUninserted(fragment);
    const root = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    const nodes = parser.nodes.items;
    for (nodes) |*node| {
        const instance = switch (node.kind) {
            .element => construction.createScannedElement(document, registry, node, parser.attributes.items, attribute_run) catch |err| return siteError(err),
            .text => construction.createText(ctx, node.text, document) catch |err| return siteError(err),
        };
        node.base = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
        // DOM "append" with insert step 7.7 left to the fragment's insertion in its target
        // (dom.mutation.appendParserBuilt; [rulings parse1-8, parse1-9]).
        dom.mutation.appendParserBuilt(node.base, if (node.parent == html_core.parser.fast_fragment.Node.top_level) root else nodes[node.parent].base) catch {
            dom.node_creation.destroyUninserted(instance);
            return error.InvalidStateError;
        };
    }
    return fragment;
}

/// The fragment of `parser`'s list, for a sink that inserts it at once, when the list has one child
/// of its own: that child, with its subtree, and no DocumentFragment. DOM "insert" and "replace all"
/// do the same given a fragment with one child and given the child, but for insert step 4: the
/// fragment's own removal steps, which do nothing for these kinds
/// (dom.mutation.fast_parser_audited_kinds), and its record, which no observer can be registered
/// for. Null, and nothing made, for any other list.
fn onlyChild(births: *construction.Births, parser: *html_core.parser.fast_fragment.Parser, attribute_run: *dom.element_attributes.ParserRun) ParseError!?*runtime.Instance {
    const nodes = parser.nodes.items;
    if (nodes.len == 0) return null;
    for (nodes[1..]) |*node| if (node.parent == html_core.parser.fast_fragment.Node.top_level) return null;
    var child: ?*dom.NodeBase = null;
    errdefer if (child) |root| dom.node_creation.destroyUninserted(root.instance());
    // The figures are given before anything made could be freed.
    defer births.settle();
    const root = births.make(&nodes[0], parser.attributes.items, attribute_run) catch |err| return siteError(err);
    births.standsAlone(root);
    child = root;
    nodes[0].base = root;
    if (nodes.len == 1) return root.instance();
    const links = births.linksUnderNew(root) orelse {
        births.settle();
        dom.node_creation.destroyUninserted(root.instance());
        return null;
    };
    births.makeUnder(&links, root, parser, 1, attribute_run) catch |err| return siteError(err);
    return root.instance();
}

/// HTML "initialize an HTML fragment parser", the steps that set up a tree
/// builder and its tokenizer for the fragment case given the context
/// element (null: none - in body) and its node document: the mode of the
/// context document (steps 3-4), the parser scripting disabled flag (step
/// 10), the tokenizer state (step 11), the root `html` element appended to
/// the parser's document and alone on the stack of open elements (steps
/// 12-14), the template insertion mode (step 16), the context's start tag
/// (step 17, the tree builder's fragment context), the insertion mode
/// reset (step 18) and the form element pointer (step 19). Shared by the
/// HTML fragment parsing algorithm and streaming HTML (html.stream_html).
/// Keep it until the tree builder is done: it owns the context's and the
/// form pointer's stand-in nodes.
pub const FragmentCase = struct {
    allocator: Allocator,
    /// The root `html` element, in the tree builder's document.
    root: *TreeNode,
    /// The context element's start tag, as a node (the adjusted current
    /// node while the stack holds only the root), or null.
    context_node: ?*TreeNode = null,
    /// The form element pointer's stand-in for an ancestor form, or null.
    form_context: ?*TreeNode = null,

    pub fn setUp(
        allocator: Allocator,
        tree_builder: *TreeBuilder,
        tokenizer: *Tokenizer,
        context_element: ?*runtime.Instance,
        context_document: ?*runtime.Instance,
    ) ParseError!FragmentCase {
        const ctx_allocator = if (context_element) |elem| elem.ctx.allocator else allocator;
        // The context element's local name and namespace, borrowed from the
        // names "create an element" gave it (dom.node_creation.elementNames:
        // no IDL getter, no string made - lane parse1, the fixed cost of an
        // insertAdjacentHTML). Its HTML-specific steps below - the tokenizer
        // state, the insertion mode - are for an element in the HTML
        // namespace; a foreign context (innerHTML on an svg element) is the
        // parser's adjusted current node instead.
        var local_name_slice: ?[]const u8 = null;
        var namespace_slice: ?[]const u8 = null;
        var encoding_owned: ?runtime.DOMString = null;
        defer if (encoding_owned) |*value| value.deinit(ctx_allocator);
        var context_namespace: ParserNamespace = .html;
        if (context_element) |elem| {
            const names = dom.node_creation.elementNames(elem) orelse return error.InvalidStateError;
            local_name_slice = names.local_name;
            namespace_slice = names.namespace;
            if (namespace_slice) |ns| {
                if (std.mem.eql(u8, ns, "http://www.w3.org/2000/svg")) context_namespace = .svg;
                if (std.mem.eql(u8, ns, "http://www.w3.org/1998/Math/MathML")) context_namespace = .mathml;
            }
            // The encoding attribute matters only to a MathML annotation-xml
            // context (an HTML integration point when it is text/html or
            // application/xhtml+xml): read it there alone.
            if (context_namespace == .mathml and std.mem.eql(u8, names.local_name, "annotation-xml"))
                encoding_owned = interfaces.Element.call_getAttribute(elem, runtime.DOMString.initInterned("encoding")) catch return error.InvalidStateError;
        }
        // A context element in any other namespace (null included) is no
        // HTML element, so none of the steps keyed on HTML element names
        // applies to it - an `html` element there is not the html element
        // (the tokenizer state, step 11; the template mode, step 16; the
        // reset, step 18; the tree builder's fragment-case name checks). The
        // parser's nodes have only the HTML, SVG and MathML namespaces, so it
        // stands in as an HTML element with no name. Deviation, stated: the
        // spec's adjusted current node is then the context element in its
        // own namespace, whose foreign content rules make a non-breakout
        // start tag an element in that namespace; here it is an HTML
        // element. Every break-out tag parses as the spec says
        // (domparsing/createContextualFragment.html, "<html> in a different
        // namespace shouldn't be special").
        const unknown_namespace = context_element != null and context_namespace == .html and
            !(if (namespace_slice) |ns| std.mem.eql(u8, ns, "http://www.w3.org/1999/xhtml") else false);
        const context_tag: ?[]const u8 = if (local_name_slice) |name| (if (unknown_namespace) "" else name) else null;
        const context_encoding: ?[]const u8 = if (encoding_owned) |value| value.asSlice() else null;

        // Steps 12-13: a root html element, appended to the document.
        // The root and the stand-ins below come from the builder's node
        // arena when it has one: they live exactly as long as it (this
        // FragmentCase ends before the builder does).
        const node_allocator = tree_builder.nodeAllocator();
        const root = TreeNode.initElement(node_allocator, "html", .html) catch return error.OutOfMemory;
        tree_builder.document.appendChild(root);
        var self: FragmentCase = .{ .allocator = allocator, .root = root };
        errdefer self.deinit(tree_builder);

        // Step 14: Set up stack of open elements with just the root element
        tree_builder.pushOpenElement(root) catch return error.OutOfMemory;

        // Step 17. "The adjusted current node is the context element if the
        // parser was created as part of the HTML fragment parsing algorithm
        // and the stack of open elements has only one element in it" - the
        // tree builder asks it for foreign content, so it gets the context's
        // name, namespace and (for annotation-xml) encoding.
        if (context_tag) |tag| {
            const node = TreeNode.initElement(node_allocator, tag, context_namespace) catch return error.OutOfMemory;
            self.context_node = node;
            if (context_encoding) |encoding| node.addAttribute("encoding", encoding, null) catch return error.OutOfMemory;
        }
        tree_builder.fragment_context = self.context_node;

        // Steps 3-4: the fragment's document takes the mode of the context
        // element's node document - quirks, or limited-quirks - which the
        // tree builder reads for its mode-dependent rules.
        if (context_document) |document| {
            // Step 10: parser scripting disabled from the context document.
            tree_builder.scripting_enabled = document_internals.isScriptingEnabled(document) and
                (interfaces.Document.get_defaultView(document) catch null) != null;
            if (document_internals.getMode(document)) |mode| tree_builder.quirks_mode = switch (mode) {
                .no_quirks => .no_quirks,
                .quirks => .quirks,
                .limited_quirks => .limited_quirks,
            };
        }

        // Steps 11 and 16: the tokenizer state and template insertion mode.
        if (context_namespace != .html) {
            tree_builder.insertion_mode = .in_body;
        } else if (context_tag) |tag| {
            if (std.mem.eql(u8, tag, "template")) tree_builder.template_insertion_modes.append(.in_template) catch return error.OutOfMemory;
            if (std.mem.eql(u8, tag, "title") or std.mem.eql(u8, tag, "textarea")) {
                tokenizer.state = .rcdata;
            } else if (std.mem.eql(u8, tag, "style") or
                std.mem.eql(u8, tag, "xmp") or
                std.mem.eql(u8, tag, "iframe") or
                std.mem.eql(u8, tag, "noembed") or
                std.mem.eql(u8, tag, "noframes"))
            {
                tokenizer.state = .rawtext;
            } else if (std.mem.eql(u8, tag, "script")) {
                tokenizer.state = .script_data;
            } else if (std.mem.eql(u8, tag, "noscript")) {
                if (tree_builder.scripting_enabled) tokenizer.state = .rawtext;
            } else if (std.mem.eql(u8, tag, "plaintext")) {
                tokenizer.state = .plaintext;
            }
        } else {
            // No context element - use in_body mode with root on stack
            tree_builder.insertion_mode = .in_body;
        }

        // Steps 18-19. The context is the last node for reset purposes; the
        // ancestor form is only a pointer, not an entry on the open stack.
        if (self.context_node != null) tree_builder.resetInsertionModeAppropriately();
        var ancestor = context_element;
        while (ancestor) |element| : (ancestor = interfaces.Node.get_parentElement(element) catch null) {
            if (element.stateAs(interfaces.HTMLFormElement.State) != null) {
                const form = TreeNode.initElement(node_allocator, "form", .html) catch return error.OutOfMemory;
                self.form_context = form;
                tree_builder.setFormElement(form);
                break;
            }
        }
        return self;
    }

    /// The form pointer lets go of the context form, and the stand-ins are
    /// freed (the root is the tree builder's document's).
    pub fn deinit(self: *FragmentCase, tree_builder: *TreeBuilder) void {
        if (self.form_context) |form| {
            tree_builder.setFormElement(null);
            form.deinit();
            self.form_context = null;
        }
        if (self.context_node) |node| {
            if (tree_builder.fragment_context == node) tree_builder.fragment_context = null;
            node.deinit();
            self.context_node = null;
        }
    }
};

const Conversion = struct {
    fragment: bool = false,
    registry: dom.custom_elements.RegistrySelection = .default,
    /// The parser's scripting mode, for its script elements. A document's
    /// conversion (DOMParser, whose document has scripting disabled) marks
    /// them as Inert does: none ever runs.
    scripting_mode: ScriptingMode = .inert,
    /// A full document's parse: the elements whose creation met "create an
    /// element for a token" step 15's parser conditions, associated once the
    /// tree is built (a foster-parented control can precede its form).
    associations: ?*PendingAssociations = null,
    /// The parse's share in its document's attribute-block cache
    /// (dom.attribute_block_cache.Run), begun and ended by the parse's entry
    /// point.
    attribute_run: ?*dom.element_attributes.ParserRun = null,
};

const PendingAssociation = struct { element: *runtime.Instance, form: *TreeNode };
const PendingAssociations = std.ArrayListUnmanaged(PendingAssociation);

/// Step 15 for the elements `pending` names, now that the tree is built: the
/// intended parent is the element's parent (nothing ran script to move it).
fn associateParsedControls(pending: []const PendingAssociation) !void {
    const form_associated = @import("form_associated.zig");
    for (pending) |entry| {
        const form: *runtime.Instance = @ptrCast(@alignCast(entry.form.dom_node orelse continue));
        if (runtime.SlabAllocator.generationOf(form) != entry.form.dom_generation) continue;
        const parent = (interfaces.Node.get_parentNode(entry.element) catch null) orelse continue;
        try form_associated.parserAssociate(entry.element, form, parent);
    }
}

/// Convert a TreeNode tree to DOM nodes recursively
fn convertTreeNodeToDom(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    parent_dom: *runtime.Instance,
    owner_document: *runtime.Instance,
    conversion: Conversion,
) ParseError!void {
    var child = tree_node.first_child;
    while (child) |tree_child| {
        const dom_node = try createDomNodeFromTreeNode(allocator, ctx, tree_child, owner_document, conversion);

        // Append to parent (use interface per Golden Rule #13)
        _ = interfaces.Node.call_appendChild(parent_dom, dom_node) catch return error.InvalidStateError;

        // For document element, update document's documentElement pointer
        if (tree_child.node_type == .element and tree_child.hasTagName("html")) {
            document_internals.setDocumentElement(owner_document, dom_node);
        }

        // Recursively convert children
        try convertChildrenToDom(allocator, ctx, tree_child, dom_node, owner_document, childConversion(tree_child, conversion));

        child = tree_child.next_sibling;
    }
}

/// Convert children of a TreeNode to DOM nodes
fn convertChildrenToDom(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    parent_dom: *runtime.Instance,
    owner_document: ?*runtime.Instance,
    conversion: Conversion,
) ParseError!void {
    // A declarative shadow root the parser recorded on this host ("in
    // head", template start tag, step 7.11): attach it, with the template's
    // contents in it, before the host's children - or, when attaching
    // throws, insert the template where the parser met it.
    var failed: ?*DeclarativeShadow = null;
    if (tree_node.declarative_shadow) |request| if (!tree_node.owns_declarative_shadow) {
        if (!try attachDeclarativeShadow(allocator, ctx, request, parent_dom, owner_document, conversion)) failed = request;
    };
    // A tree node with no children converts nothing (most of them: text,
    // void elements, leaves) - and looks nothing up.
    var child: ?*TreeNode = tree_node.first_child;
    if (child == null and failed == null) return;
    const target = dom.template_contents.insertionTarget(parent_dom) catch return error.InvalidStateError;
    // The children are made in the intended parent's node document. The
    // caller made `parent_dom` in `owner_document`; only a template's
    // contents are in a document of their own.
    const document = if (target != parent_dom)
        (interfaces.Node.get_ownerDocument(target) catch null) orelse owner_document
    else
        owner_document;
    // Create-for-token step 6 uses the intended parent's registry. A
    // template's insertion target is its content DocumentFragment, whose
    // registry lookup is null even when the template itself has one.
    const child_conversion: Conversion = if (target != parent_dom)
        .{ .fragment = conversion.fragment, .registry = .{ .explicit = null }, .associations = conversion.associations, .scripting_mode = conversion.scripting_mode, .attribute_run = conversion.attribute_run }
    else
        conversion;
    var index: usize = 0;
    while (true) : (index += 1) {
        if (failed) |request| if (index == request.host_child_index) {
            try convertChild(allocator, ctx, request.template, target, document, child_conversion);
            failed = null;
        };
        const tree_child = child orelse break;
        try convertChild(allocator, ctx, tree_child, target, document, child_conversion);
        child = tree_child.next_sibling;
    }
    if (failed) |request| try convertChild(allocator, ctx, request.template, target, document, child_conversion);
}

fn convertChild(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_child: *TreeNode,
    target: *runtime.Instance,
    document: ?*runtime.Instance,
    conversion: Conversion,
) ParseError!void {
    const dom_node = try createDomNodeFromTreeNode(allocator, ctx, tree_child, document, conversion);
    _ = interfaces.Node.call_appendChild(target, dom_node) catch {
        dom.node_creation.destroyUninserted(dom_node);
        return error.InvalidStateError;
    };
    try convertChildrenToDom(allocator, ctx, tree_child, dom_node, document, childConversion(tree_child, conversion));
    finishScript(allocator, tree_child, dom_node, conversion);
}

/// A script the parser left to run once inserted (Fragment: runScripts) has
/// its end tag's steps now that its children are converted: Trusted Types
/// 4.1.2.3, "set script's script text value to its child text content" -
/// the value "prepare the script text" compares with, when it is prepared
/// on insertion. (Inert scripts never run: nothing reads theirs.)
fn finishScript(allocator: Allocator, tree_node: *TreeNode, element: *runtime.Instance, conversion: Conversion) void {
    if (conversion.scripting_mode != .fragment) return;
    if (tree_node.node_type != .element or !tree_node.hasTagName("script")) return;
    if (tree_node.namespace != .html and tree_node.namespace != .svg) return;
    // A script the input ended inside: "set its already started to true"
    // (HTML "text", an end-of-file token) - it never runs.
    if (tree_node.script_already_started) return dom.script_elements.markAlreadyStarted(element);
    dom.script_elements.setScriptTextToChildTextContent(allocator, element) catch {};
}

/// Step 6 for the children of `tree_node`: their intended parent is it, so
/// an element made with a null registry for its customelementregistry
/// attribute passes null down.
fn childConversion(tree_node: *TreeNode, conversion: Conversion) Conversion {
    if (tree_node.node_type != .element or !@import("custom_elements/parser.zig").hasRegistryAttribute(tree_node)) return conversion;
    var child = conversion;
    child.registry = .{ .explicit = null };
    return child;
}

/// "In head", template start tag, steps 7.11.1-7.11.7 for a host the
/// tree-then-convert path made: attach the shadow root and convert the
/// template's contents into it. False when attaching threw (step 7.11.2's
/// exception branch).
fn attachDeclarativeShadow(
    allocator: Allocator,
    ctx: runtime.Context,
    request: *DeclarativeShadow,
    host: *runtime.Instance,
    owner_document: ?*runtime.Instance,
    conversion: Conversion,
) ParseError!bool {
    // 7.11.1: null for a shadowrootcustomelementregistry attribute, else
    // the host's node document's registry.
    const registry: ?*runtime.Instance = if (request.keep_registry_null) null else if (owner_document) |document|
        interfaces.Document.get_customElementRegistry(document) catch return error.InvalidStateError
    else
        null;
    // Steps 7.11.2-7.11.7.
    const shadow = dom.declarative_shadow.attach(host, parser_script_execution.declarativeRequest(request.*), registry) catch return false;
    // The template's contents are the shadow root (7.11.6); create-for-token
    // step 6 looks the registry up from it.
    const shadow_registry = interfaces.ShadowRoot.get_customElementRegistry(shadow) catch return error.InvalidStateError;
    try convertChildrenToDom(allocator, ctx, request.template, shadow, owner_document, .{ .fragment = conversion.fragment, .registry = .{ .explicit = shadow_registry }, .associations = conversion.associations, .scripting_mode = conversion.scripting_mode, .attribute_run = conversion.attribute_run });
    return true;
}

/// Create a single DOM node from a TreeNode
fn createDomNodeFromTreeNode(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    owner_document: ?*runtime.Instance,
    conversion: Conversion,
) ParseError!*runtime.Instance {
    return switch (tree_node.node_type) {
        .element => try createElementNode(allocator, ctx, tree_node, owner_document, conversion),
        .text => try createTextNode(allocator, ctx, tree_node, owner_document),
        .comment => try createCommentNode(allocator, ctx, tree_node, owner_document),
        .processing_instruction => try createProcessingInstructionNode(tree_node, owner_document),
        .doctype => try createDoctypeNode(allocator, ctx, tree_node, owner_document),
        .document => error.InvalidStateError, // Document should not appear as child
    };
}

/// Create an Element DOM node from a TreeNode
fn createElementNode(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    owner_document: ?*runtime.Instance,
    conversion: Conversion,
) ParseError!*runtime.Instance {
    const local_name = tree_node.local_name orelse return error.InvalidStateError;

    // Check if this is a script element: HTML's, or an SVG script.
    const is_script = std.mem.eql(u8, local_name, "script") and
        (tree_node.namespace == .html or tree_node.namespace == .svg);

    const namespace = Namespace.fromParserNamespace(tree_node.namespace).toUri();
    const parser_ce = @import("custom_elements/parser.zig");
    const is_value = parser_ce.isValue(tree_node);
    // Create-for-token step 6: the registry the conversion looked up from the
    // intended parent - or null for a token with a customelementregistry
    // attribute (Chrome and Safari; browsers-first audit R3).
    const registry: dom.custom_elements.RegistrySelection = if (parser_ce.hasRegistryAttribute(tree_node)) .{ .explicit = null } else conversion.registry;
    const scope = if (owner_document) |document|
        parser_ce.Scope.beginWithRegistry(document, local_name, namespace, is_value, conversion.fragment, registry) catch return error.InvalidStateError
    else
        null;
    defer if (scope) |current| current.end();
    // Create-for-token steps 9–12 keep attributes inside the reaction scope.
    const element = if (owner_document) |document|
        @import("custom_elements/creation.zig").create(.{
            .document = document,
            .local_name = local_name,
            .namespace = namespace,
            .is_value = is_value,
            .synchronous = scope.?.synchronous,
            .registry = registry,
        }) catch return error.InvalidStateError
    else if (tree_node.namespace == .html)
        parser_script_execution.createHTMLElement(allocator, ctx, local_name) catch return error.OutOfMemory
    else
        parser_script_execution.createForeignElement(allocator, ctx, tree_node.namespace, local_name) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(element);
    if (owner_document == null) {
        dom.node_creation.setElementNames(element, namespace, local_name) catch return error.InvalidStateError;
        dom.custom_elements.initialize(element, null, is_value, .undefined) catch return error.InvalidStateError;
    }

    if (is_script) switch (conversion.scripting_mode) {
        // "in head", a start tag whose tag name is "script", steps 3-5: the
        // element's parser document, its force async false, and - "if the
        // parser's scripting mode is Inert" - already started. This serves
        // the fragment parser's Inert mode (innerHTML, outerHTML) and
        // DOMParser, whose document has scripting disabled - where "prepare
        // the script element" sets already started (step 15) before it
        // returns at step 18 - so every script made here is already started:
        // none ever runs, however it is later inserted, moved or cloned.
        .inert => {
            if (owner_document) |doc| dom.script_elements.markParserInserted(element, doc);
            dom.script_elements.markAlreadyStarted(element);
        },
        // Fragment (runScripts): handled once the attributes are appended,
        // below.
        .fragment => {},
    };

    // "Append each attribute in the given token to element."
    parser_script_execution.appendParsedAttributes(element, tree_node, conversion.attribute_run);

    // Fragment (runScripts): "in head" steps 2-5 give the script its parser
    // document and force async false, and leave already started false; at
    // its end tag the parser prepares it, not connected (the fragment
    // case's note on step 4), and "prepare the script element" step 3 sets
    // its parser document to null, step 6 its force async to true when it
    // has no async attribute, and step 9 returns. So it is left a
    // script-inserted script - async=true unless it says otherwise - that
    // is prepared when it becomes connected (its post-connection steps):
    // an external one without async runs as async, not in order
    // (domparsing/createContextualFragment-external-scripts-async.html, which
    // Chrome, Firefox and Safari all pass; whatwg/html#13079).
    if (is_script and conversion.scripting_mode == .fragment) {
        if (tree_node.getAttribute("async") != null) dom.script_elements.clearForceAsync(element);
    }

    // Step 15, deferred to the end of the conversion: a form keeps its DOM
    // node on its tree node so the controls it was the pointer for find it.
    if (conversion.associations) |pending| {
        if (tree_node.namespace == .html and std.mem.eql(u8, local_name, "form")) {
            tree_node.dom_node = element;
            tree_node.dom_generation = runtime.SlabAllocator.generationOf(element);
        }
        if (tree_node.parser_form) |form| pending.append(allocator, .{ .element = element, .form = form }) catch return error.OutOfMemory;
    }

    return element;
}

/// Create a Text DOM node from a TreeNode
fn createTextNode(
    _: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    owner_document: ?*runtime.Instance,
) ParseError!*runtime.Instance {
    const text_data = tree_node.text_content.toSlice();

    // Create the parser's Text node without the script constructor's global.
    const text = interfaces.Text.initWith(
        ctx.allocator,
        ctx,
        .{ .data = text_data },
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(text);

    // Set owner document
    if (owner_document) |doc| {
        node_document.set(text, doc) catch return error.InvalidStateError;
    }

    return text;
}

/// Create a Comment DOM node from a TreeNode
fn createCommentNode(
    _: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    owner_document: ?*runtime.Instance,
) ParseError!*runtime.Instance {
    const comment_data = tree_node.text_content.toSlice();

    // Create Comment node
    const comment = interfaces.Comment.initWith(
        ctx.allocator,
        ctx,
        .{ .data = comment_data },
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(comment);

    // Set owner document
    if (owner_document) |doc| {
        node_document.set(comment, doc) catch return error.InvalidStateError;
    }

    return comment;
}

/// HTML "insert a processing instruction" step 4: "creating a processing
/// instruction node given targetParent's node document, piTarget, and data"
/// - Document's createProcessingInstruction, whose steps are exactly that
/// (DOM 4.5). The parser's target always matches the Name production and its
/// data never contains "?>", so initialize's checks pass.
fn createProcessingInstructionNode(tree_node: *TreeNode, owner_document: ?*runtime.Instance) ParseError!*runtime.Instance {
    // Every parse that can make one has a document: a document parse makes
    // its own, and a fragment parse takes its context element's.
    const document = owner_document orelse return error.InvalidStateError;
    return interfaces.Document.call_createProcessingInstruction(
        document,
        runtime.DOMString.initInterned(tree_node.pi_target orelse ""),
        runtime.DOMString.initInterned(tree_node.text_content.toSlice()),
    ) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidStateError,
    };
}

/// Create a DocumentType DOM node from a TreeNode
fn createDoctypeNode(
    allocator: Allocator,
    ctx: runtime.Context,
    tree_node: *TreeNode,
    owner_document: ?*runtime.Instance,
) ParseError!*runtime.Instance {
    // Create DocumentType node
    const doctype = interfaces.DocumentType.init(
        allocator,
        ctx,
    ) catch return error.OutOfMemory;
    errdefer dom.node_creation.destroyUninserted(doctype);

    dom.node_creation.setDoctypeIds(doctype, tree_node.doctype_name, tree_node.doctype_public_id, tree_node.doctype_system_id);

    // Set owner document
    if (owner_document) |doc| {
        node_document.set(doctype, doc) catch return error.InvalidStateError;

        // Also set doctype reference on document
        document_internals.setDoctype(doc, doctype);
    }

    return doctype;
}

// =============================================================================
// DOMContentLoaded Event Firing
// =============================================================================

// =============================================================================
// Tests
// =============================================================================

test "HTMLParser - Namespace.fromParserNamespace" {
    try std.testing.expectEqual(Namespace.html, Namespace.fromParserNamespace(.html));
    try std.testing.expectEqual(Namespace.svg, Namespace.fromParserNamespace(.svg));
    try std.testing.expectEqual(Namespace.mathml, Namespace.fromParserNamespace(.mathml));
}
