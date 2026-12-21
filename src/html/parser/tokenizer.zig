//! HTML Tokenizer
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html#tokenization
//! HTML Standard §13.2.5 "Tokenization"
//!
//! The state machine must start in the data state. Most states consume a
//! single character, which may have various side-effects, and either switches
//! the state machine to a new state to reconsume the current input character,
//! or switches it to a new state to consume the next character, or stays in
//! the same state to consume the next character.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const infra = @import("infra");

const State = @import("tokenizer_states.zig").State;
const tokens = @import("tokens.zig");
const Token = @import("tokens.zig").Token;
const TagToken = @import("tokens.zig").TagToken;
const DoctypeToken = @import("tokens.zig").DoctypeToken;
const CommentToken = @import("tokens.zig").CommentToken;
const ProcessingInstructionToken = @import("tokens.zig").ProcessingInstructionToken;
const InputStream = @import("input_stream.zig").InputStream;
const InputCharacter = @import("input_stream.zig").InputCharacter;
const ParseErrorCode = @import("parse_errors.zig").ParseErrorCode;
const ParseErrorCallback = @import("parse_errors.zig").ParseErrorCallback;
const entities = @import("html_entities");
const tag_name_intern = @import("tag_name_intern.zig");

/// The longest identifier in the named character references table
/// ("CounterClockwiseContourIntegral;").
const max_character_reference_name_len: usize = blk: {
    @setEvalBranchQuota(10_000);
    var longest: usize = 0;
    for (entities.entities) |entity| longest = @max(longest, entity.name.len);
    break :blk longest;
};
const document_write = @import("document_write.zig");

/// Tokenizer.fast_counts counts only in a test build.
const count_fast_paths = builtin.is_test;
const InputStreamManager = document_write.InputStreamManager;

/// HTML Tokenizer.
///
/// Implements the tokenization stage of the HTML parsing algorithm.
pub const Tokenizer = struct {
    /// Memory allocator.
    allocator: Allocator,

    /// Input stream (for static input mode).
    input: InputStream,

    /// The input stream this tokenizer reads, when document.write() can insert
    /// into it (see `InputStreamManager.attach`); `input` is then a view of
    /// its buffer.
    /// When non-null, this takes precedence over the static input.
    input_stream_manager: ?*InputStreamManager,

    /// Current tokenizer state.
    state: State,

    /// Return state for character reference processing.
    return_state: State,

    /// Current token being built.
    current_token: ?Token,

    /// Temporary buffer for various uses.
    temporary_buffer: infra.List(u8),

    /// Last emitted start tag name (for appropriate end tag check): a copy, kept only for a
    /// name with no element-name id (`last_start_tag_id`).
    last_start_tag_name: ?infra.List(u8),
    /// The last emitted start tag's element-name id, which names it with no copy - every tag
    /// whose end tag the RCDATA, RAWTEXT and script data states look for has one;
    /// `unknown_tag` with `last_start_tag_name` holding the name; null before any.
    last_start_tag_id: ?tag_name_intern.TagId = null,

    /// Character reference code being built.
    character_reference_code: u32,

    /// Queue of tokens to emit.
    token_queue: infra.List(Token),

    /// Head index into token_queue for O(1) dequeue.
    /// Tokens before this index have already been returned.
    token_queue_head: usize,

    /// Whether to reconsume the current character.
    reconsume: bool,

    /// Current input character (for reconsume).
    current_char: InputCharacter,

    /// Whether there is an adjusted current node that is not an element in
    /// the HTML namespace - which the markup declaration open state asks
    /// before it switches to the CDATA section state. The tree builder owns
    /// the stack of open elements, so it sets this before asking for each
    /// token.
    ///
    /// Spec: https://html.spec.whatwg.org/multipage/parsing.html#markup-declaration-open-state
    allow_cdata: bool = false,

    /// The last `nextToken` returned null because the readable input ran out
    /// with more to come (`waitingForInput`), not because of EOF.
    suspended: bool = false,

    /// The tokenizer's ONE token of each kind, made new in place for each
    /// token and lent to the tree builder until the next of its kind
    /// (tokens.Token; lane parse1): `current_token` and the emitted token
    /// point at these.
    tag: TagToken,
    comment: CommentToken,
    doctype: DoctypeToken,
    processing_instruction: ProcessingInstructionToken,

    /// Error callback.
    error_callback: ?ParseErrorCallback,

    /// Error context.
    error_context: ?*anyopaque,

    /// The bulk paths (lane parse2, GitHub #651): runs of text and raw text, quoted
    /// attribute values and whole tags consumed at once instead of one character per state
    /// step. False: the state machine alone, character by character - the reference that
    /// tests/html/parse2_tokenizer_bulk_test.zig holds the bulk paths to.
    fast_paths: bool = true,

    /// How much each bulk path took, under test (lesson testing-a-fast-reject-that-only-
    /// skips-work-needs-a-test-that-it-engaged.md); nothing is counted outside a test build.
    fast_counts: FastCounts = .{},

    pub const FastCounts = struct {
        /// Start and end tags the tag fast path took whole.
        tags: usize = 0,
        /// Bytes in data-state text runs.
        data_run_bytes: usize = 0,
        /// Attribute value bytes taken in bulk.
        attribute_value_bytes: usize = 0,
        /// Bytes in RCDATA, RAWTEXT, script data and PLAINTEXT runs.
        raw_run_bytes: usize = 0,
    };

    /// Initialize a new tokenizer with static input.
    pub fn init(allocator: Allocator, input: []const u8) Tokenizer {
        return Tokenizer{
            .allocator = allocator,
            .input = InputStream.init(input),
            .input_stream_manager = null,
            .state = .data,
            .return_state = .data,
            .current_token = null,
            .temporary_buffer = infra.List(u8).init(allocator),
            .last_start_tag_name = null,
            .character_reference_code = 0,
            .token_queue = infra.List(Token).init(allocator),
            .token_queue_head = 0,
            .reconsume = false,
            .current_char = .eof,
            .tag = TagToken.init(allocator, false),
            .comment = CommentToken.init(allocator),
            .doctype = DoctypeToken.init(allocator),
            .processing_instruction = .{ .target = .init(allocator), .data = .init(allocator) },
            .error_callback = null,
            .error_context = null,
        };
    }

    /// HTML 13.2.5 "Create a new start (or end) tag token": the tokenizer's
    /// tag token, made new.
    fn newTag(self: *Tokenizer, is_end_tag: bool) *const TagToken {
        self.tag.reset(is_end_tag);
        return &self.tag;
    }

    /// "Create a comment token": the tokenizer's comment token, made new.
    fn newComment(self: *Tokenizer) *const CommentToken {
        self.comment.reset();
        return &self.comment;
    }

    /// "Create a new DOCTYPE token": the tokenizer's, made new.
    fn newDoctype(self: *Tokenizer) *DoctypeToken {
        self.doctype.reset();
        return &self.doctype;
    }

    /// Initialize a new tokenizer with an InputStreamManager for document.write() support.
    ///
    /// HTML Standard §13.2.3: The input stream supports dynamic insertion of content
    /// via document.write() during script execution. This method configures the
    /// tokenizer to use an InputStreamManager instead of a static input stream.
    ///
    /// The tokenizer reads the stream through its ordinary InputStream, whose
    /// data is a view of the stream's buffer: call `stream_manager.attach` with
    /// the tokenizer's final address before reading, and the stream keeps the
    /// view current as document.write() inserts.
    pub fn initWithStreamManager(allocator: Allocator, stream_manager: *InputStreamManager) Tokenizer {
        var tokenizer = init(allocator, stream_manager.readable());
        tokenizer.input_stream_manager = stream_manager;
        return tokenizer;
    }

    /// The byte offset of the next input character - where "the insertion
    /// point is just before the next input character" puts it.
    pub fn nextInputPosition(self: *const Tokenizer) usize {
        return self.input.position;
    }

    /// Whether the next token is a start tag taken from the data state at the input's
    /// position, with nothing before it: where the tree builder looks for a content run
    /// (TreeBuilder.takeContentRun).
    pub fn atStartTag(self: *const Tokenizer) bool {
        if (self.state != .data or self.reconsume or !self.fast_paths or self.error_callback != null) return false;
        if (self.token_queue_head < self.token_queue.len) return false;
        const data = self.input.data;
        const at = self.input.position;
        return at + 1 < data.len and data[at] == '<' and std.ascii.isAlphabetic(data[at + 1]);
    }

    /// The input after a content run took what is before `end`: the position, line and column
    /// consuming those characters one at a time leaves. A run has no CR, and only UTF-8.
    pub fn skipTo(self: *Tokenizer, end: usize) void {
        const taken = self.input.data[self.input.position..end];
        var characters: u32 = 0;
        var lines: u32 = 0;
        var at: usize = 0;
        while (at + 16 <= taken.len) : (at += 16) {
            const block: Block = taken[at..][0..16].*;
            const newlines = blockEquals(block, '\n');
            // A character's first byte is any but a continuation byte (10xxxxxx).
            const first: u16 = @bitCast(block & @as(Block, @splat(0xC0)) != @as(Block, @splat(0x80)));
            if (newlines == 0) {
                characters += @popCount(first);
                continue;
            }
            lines += @popCount(newlines);
            const last: u4 = @intCast(15 - @clz(newlines));
            characters = @popCount(@as(u16, @truncate(@as(u32, first) >> last >> 1)));
        }
        for (taken[at..]) |byte| {
            if (byte == '\n') {
                lines += 1;
                characters = 0;
            } else if (byte & 0xC0 != 0x80) characters += 1;
        }
        self.input.position = end;
        self.input.line += lines;
        self.input.column = if (lines == 0) self.input.column + characters else 1 + characters;
        self.input.last_was_cr = false;
    }

    /// The tokenizer's tag token as a start tag of the interned name `id` names, lending
    /// `attributes`: for a content run's formatting elements, whose tokens the tree builder's
    /// list of active formatting elements copies.
    pub fn lendStartTag(self: *Tokenizer, id: tag_name_intern.TagId, attributes: anytype) !*const TagToken {
        const tag = self.newTag(false);
        self.tag.id = id;
        self.tag.lent_name = tag_name_intern.tree_tag_names[id];
        for (attributes) |attribute| try self.tag.attributes.append(.{ .name = attribute.name, .value = attribute.value });
        return tag;
    }

    /// Out of readable input with more to come: the stream ends at the
    /// insertion point document.write() is being processed to, or the parser
    /// is waiting for input that has not arrived. The tokenizer stops before
    /// consuming another character and keeps its state; the next call to
    /// `nextToken` resumes from there.
    fn waitingForInput(self: *const Tokenizer) bool {
        if (self.input.position < self.input.data.len) return false;
        const stream = self.input_stream_manager orelse return false;
        return !stream.endIsEof();
    }

    /// Get the input stream manager (if using dynamic input mode).
    pub fn getInputStreamManager(self: *Tokenizer) ?*InputStreamManager {
        return self.input_stream_manager;
    }

    /// Check if using dynamic input mode with InputStreamManager.
    pub fn hasDynamicInput(self: *const Tokenizer) bool {
        return self.input_stream_manager != null;
    }

    // =========================================================================
    // Input abstraction methods
    // These abstract over static InputStream vs dynamic InputStreamManager
    // =========================================================================

    /// Consume the next character from the input source.
    fn consumeNextChar(self: *Tokenizer) InputCharacter {
        return self.input.consume();
    }

    /// Peek at the next character without consuming.
    fn peekNextChar(self: *Tokenizer) InputCharacter {
        return self.input.peek();
    }

    /// Check if at end of input.
    fn isAtEnd(self: *const Tokenizer) bool {
        return self.input.isAtEnd();
    }

    /// Get remaining bytes (batch optimization).
    fn getRemaining(self: *const Tokenizer) usize {
        return self.input.remaining();
    }

    /// Get input data (batch optimization).
    fn getInputData(self: *const Tokenizer) []const u8 {
        return self.input.data;
    }

    /// Get current input position (batch optimization).
    fn getInputPosition(self: *const Tokenizer) usize {
        return self.input.position;
    }

    /// Set input position and column (batch optimization).
    fn setInputPositionAndColumn(self: *Tokenizer, position: usize, column_delta: u32) void {
        self.input.position = position;
        self.input.column += column_delta;
    }

    /// Check if input matches string case-insensitively (for static input).
    fn inputMatchesAsciiCaseInsensitive(self: *Tokenizer, expected: []const u8) bool {
        return self.input.matchesAsciiCaseInsensitive(expected);
    }

    /// Check if input matches string exactly (for static input).
    fn inputMatchesCaseSensitive(self: *Tokenizer, expected: []const u8) bool {
        return self.input.matchesCaseSensitive(expected);
    }

    /// Consume if input matches string case-insensitively (for static input).
    fn inputConsumeAsciiCaseInsensitive(self: *Tokenizer, expected: []const u8) bool {
        return self.input.consumeAsciiCaseInsensitive(expected);
    }

    /// Consume N characters (for static input).
    fn inputConsumeN(self: *Tokenizer, n: usize) void {
        for (0..n) |_| {
            _ = self.input.consume();
        }
    }

    /// Free all resources.
    pub fn deinit(self: *Tokenizer) void {
        self.tag.deinit();
        self.comment.deinit();
        self.doctype.deinit();
        self.processing_instruction.deinit();
        self.temporary_buffer.deinit();
        if (self.last_start_tag_name) |*name| {
            name.deinit();
        }
        // Free any remaining tokens in queue (only those past head index)
        const slice = self.token_queue.toSliceMut();
        for (slice[self.token_queue_head..]) |*token| {
            token.deinit();
        }
        self.token_queue.deinit();
    }

    /// Set error callback for parse error reporting.
    pub fn setErrorCallback(self: *Tokenizer, callback: ParseErrorCallback, context: ?*anyopaque) void {
        self.error_callback = callback;
        self.error_context = context;
        self.input.setErrorCallback(callback, context);
    }

    /// Report a parse error.
    fn reportError(self: *Tokenizer, code: ParseErrorCode) void {
        self.input.reportError(code);
    }

    /// Get the next token from the tokenizer.
    pub fn nextToken(self: *Tokenizer) !?Token {
        // If we have queued tokens, return one using O(1) head index
        if (self.token_queue_head < self.token_queue.len) return try self.dequeueToken();

        self.suspended = false;

        // The data state's common character - a plain one, or a "<" before a tag's first
        // letter - straight to its step, with none of the main loop's checks around it (lane
        // parse2): it is what one pass of the loop would consume and process.
        if (self.fast_paths and self.state == .data and !self.reconsume) {
            if (try self.dataFast()) |token| return token;
        }

        // Process states until we emit a token
        while (true) {
            // Get next character (or reconsume)
            if (self.reconsume) {
                self.reconsume = false;
            } else {
                if (self.waitingForInput()) {
                    self.suspended = true;
                    return null;
                }
                self.current_char = self.consumeNextChar();
                // Preprocessing can consume a final LF of CRLF without
                // producing a character. A temporarily empty stream still
                // suspends; this is not an EOF token for the current state.
                if (self.current_char.isEof() and self.waitingForInput()) {
                    self.suspended = true;
                    return null;
                }
            }

            // Multi-character decisions must wait while the available input
            // is a prefix of their lookahead. Keep the current character for
            // reconsumption; no state side effect has occurred yet.
            if (self.lookaheadNeedsInput()) {
                self.reconsume = true;
                self.suspended = true;
                return null;
            }

            // Process current state
            const emitted = try self.processState();

            if (emitted) |token| {
                return token;
            }

            // A state that emitted nothing may still have queued tokens - a
            // character reference flushed as its characters ("flush code
            // points consumed as a character reference"). They were emitted
            // then, before anything a later state emits: return them now, or
            // the text after "a && b" would overtake its two "&"s.
            if (self.token_queue_head < self.token_queue.len) return try self.dequeueToken();

            // Check for EOF after processing
            if (self.current_char.isEof() and self.state == .data) {
                return null;
            }
        }
    }

    fn lookaheadNeedsInput(self: *const Tokenizer) bool {
        const stream = self.input_stream_manager orelse return false;
        if (stream.endIsEof()) return false;
        const cp = self.current_char.getCodepoint() orelse return false;
        switch (self.state) {
            .markup_declaration_open => {
                if (cp == '-') return self.incompleteLookahead("--", false);
                if (cp == 'd' or cp == 'D') return self.incompleteLookahead("DOCTYPE", true);
                if (cp == '[') return self.incompleteLookahead("[CDATA[", false);
            },
            .after_doctype_name => {
                if (cp == 'p' or cp == 'P') return self.incompleteLookahead("PUBLIC", true);
                if (cp == 's' or cp == 'S') return self.incompleteLookahead("SYSTEM", true);
            },
            .named_character_reference => {
                if (cp > 0x7f) return false;
                var run: [max_character_reference_name_len + 1]u8 = undefined;
                run[0] = @intCast(cp);
                var len: usize = 1;
                var at = self.input.position;
                while (len < run.len and at < self.input.data.len) : (at += 1) {
                    const c = self.input.data[at];
                    if (c == ';' or !std.ascii.isAlphanumeric(c)) return false;
                    run[len] = c;
                    len += 1;
                }
                if (at != self.input.data.len or len == run.len) return false;
                const prefix = run[0..len];
                // The first not-yet-arrived character can extend the name,
                // or suppress a semicolonless attribute match. Names are
                // sorted; stop after the possible prefix range.
                for (entities.entities) |entity| {
                    if (std.mem.startsWith(u8, entity.name, prefix)) return true;
                    if (std.mem.order(u8, entity.name, prefix) == .gt) break;
                }
            },
            else => {},
        }
        return false;
    }

    /// `current_char` is the first character of the candidate; the input
    /// starts after it. A mismatch is conclusive even in an incomplete
    /// stream; only a matching prefix needs more input.
    fn incompleteLookahead(self: *const Tokenizer, expected: []const u8, ignore_case: bool) bool {
        const tail = self.input.data[self.input.position..];
        const available = @min(tail.len, expected.len - 1);
        for (tail[0..available], expected[1..][0..available]) |actual, wanted| {
            if (if (ignore_case) std.ascii.toLower(actual) != std.ascii.toLower(wanted) else actual != wanted) return false;
        }
        return tail.len < expected.len - 1;
    }

    /// The token at the head of the queue, which must not be empty.
    fn dequeueToken(self: *Tokenizer) !Token {
        const queue_len = self.token_queue.len;
        const token = self.token_queue.toSlice()[self.token_queue_head];
        self.token_queue_head += 1;

        // Compact the queue when head reaches halfway to avoid unbounded growth
        // This amortizes the cost: O(1) per dequeue on average
        if (self.token_queue_head >= 8 and self.token_queue_head >= queue_len / 2) {
            try self.compactTokenQueue();
        }
        return token;
    }

    /// Compact the token queue by removing already-consumed tokens.
    /// Called when head index gets large to prevent unbounded memory growth.
    fn compactTokenQueue(self: *Tokenizer) !void {
        const remaining = self.token_queue.len - self.token_queue_head;
        if (remaining == 0) {
            // Queue is empty, just clear it
            self.token_queue.clear();
            self.token_queue_head = 0;
            return;
        }

        // Create a new queue with just the remaining tokens
        var new_queue = infra.List(Token).init(self.allocator);
        errdefer new_queue.deinit();

        const slice = self.token_queue.toSlice();
        for (slice[self.token_queue_head..]) |t| {
            try new_queue.append(t);
        }

        // Note: We don't deinit the old tokens since they're being moved, not copied
        self.token_queue.deinit();
        self.token_queue = new_queue;
        self.token_queue_head = 0;
    }

    /// State handler function pointer type.
    /// Each state is handled by a function that takes the tokenizer and returns an optional token.
    const StateHandler = *const fn (*Tokenizer) anyerror!?Token;

    /// Comptime-generated function pointer table for state dispatch.
    /// Using function pointers instead of a switch statement provides:
    /// - Better branch prediction (single indirect call vs 80-way switch)
    /// - Reduced instruction cache pressure
    /// - 5-15% speedup for state-heavy parsing
    ///
    /// The table is indexed by @intFromEnum(State), providing O(1) dispatch.
    const state_handlers: [@typeInfo(State).@"enum".field_names.len]StateHandler = blk: {
        var handlers: [@typeInfo(State).@"enum".field_names.len]StateHandler = undefined;
        // Initialize each handler based on the State enum field order
        handlers[@backingInt(State.data)] = dataState;
        handlers[@backingInt(State.rcdata)] = rcdataState;
        handlers[@backingInt(State.rawtext)] = rawtextState;
        handlers[@backingInt(State.script_data)] = scriptDataState;
        handlers[@backingInt(State.plaintext)] = plaintextState;
        handlers[@backingInt(State.tag_open)] = tagOpenState;
        handlers[@backingInt(State.end_tag_open)] = endTagOpenState;
        handlers[@backingInt(State.tag_name)] = tagNameState;
        handlers[@backingInt(State.rcdata_less_than_sign)] = rcdataLessThanSignState;
        handlers[@backingInt(State.rcdata_end_tag_open)] = rcdataEndTagOpenState;
        handlers[@backingInt(State.rcdata_end_tag_name)] = rcdataEndTagNameState;
        handlers[@backingInt(State.rawtext_less_than_sign)] = rawtextLessThanSignState;
        handlers[@backingInt(State.rawtext_end_tag_open)] = rawtextEndTagOpenState;
        handlers[@backingInt(State.rawtext_end_tag_name)] = rawtextEndTagNameState;
        handlers[@backingInt(State.script_data_less_than_sign)] = scriptDataLessThanSignState;
        handlers[@backingInt(State.script_data_end_tag_open)] = scriptDataEndTagOpenState;
        handlers[@backingInt(State.script_data_end_tag_name)] = scriptDataEndTagNameState;
        handlers[@backingInt(State.script_data_escape_start)] = scriptDataEscapeStartState;
        handlers[@backingInt(State.script_data_escape_start_dash)] = scriptDataEscapeStartDashState;
        handlers[@backingInt(State.script_data_escaped)] = scriptDataEscapedState;
        handlers[@backingInt(State.script_data_escaped_dash)] = scriptDataEscapedDashState;
        handlers[@backingInt(State.script_data_escaped_dash_dash)] = scriptDataEscapedDashDashState;
        handlers[@backingInt(State.script_data_escaped_less_than_sign)] = scriptDataEscapedLessThanSignState;
        handlers[@backingInt(State.script_data_escaped_end_tag_open)] = scriptDataEscapedEndTagOpenState;
        handlers[@backingInt(State.script_data_escaped_end_tag_name)] = scriptDataEscapedEndTagNameState;
        handlers[@backingInt(State.script_data_double_escape_start)] = scriptDataDoubleEscapeStartState;
        handlers[@backingInt(State.script_data_double_escaped)] = scriptDataDoubleEscapedState;
        handlers[@backingInt(State.script_data_double_escaped_dash)] = scriptDataDoubleEscapedDashState;
        handlers[@backingInt(State.script_data_double_escaped_dash_dash)] = scriptDataDoubleEscapedDashDashState;
        handlers[@backingInt(State.script_data_double_escaped_less_than_sign)] = scriptDataDoubleEscapedLessThanSignState;
        handlers[@backingInt(State.script_data_double_escape_end)] = scriptDataDoubleEscapeEndState;
        handlers[@backingInt(State.before_attribute_name)] = beforeAttributeNameState;
        handlers[@backingInt(State.attribute_name)] = attributeNameState;
        handlers[@backingInt(State.after_attribute_name)] = afterAttributeNameState;
        handlers[@backingInt(State.before_attribute_value)] = beforeAttributeValueState;
        handlers[@backingInt(State.attribute_value_double_quoted)] = attributeValueDoubleQuotedState;
        handlers[@backingInt(State.attribute_value_single_quoted)] = attributeValueSingleQuotedState;
        handlers[@backingInt(State.attribute_value_unquoted)] = attributeValueUnquotedState;
        handlers[@backingInt(State.after_attribute_value_quoted)] = afterAttributeValueQuotedState;
        handlers[@backingInt(State.self_closing_start_tag)] = selfClosingStartTagState;
        handlers[@backingInt(State.bogus_comment)] = bogusCommentState;
        handlers[@backingInt(State.markup_declaration_open)] = markupDeclarationOpenState;
        handlers[@backingInt(State.comment_start)] = commentStartState;
        handlers[@backingInt(State.comment_start_dash)] = commentStartDashState;
        handlers[@backingInt(State.comment)] = commentState;
        handlers[@backingInt(State.comment_less_than_sign)] = commentLessThanSignState;
        handlers[@backingInt(State.comment_less_than_sign_bang)] = commentLessThanSignBangState;
        handlers[@backingInt(State.comment_less_than_sign_bang_dash)] = commentLessThanSignBangDashState;
        handlers[@backingInt(State.comment_less_than_sign_bang_dash_dash)] = commentLessThanSignBangDashDashState;
        handlers[@backingInt(State.comment_end_dash)] = commentEndDashState;
        handlers[@backingInt(State.comment_end)] = commentEndState;
        handlers[@backingInt(State.comment_end_bang)] = commentEndBangState;
        handlers[@backingInt(State.doctype)] = doctypeState;
        handlers[@backingInt(State.before_doctype_name)] = beforeDoctypeNameState;
        handlers[@backingInt(State.doctype_name)] = doctypeNameState;
        handlers[@backingInt(State.after_doctype_name)] = afterDoctypeNameState;
        handlers[@backingInt(State.after_doctype_public_keyword)] = afterDoctypePublicKeywordState;
        handlers[@backingInt(State.before_doctype_public_identifier)] = beforeDoctypePublicIdentifierState;
        handlers[@backingInt(State.doctype_public_identifier_double_quoted)] = doctypePublicIdentifierDoubleQuotedState;
        handlers[@backingInt(State.doctype_public_identifier_single_quoted)] = doctypePublicIdentifierSingleQuotedState;
        handlers[@backingInt(State.after_doctype_public_identifier)] = afterDoctypePublicIdentifierState;
        handlers[@backingInt(State.between_doctype_public_and_system_identifiers)] = betweenDoctypePublicAndSystemIdentifiersState;
        handlers[@backingInt(State.after_doctype_system_keyword)] = afterDoctypeSystemKeywordState;
        handlers[@backingInt(State.before_doctype_system_identifier)] = beforeDoctypeSystemIdentifierState;
        handlers[@backingInt(State.doctype_system_identifier_double_quoted)] = doctypeSystemIdentifierDoubleQuotedState;
        handlers[@backingInt(State.doctype_system_identifier_single_quoted)] = doctypeSystemIdentifierSingleQuotedState;
        handlers[@backingInt(State.after_doctype_system_identifier)] = afterDoctypeSystemIdentifierState;
        handlers[@backingInt(State.bogus_doctype)] = bogusDoctypeState;
        handlers[@backingInt(State.cdata_section)] = cdataSectionState;
        handlers[@backingInt(State.cdata_section_bracket)] = cdataSectionBracketState;
        handlers[@backingInt(State.cdata_section_end)] = cdataSectionEndState;
        handlers[@backingInt(State.processing_instruction_open)] = processingInstructionOpenState;
        handlers[@backingInt(State.processing_instruction_target)] = processingInstructionTargetState;
        handlers[@backingInt(State.after_processing_instruction_target)] = afterProcessingInstructionTargetState;
        handlers[@backingInt(State.processing_instruction_data)] = processingInstructionDataState;
        handlers[@backingInt(State.processing_instruction_questionable)] = processingInstructionQuestionableState;
        handlers[@backingInt(State.character_reference)] = characterReferenceState;
        handlers[@backingInt(State.named_character_reference)] = namedCharacterReferenceState;
        handlers[@backingInt(State.ambiguous_ampersand)] = ambiguousAmpersandState;
        handlers[@backingInt(State.numeric_character_reference)] = numericCharacterReferenceState;
        handlers[@backingInt(State.hexadecimal_character_reference_start)] = hexadecimalCharacterReferenceStartState;
        handlers[@backingInt(State.decimal_character_reference_start)] = decimalCharacterReferenceStartState;
        handlers[@backingInt(State.hexadecimal_character_reference)] = hexadecimalCharacterReferenceState;
        handlers[@backingInt(State.decimal_character_reference)] = decimalCharacterReferenceState;
        handlers[@backingInt(State.numeric_character_reference_end)] = numericCharacterReferenceEndState;
        break :blk handlers;
    };

    /// Process the current state and return emitted token if any.
    /// Uses function pointer table dispatch instead of switch for better performance.
    fn processState(self: *Tokenizer) !?Token {
        // Direct indexed lookup into function pointer table - O(1) dispatch
        // This is faster than a switch statement because:
        // 1. Single indirect call instead of switch branch cascade
        // 2. Better branch prediction (indirect call predictor vs switch)
        // 3. Smaller code size in the hot path
        return state_handlers[@backingInt(self.state)](self);
    }

    // =========================================================================
    // State implementations
    // =========================================================================

    /// The data state's next token taken straight from the input (lane parse2): a whole tag
    /// (`tagWhole`), a text run, or a whitespace character - what the main loop's passes over
    /// the same characters give. Null, with nothing consumed, for anything else: the main loop
    /// takes the character.
    fn dataFast(self: *Tokenizer) !?Token {
        const data = self.input.data;
        const at = self.input.position;
        if (at >= data.len) return null;
        const c = data[at];
        switch (c) {
            '<' => return try self.tagWhole(at + 1),
            // Its own token, never a run's first character (`textRun`). Not an LF after a CR:
            // that one the input stream drops.
            '\t', '\n', 0x0C, ' ' => {
                if (c == '\n') {
                    if (self.input.last_was_cr) return null;
                    self.input.line += 1;
                    self.input.column = 1;
                } else {
                    self.input.column += 1;
                }
                self.input.position = at + 1;
                self.input.last_was_cr = false;
                return Token{ .character = c };
            },
            else => {
                // "Anything else: Emit the current input character as a character token" - and
                // the plain characters after it. The run is empty for a character it stops at:
                // "&", a control character, bad UTF-8.
                const scan = scanRun(data, at, .{ .less_than = true, .ampersand = true });
                if (scan.end == at) return null;
                self.takeRun(scan);
                if (count_fast_paths) self.fast_counts.data_run_bytes += scan.end - at;
                return Token{ .text_run = .{ .data = data[at..scan.end] } };
            },
        }
    }

    /// The whole tag whose "<" is before `data[start]`, when every character of it up to its
    /// ">" is one the tag states take with no parse error, no character reference and no
    /// newline to normalize: its token, its name and attributes lent from where they are -
    /// the input's own bytes, the interned name of a name the tables know - with nothing
    /// copied (lane parse2 round 3). Null with nothing consumed for any other tag, and for one
    /// the readable input does not hold whole: `tagFast` and the state machine take it from
    /// its "<", up to the character they stop at.
    ///
    /// The same states as `tagFast` (HTML 13.2.5.6-13.2.5.8, 13.2.5.32-13.2.5.40). Copied once,
    /// as a whole, when it cannot stay in the input: a script-created parser's input moves
    /// when document.write() inserts into it, which a custom element reaction can do while the
    /// tree builder still holds the tag; and an upper-case name is lowered.
    ///
    /// Blink's tokenizer copies each name and value into the token's vectors as it goes
    /// (HTMLToken::AppendToName, AppendToAttributeValue); its innerHTML fast path reads them as
    /// spans of the input (HTMLFastPathParser ScanAttributes), as html5ever's tendrils do.
    fn tagWhole(self: *Tokenizer, start: usize) !?Token {
        const data = self.input.data;
        if (start >= data.len) return null;
        const is_end_tag = data[start] == '/';
        const name_start = if (is_end_tag) start + 1 else start;
        var at = name_start;
        if (at >= data.len or !std.ascii.isAlphabetic(data[at])) return null;
        // The classes of every name byte taken: an upper-case one is lowered in a copy.
        var classes: u8 = tag_bytes[data[at]];
        at += 1;
        while (at < data.len and tag_bytes[data[at]] & TagByte.ends_name == 0) : (at += 1) classes |= tag_bytes[data[at]];
        const name_end = at;
        // The column a character at `at` has is `at - line_start`: an LF moves it past itself,
        // a character of several bytes forward by all but one of them.
        var line = self.input.line;
        var line_start: isize = @as(isize, @intCast(start - 1)) - self.input.column;

        const tag = &self.tag;
        tag.attributes.clear();
        while (true) {
            // Before attribute name: whitespace ignored.
            while (true) : (at += 1) {
                if (at >= data.len) return null;
                switch (data[at]) {
                    '\t', 0x0C, ' ' => {},
                    '\n' => {
                        line += 1;
                        line_start = @intCast(at);
                    },
                    else => break,
                }
            }
            if (data[at] == '>') break;
            if (data[at] == '/') {
                if (at + 1 >= data.len or data[at + 1] != '>') return null;
                break;
            }
            // An end tag's attribute is a parse error, and past a few names the duplicate check
            // hashes: not here.
            if (is_end_tag or tag.attributes.len >= max_whole_attributes) return null;
            const attribute_start = at;
            while (at < data.len and tag_bytes[data[at]] & TagByte.ends_attribute_name == 0) : (at += 1) classes |= tag_bytes[data[at]];
            const attribute_end = at;
            if (attribute_end == attribute_start) return null;
            // After attribute name: whitespace before a "=", or before the next attribute.
            while (at < data.len) : (at += 1) switch (data[at]) {
                '\t', 0x0C, ' ' => {},
                '\n' => {
                    line += 1;
                    line_start = @intCast(at);
                },
                else => break,
            };
            if (at >= data.len) return null;
            var value: []const u8 = "";
            if (data[at] == '=') {
                at += 1;
                // Before attribute value: whitespace ignored.
                while (at < data.len) : (at += 1) switch (data[at]) {
                    '\t', 0x0C, ' ' => {},
                    '\n' => {
                        line += 1;
                        line_start = @intCast(at);
                    },
                    else => break,
                };
                if (at >= data.len) return null;
                const quote = data[at];
                if (quote == '"' or quote == '\'') {
                    at += 1;
                    const scan = if (quote == '"')
                        scanRun(data, at, .{ .ampersand = true, .quote = '"' })
                    else
                        scanRun(data, at, .{ .ampersand = true, .quote = '\'' });
                    if (scan.end >= data.len or data[scan.end] != quote) return null;
                    value = data[at..scan.end];
                    if (scan.lines != 0) {
                        line += scan.lines;
                        line_start = @as(isize, @intCast(scan.end)) - 1 - scan.tail;
                    } else {
                        // The bytes that are no character of their own.
                        line_start += @intCast(value.len - scan.tail);
                    }
                    at = scan.end + 1;
                    // After attribute value (quoted): whitespace, "/" or ">".
                    if (at >= data.len) return null;
                    switch (data[at]) {
                        '\t', '\n', 0x0C, ' ', '/', '>' => {},
                        else => return null,
                    }
                } else {
                    const value_start = at;
                    while (at < data.len and tag_bytes[data[at]] & TagByte.ends_unquoted_value == 0) at += 1;
                    if (at >= data.len or at == value_start) return null;
                    switch (data[at]) {
                        '\t', '\n', 0x0C, ' ', '>' => {},
                        else => return null,
                    }
                    value = data[value_start..at];
                }
                if (count_fast_paths) self.fast_counts.attribute_value_bytes += value.len;
            } else if (attribute_end == at) switch (data[at]) {
                // The attribute name state goes on to the after attribute name state.
                '/', '>' => {},
                else => return null,
            };
            const name = data[attribute_start..attribute_end];
            for (tag.attributes.toSlice()) |attribute| {
                // A duplicate is dropped (TagToken.finishCurrentAttribute): not here.
                if (std.ascii.eqlIgnoreCase(attribute.name, name)) return null;
            }
            try tag.attributes.append(.{ .name = name, .value = value });
        }
        const self_closing = data[at] == '/';
        at += if (self_closing) 2 else 1;

        var name = data[name_start..name_end];
        const upper = classes & TagByte.upper != 0;
        var id = if (upper) tag_name_intern.unknown_tag else tokenTagId(name);
        const moves = self.input_stream_manager != null;
        if (upper or (moves and (tag.attributes.len != 0 or id == tag_name_intern.unknown_tag))) {
            const whole = data[name_start..at];
            tag.bytes.clearRetainingCapacity();
            try tag.bytes.appendSlice(tag.allocator, whole);
            const copy = tag.bytes.items;
            name = copy[0..name.len];
            if (upper) lowerInPlace(copy[0..name.len]);
            if (upper) id = tokenTagId(name);
            for (tag.attributes.toSliceMut()) |*attribute| {
                const name_at = @intFromPtr(attribute.name.ptr) - @intFromPtr(whole.ptr);
                if (upper) lowerInPlace(copy[name_at..][0..attribute.name.len]);
                attribute.name = copy[name_at..][0..attribute.name.len];
                if (attribute.value.len == 0) continue;
                const value_at = @intFromPtr(attribute.value.ptr) - @intFromPtr(whole.ptr);
                attribute.value = copy[value_at..][0..attribute.value.len];
            }
        }
        tag.id = id;
        tag.lent_name = if (id != tag_name_intern.unknown_tag) tag_name_intern.tree_tag_names[id] else name;
        tag.is_end_tag = is_end_tag;
        tag.self_closing = self_closing;
        tag.self_closing_acknowledged = false;
        tag.had_duplicate_attribute = false;

        self.input.position = at;
        self.input.line = line;
        self.input.column = @intCast(@as(isize, @intCast(at)) - line_start);
        self.input.last_was_cr = false;
        if (count_fast_paths) self.fast_counts.tags += 1;
        if (is_end_tag) return Token{ .end_tag = tag };
        try self.keepLastStartTag();
        return Token{ .start_tag = tag };
    }

    /// The last start tag's name, for "an appropriate end tag token": its id, or for a name
    /// with none a copy in one buffer, reused.
    fn keepLastStartTag(self: *Tokenizer) !void {
        self.last_start_tag_id = self.tag.id;
        if (self.tag.id != tag_name_intern.unknown_tag) return;
        if (self.last_start_tag_name) |*name| {
            name.clear();
        } else {
            self.last_start_tag_name = infra.List(u8).init(self.allocator);
        }
        try self.last_start_tag_name.?.appendSlice(self.tag.getTagName());
    }

    /// §13.2.5.1 Data state
    fn dataState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('&')) {
            self.return_state = .data;
            self.state = .character_reference;
            return null;
        } else if (char.is('<')) {
            self.state = .tag_open;
            // A tag's "<" and its name's first letter (or "</" and it) in this step, not one
            // main-loop pass each (`tagAfterLessThan`).
            if (self.fast_paths) return try self.tagAfterLessThan();
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0x00 };
        } else if (char.isEof()) {
            // EOF in data state - return null to signal end of tokens
            // The main loop will handle this and return null to caller
            return null;
        } else {
            // "Anything else: Emit the current input character as a character token" - and
            // the plain characters after it, as one run (`textRun`).
            if (self.textRun(.{ .less_than = true, .ampersand = true })) |run| {
                if (count_fast_paths) self.fast_counts.data_run_bytes += run.len;
                return Token{ .text_run = .{ .data = run } };
            }
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// The current input character - consumed, not yet emitted - and the plain characters
    /// after it, as one text run (lane parse2 B1; see "Bulk runs" at the end of this file):
    /// a span of the input, valid until document.write() next inserts into the stream (the
    /// tree builder copies a run into its node before any script can run). Null, for the
    /// caller to emit the character alone, when no character after it goes in a run, or when
    /// the run cannot start at it:
    /// - A run never begins with whitespace. Most insertion modes treat a whitespace
    ///   character token apart from any other ("in head": insert it; "before head": ignore
    ///   it; "in body": insert it without clearing frameset-ok) and take a run for "anything
    ///   else" by its first character; indentation begun as a run popped the head and
    ///   cleared frameset-ok ahead of a <frameset>.
    /// - Its first character is the input's own bytes: not a U+FFFD the input stream made
    ///   for bad input, not the LF a CR became, not a lone surrogate (no UTF-8).
    /// What the run promises its consumers (tests/html/parse2_tokenizer_bulk_test.zig
    /// checks every run): no whitespace first, no NUL, no CR, valid UTF-8, and none of the
    /// characters its state switches on (`stops`).
    fn textRun(self: *Tokenizer, comptime stops: RunStops) ?[]const u8 {
        if (!self.fast_paths) return null;
        const cp = self.current_char.getCodepoint() orelse return null;
        switch (cp) {
            '\t', '\n', 0x0C, '\r', ' ' => return null,
            else => {},
        }
        const data = self.input.data;
        const position = self.input.position;
        var encoded: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cp, &encoded) catch return null;
        if (position < len or !std.mem.eql(u8, data[position - len .. position], encoded[0..len])) return null;
        const scan = scanRun(data, position, stops);
        if (scan.end == position) return null;
        self.takeRun(scan);
        return data[position - len .. scan.end];
    }

    /// The input after a run `scan` took: its position past the run, and the line and
    /// column consuming the run's characters one at a time leaves (an LF starts a line at
    /// column 1, every other character adds one). No CR is in a run, so the run's last
    /// character is no CR either.
    fn takeRun(self: *Tokenizer, scan: RunScan) void {
        self.input.position = scan.end;
        if (scan.lines == 0) {
            self.input.column += scan.tail;
        } else {
            self.input.line += scan.lines;
            self.input.column = 1 + scan.tail;
        }
        self.input.last_was_cr = false;
    }

    /// §13.2.5.2 RCDATA state
    fn rcdataState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('&')) {
            self.return_state = .rcdata;
            self.state = .character_reference;
            return null;
        } else if (char.is('<')) {
            self.state = .rcdata_less_than_sign;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            return Token.eof;
        } else {
            // The character, and the plain ones after it as one run (`textRun`).
            if (self.textRun(.{ .less_than = true, .ampersand = true })) |run| {
                if (count_fast_paths) self.fast_counts.raw_run_bytes += run.len;
                return Token{ .text_run = .{ .data = run } };
            }
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.3 RAWTEXT state
    fn rawtextState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('<')) {
            self.state = .rawtext_less_than_sign;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            return Token.eof;
        } else {
            // The character, and the plain ones after it as one run (`textRun`).
            if (self.textRun(.{ .less_than = true })) |run| {
                if (count_fast_paths) self.fast_counts.raw_run_bytes += run.len;
                return Token{ .text_run = .{ .data = run } };
            }
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.4 Script data state
    fn scriptDataState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('<')) {
            self.state = .script_data_less_than_sign;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            return Token.eof;
        } else {
            // The character, and the plain ones after it as one run (`textRun`).
            if (self.textRun(.{ .less_than = true })) |run| {
                if (count_fast_paths) self.fast_counts.raw_run_bytes += run.len;
                return Token{ .text_run = .{ .data = run } };
            }
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.5 PLAINTEXT state
    fn plaintextState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            return Token.eof;
        } else {
            // The character, and the plain ones after it as one run (`textRun`).
            if (self.textRun(.{})) |run| {
                if (count_fast_paths) self.fast_counts.raw_run_bytes += run.len;
                return Token{ .text_run = .{ .data = run } };
            }
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.6 Tag open state
    fn tagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('!')) {
            self.state = .markup_declaration_open;
            return null;
        } else if (char.is('/')) {
            self.state = .end_tag_open;
            return null;
        } else if (char.isAsciiAlpha()) {
            // The whole tag at once, when it is plain (`tagFast`).
            if (self.fast_paths) return try self.tagFast(false);
            self.current_token = Token{ .start_tag = self.newTag(false) };
            self.reconsume = true;
            self.state = .tag_name;
            return null;
        } else if (char.is('?')) {
            // "Set the temporary buffer to the empty string. Switch to the
            // processing instruction open state." (whatwg/html#12118, merged
            // 2026-06-25.) Chrome ships it from M150 (Blink's
            // HTMLProcessingInstruction; 123/123 on each wpt.fyi variant of
            // html5lib_*.html?file=processing-instructions). Firefox 158 and
            // Safari 27 still make the old bogus comment (40/123), with the
            // feature not implemented rather than rejected (Gecko bug
            // 2046367, WebKit bug 317651), so they do not count against it.
            self.temporary_buffer.clear();
            self.state = .processing_instruction_open;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_before_tag_name);
            try self.token_queue.append(Token.eof);
            return Token{ .character = '<' };
        } else {
            self.reportError(.invalid_first_character_of_tag_name);
            self.reconsume = true;
            self.state = .data;
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.7 End tag open state
    fn endTagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha()) {
            if (self.fast_paths) return try self.tagFast(true);
            self.current_token = Token{ .end_tag = self.newTag(true) };
            self.reconsume = true;
            self.state = .tag_name;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_end_tag_name);
            self.state = .data;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_before_tag_name);
            try self.token_queue.append(Token{ .character = '/' });
            try self.token_queue.append(Token.eof);
            return Token{ .character = '<' };
        } else {
            self.reportError(.invalid_first_character_of_tag_name);
            self.current_token = Token{ .comment = self.newComment() };
            self.reconsume = true;
            self.state = .bogus_comment;
            return null;
        }
    }

    /// The data state has consumed "<" and switched to the tag open state: when the next input
    /// character is an ASCII letter - or "/" and then one - consume them as the tag open and
    /// end tag open states would (an ASCII letter: no newline, nothing reported) and go
    /// straight to the tag fast path. Anything else, and the end of the readable input, is
    /// the tag open state's, in the next main-loop pass.
    fn tagAfterLessThan(self: *Tokenizer) !?Token {
        const data = self.input.data;
        const at = self.input.position;
        if (at >= data.len) return null;
        var is_end_tag = false;
        var letter_at = at;
        if (data[at] == '/') {
            if (at + 1 >= data.len) return null;
            is_end_tag = true;
            letter_at = at + 1;
        }
        const letter = data[letter_at];
        if (!std.ascii.isAlphabetic(letter)) return null;
        // Consumed: the input stream passes each on as it is.
        self.input.position = letter_at + 1;
        self.input.column += @intCast(letter_at + 1 - at);
        self.input.last_was_cr = false;
        self.current_char = .{ .codepoint = letter };
        return try self.tagFast(is_end_tag);
    }

    /// The tag fast path (lane parse2 B1): the rest of a tag whose name's first letter is the
    /// current input character, consumed and built at once - its name, its attributes with
    /// quoted or plain unquoted values, and ">" or "/>" - exactly as the tag name, attribute
    /// name, attribute value and self-closing start tag states build it one character at a
    /// time (HTML 13.2.5.8, 13.2.5.32-13.2.5.40). The emitted token, or null when it stopped
    /// before a character it does not take: one of those states would report a parse error
    /// for it (a NUL, a quote or "<" in a name, "=" first, a missing value or whitespace, an
    /// end tag's attribute), switch on it to a character reference ("&"), or hand it to the
    /// input stream apart (a CR, a control character, a non-ASCII character outside a quoted
    /// value), or the readable input ended. The tokenizer is then in the state that character
    /// is consumed in, with the token built up to it: the state machine goes on from there,
    /// so each parse error is still reported at its character, from its state.
    ///
    /// Blink's and WebKit's tokenizers keep one state per character but jump straight from
    /// one to the next (BEGIN_STATE / ADVANCE_TO, html_tokenizer.cc; HTMLTokenizer.cpp);
    /// Gecko's loops inside each state (nsHtml5Tokenizer stateLoop). This takes the common
    /// tag in one call instead of one main-loop pass and one dispatch per character.
    fn tagFast(self: *Tokenizer, is_end_tag: bool) !?Token {
        self.current_token = if (is_end_tag) Token{ .end_tag = self.newTag(true) } else Token{ .start_tag = self.newTag(false) };
        const tag = &self.tag;
        const data = self.input.data;
        var cursor: FastCursor = .{ .at = self.input.position, .line = self.input.line, .column = self.input.column };
        // The tag name state reconsumes the first letter: appended in lower case.
        try tag.tag_name.append(std.ascii.toLower(@intCast(self.current_char.getCodepoint().?)));
        // The rest of the name: up to whitespace, "/" or ">".
        try appendLowered(&tag.tag_name, cursor.takeName(data, .tag_name));
        if (cursor.at >= data.len) return self.leaveFast(cursor, .tag_name);
        switch (data[cursor.at]) {
            '\t', '\n', 0x0C, ' ' => {},
            '/', '>' => return try self.endFast(cursor, .before_attribute_name),
            else => return self.leaveFast(cursor, .tag_name),
        }
        while (true) {
            // Before attribute name: whitespace ignored.
            cursor.skipWhitespace(data);
            if (cursor.at >= data.len) return self.leaveFast(cursor, .before_attribute_name);
            switch (data[cursor.at]) {
                '/', '>' => return try self.endFast(cursor, .before_attribute_name),
                else => {},
            }
            // An end tag's attribute is a parse error, the state machine's.
            if (is_end_tag or !isPlainNameByte(data[cursor.at], .attribute_name) or data[cursor.at] == '=')
                return self.leaveFast(cursor, .before_attribute_name);
            // Attribute name state.
            try tag.startNewAttribute();
            try appendLoweredAttributeName(tag, cursor.takeName(data, .attribute_name));
            if (cursor.at >= data.len) return self.leaveFast(cursor, .attribute_name);
            switch (data[cursor.at]) {
                '\t', '\n', 0x0C, ' ' => {
                    // After attribute name.
                    cursor.skipWhitespace(data);
                    if (cursor.at >= data.len) return self.leaveFast(cursor, .after_attribute_name);
                    switch (data[cursor.at]) {
                        '=' => {},
                        '/', '>' => return try self.endFast(cursor, .after_attribute_name),
                        // Anything else starts a new attribute - the before attribute name
                        // state's step too.
                        else => continue,
                    }
                },
                '=' => {},
                // The attribute name state reconsumes "/" and ">" in the after attribute name
                // state.
                '/', '>' => return try self.endFast(cursor, .after_attribute_name),
                else => return self.leaveFast(cursor, .attribute_name),
            }
            // "=": before attribute value.
            cursor.step();
            cursor.skipWhitespace(data);
            if (cursor.at >= data.len) return self.leaveFast(cursor, .before_attribute_value);
            const quote = data[cursor.at];
            if (quote == '"' or quote == '\'') {
                cursor.step();
                const state: State = if (quote == '"') .attribute_value_double_quoted else .attribute_value_single_quoted;
                const scan = if (quote == '"')
                    scanRun(data, cursor.at, .{ .ampersand = true, .quote = '"' })
                else
                    scanRun(data, cursor.at, .{ .ampersand = true, .quote = '\'' });
                if (scan.end > cursor.at) {
                    try tag.appendSliceToAttributeValue(data[cursor.at..scan.end]);
                    if (count_fast_paths) self.fast_counts.attribute_value_bytes += scan.end - cursor.at;
                    cursor.take(scan);
                }
                if (cursor.at >= data.len or data[cursor.at] != quote) return self.leaveFast(cursor, state);
                cursor.step();
                // After attribute value (quoted): whitespace, "/" or ">", else a parse error.
                if (cursor.at >= data.len) return self.leaveFast(cursor, .after_attribute_value_quoted);
                switch (data[cursor.at]) {
                    '\t', '\n', 0x0C, ' ' => continue,
                    '/', '>' => return try self.endFast(cursor, .after_attribute_value_quoted),
                    else => return self.leaveFast(cursor, .after_attribute_value_quoted),
                }
            }
            if (quote == '>' or !isPlainNameByte(quote, .unquoted_value)) return self.leaveFast(cursor, .before_attribute_value);
            // Attribute value (unquoted).
            const start = cursor.at;
            while (cursor.at < data.len and isPlainNameByte(data[cursor.at], .unquoted_value)) cursor.step();
            try tag.appendSliceToAttributeValue(data[start..cursor.at]);
            if (count_fast_paths) self.fast_counts.attribute_value_bytes += cursor.at - start;
            if (cursor.at >= data.len) return self.leaveFast(cursor, .attribute_value_unquoted);
            switch (data[cursor.at]) {
                '\t', '\n', 0x0C, ' ' => continue,
                '>' => return try self.endFast(cursor, .attribute_value_unquoted),
                else => return self.leaveFast(cursor, .attribute_value_unquoted),
            }
        }
    }

    /// The tag fast path at "/" or ">" in `state`: ">" emits the tag, "/>" the tag with its
    /// self-closing flag set (the self-closing start tag state's ">"); a "/" before anything
    /// else is the state machine's (unexpected-solidus-in-tag).
    fn endFast(self: *Tokenizer, cursor: FastCursor, state: State) !?Token {
        const data = self.input.data;
        var at = cursor;
        if (data[at.at] == '/') {
            if (at.at + 1 >= data.len or data[at.at + 1] != '>') return self.leaveFast(cursor, state);
            at.step();
            self.tag.self_closing = true;
        }
        at.step();
        self.leaveAt(at);
        self.state = .data;
        if (count_fast_paths) self.fast_counts.tags += 1;
        return try self.emitCurrentTag();
    }

    /// The tag fast path stops before the character at `cursor`, in `state`.
    fn leaveFast(self: *Tokenizer, cursor: FastCursor, state: State) ?Token {
        self.leaveAt(cursor);
        self.state = state;
        return null;
    }

    fn leaveAt(self: *Tokenizer, cursor: FastCursor) void {
        // Every character the fast path takes is one the input stream passes on as it is,
        // none a CR: the line and column are the ones consuming them one at a time leaves,
        // and the current input character (a letter) already ended any CR's pairing.
        self.input.position = cursor.at;
        self.input.line = cursor.line;
        self.input.column = cursor.column;
    }

    /// §13.2.5.8 Tag name state
    fn tagNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_attribute_name;
            return null;
        } else if (char.is('/')) {
            self.state = .self_closing_start_tag;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentTag();
        } else if (char.isAsciiUpperAlpha()) {
            // Append lowercase version
            const lower = char.toLowercase().getCodepoint().?;
            try self.appendToCurrentTagName(@intCast(lower));
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentTagName(0xFFFD);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            const cp = char.getCodepoint().?;
            // "Anything else: append the current input character to the
            // current tag token's tag name" - and the plain ones after it,
            // which this state would append one by one (plainNameRun).
            if (cp < 0x80) {
                const run = self.plainNameRun(.tag_name);
                try self.tag.tag_name.append(@intCast(cp));
                try self.tag.tag_name.appendSlice(run);
                return null;
            }
            try self.appendToCurrentTagName(cp);
            return null;
        }
    }

    /// The input bytes after the current input character that the tag name
    /// or attribute name state would append one by one, unchanged, in its
    /// "anything else" branch - none it would switch on (whitespace, "/",
    /// ">", "=" and the quotes for an attribute name), lower-case, replace
    /// (NULL) or report (control characters: "control-character-in-input-
    /// stream"), and none a newline would normalize - consumed at once (lane
    /// parse1: one main-loop pass a name, not one a character; the attribute
    /// value states batch the same way, attributeValueRun). Every
    /// state a character goes through updates the input's position and
    /// column and forgets a preceding CR (lesson spec-compliance-a-fast-path-
    /// that-advances-the-input-must-clear-the-state-the-slow-path-keeps.md):
    /// so does this.
    fn plainNameRun(self: *Tokenizer, comptime kind: enum { tag_name, attribute_name }) []const u8 {
        if (!self.fast_paths) return &.{};
        const data = self.input.data;
        const start = self.input.position;
        var end = start;
        while (end < data.len) : (end += 1) {
            const byte = data[end];
            if (byte <= 0x20 or byte >= 0x7F or (byte >= 'A' and byte <= 'Z') or byte == '/' or byte == '>') break;
            if (kind == .attribute_name and (byte == '=' or byte == '"' or byte == '\'' or byte == '<')) break;
        }
        if (end == start) return &.{};
        self.input.position = end;
        self.input.column += @intCast(end - start);
        self.input.last_was_cr = false;
        return data[start..end];
    }

    /// §13.2.5.9 RCDATA less-than sign state
    fn rcdataLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('/')) {
            self.temporary_buffer.clear();
            self.state = .rcdata_end_tag_open;
            return null;
        } else {
            self.reconsume = true;
            self.state = .rcdata;
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.10 RCDATA end tag open state
    fn rcdataEndTagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha()) {
            self.current_token = Token{ .end_tag = self.newTag(true) };
            self.reconsume = true;
            self.state = .rcdata_end_tag_name;
            return null;
        } else {
            self.reconsume = true;
            self.state = .rcdata;
            try self.token_queue.append(Token{ .character = '/' });
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.11 RCDATA end tag name state
    fn rcdataEndTagNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            if (self.isAppropriateEndTag()) {
                self.state = .before_attribute_name;
                return null;
            }
        } else if (char.is('/')) {
            if (self.isAppropriateEndTag()) {
                self.state = .self_closing_start_tag;
                return null;
            }
        } else if (char.is('>')) {
            if (self.isAppropriateEndTag()) {
                self.state = .data;
                return try self.emitCurrentTag();
            }
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentTagName(lower);
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        } else if (char.isAsciiLowerAlpha()) {
            try self.appendToCurrentTagName(@intCast(char.getCodepoint().?));
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        }

        // Anything else
        // HTML Spec: Emit <, /, then temp buffer contents
        // Queue order matters: '/' must come BEFORE temp buffer
        self.reconsume = true;
        self.state = .rcdata;
        try self.token_queue.append(Token{ .character = '/' });
        try self.emitTemporaryBufferAsCharacters();
        return Token{ .character = '<' };
    }

    /// §13.2.5.12 RAWTEXT less-than sign state
    fn rawtextLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('/')) {
            self.temporary_buffer.clear();
            self.state = .rawtext_end_tag_open;
            return null;
        } else {
            self.reconsume = true;
            self.state = .rawtext;
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.13 RAWTEXT end tag open state
    fn rawtextEndTagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha()) {
            self.current_token = Token{ .end_tag = self.newTag(true) };
            self.reconsume = true;
            self.state = .rawtext_end_tag_name;
            return null;
        } else {
            self.reconsume = true;
            self.state = .rawtext;
            try self.token_queue.append(Token{ .character = '/' });
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.14 RAWTEXT end tag name state
    fn rawtextEndTagNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            if (self.isAppropriateEndTag()) {
                self.state = .before_attribute_name;
                return null;
            }
        } else if (char.is('/')) {
            if (self.isAppropriateEndTag()) {
                self.state = .self_closing_start_tag;
                return null;
            }
        } else if (char.is('>')) {
            if (self.isAppropriateEndTag()) {
                self.state = .data;
                return try self.emitCurrentTag();
            }
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentTagName(lower);
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        } else if (char.isAsciiLowerAlpha()) {
            try self.appendToCurrentTagName(@intCast(char.getCodepoint().?));
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        }

        // Anything else
        // HTML Spec: Emit <, /, then temp buffer contents
        // Queue order matters: '/' must come BEFORE temp buffer
        self.reconsume = true;
        self.state = .rawtext;
        try self.token_queue.append(Token{ .character = '/' });
        try self.emitTemporaryBufferAsCharacters();
        return Token{ .character = '<' };
    }

    /// §13.2.5.15 Script data less-than sign state
    fn scriptDataLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('/')) {
            self.temporary_buffer.clear();
            self.state = .script_data_end_tag_open;
            return null;
        } else if (char.is('!')) {
            self.state = .script_data_escape_start;
            try self.token_queue.append(Token{ .character = '!' });
            return Token{ .character = '<' };
        } else {
            self.reconsume = true;
            self.state = .script_data;
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.16 Script data end tag open state
    fn scriptDataEndTagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha()) {
            self.current_token = Token{ .end_tag = self.newTag(true) };
            self.reconsume = true;
            self.state = .script_data_end_tag_name;
            return null;
        } else {
            self.reconsume = true;
            self.state = .script_data;
            try self.token_queue.append(Token{ .character = '/' });
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.17 Script data end tag name state
    fn scriptDataEndTagNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            if (self.isAppropriateEndTag()) {
                self.state = .before_attribute_name;
                return null;
            }
        } else if (char.is('/')) {
            if (self.isAppropriateEndTag()) {
                self.state = .self_closing_start_tag;
                return null;
            }
        } else if (char.is('>')) {
            if (self.isAppropriateEndTag()) {
                self.state = .data;
                return try self.emitCurrentTag();
            }
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentTagName(lower);
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        } else if (char.isAsciiLowerAlpha()) {
            try self.appendToCurrentTagName(@intCast(char.getCodepoint().?));
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        }

        // Anything else
        // HTML Spec: Emit <, /, then temp buffer contents
        // Queue order matters: '/' must come BEFORE temp buffer
        self.reconsume = true;
        self.state = .script_data;
        try self.token_queue.append(Token{ .character = '/' });
        try self.emitTemporaryBufferAsCharacters();
        return Token{ .character = '<' };
    }

    /// §13.2.5.18 Script data escape start state
    fn scriptDataEscapeStartState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_escape_start_dash;
            return Token{ .character = '-' };
        } else {
            self.reconsume = true;
            self.state = .script_data;
            return null;
        }
    }

    /// §13.2.5.19 Script data escape start dash state
    fn scriptDataEscapeStartDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_escaped_dash_dash;
            return Token{ .character = '-' };
        } else {
            self.reconsume = true;
            self.state = .script_data;
            return null;
        }
    }

    /// §13.2.5.20 Script data escaped state
    fn scriptDataEscapedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_escaped_dash;
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_escaped_less_than_sign;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.21 Script data escaped dash state
    fn scriptDataEscapedDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_escaped_dash_dash;
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_escaped_less_than_sign;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            self.state = .script_data_escaped;
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            self.state = .script_data_escaped;
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.22 Script data escaped dash dash state
    fn scriptDataEscapedDashDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_escaped_less_than_sign;
            return null;
        } else if (char.is('>')) {
            self.state = .script_data;
            return Token{ .character = '>' };
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            self.state = .script_data_escaped;
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            self.state = .script_data_escaped;
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.23 Script data escaped less-than sign state
    fn scriptDataEscapedLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('/')) {
            self.temporary_buffer.clear();
            self.state = .script_data_escaped_end_tag_open;
            return null;
        } else if (char.isAsciiAlpha()) {
            self.temporary_buffer.clear();
            self.reconsume = true;
            self.state = .script_data_double_escape_start;
            return Token{ .character = '<' };
        } else {
            self.reconsume = true;
            self.state = .script_data_escaped;
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.24 Script data escaped end tag open state
    fn scriptDataEscapedEndTagOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha()) {
            self.current_token = Token{ .end_tag = self.newTag(true) };
            self.reconsume = true;
            self.state = .script_data_escaped_end_tag_name;
            return null;
        } else {
            self.reconsume = true;
            self.state = .script_data_escaped;
            try self.token_queue.append(Token{ .character = '/' });
            return Token{ .character = '<' };
        }
    }

    /// §13.2.5.25 Script data escaped end tag name state
    fn scriptDataEscapedEndTagNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            if (self.isAppropriateEndTag()) {
                self.state = .before_attribute_name;
                return null;
            }
        } else if (char.is('/')) {
            if (self.isAppropriateEndTag()) {
                self.state = .self_closing_start_tag;
                return null;
            }
        } else if (char.is('>')) {
            if (self.isAppropriateEndTag()) {
                self.state = .data;
                return try self.emitCurrentTag();
            }
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentTagName(lower);
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        } else if (char.isAsciiLowerAlpha()) {
            try self.appendToCurrentTagName(@intCast(char.getCodepoint().?));
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return null;
        }

        // Anything else
        // HTML Spec: Emit <, /, then temp buffer contents
        // Queue order matters: '/' must come BEFORE temp buffer
        self.reconsume = true;
        self.state = .script_data_escaped;
        try self.token_queue.append(Token{ .character = '/' });
        try self.emitTemporaryBufferAsCharacters();
        return Token{ .character = '<' };
    }

    /// §13.2.5.26 Script data double escape start state
    fn scriptDataDoubleEscapeStartState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace() or char.is('/') or char.is('>')) {
            if (self.temporaryBufferEquals("script")) {
                self.state = .script_data_double_escaped;
            } else {
                self.state = .script_data_escaped;
            }
            return Token{ .character = char.getCodepoint().? };
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.temporary_buffer.append(lower);
            return Token{ .character = char.getCodepoint().? };
        } else if (char.isAsciiLowerAlpha()) {
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return Token{ .character = char.getCodepoint().? };
        } else {
            self.reconsume = true;
            self.state = .script_data_escaped;
            return null;
        }
    }

    /// §13.2.5.27 Script data double escaped state
    fn scriptDataDoubleEscapedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_double_escaped_dash;
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_double_escaped_less_than_sign;
            return Token{ .character = '<' };
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.28 Script data double escaped dash state
    fn scriptDataDoubleEscapedDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .script_data_double_escaped_dash_dash;
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_double_escaped_less_than_sign;
            return Token{ .character = '<' };
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            self.state = .script_data_double_escaped;
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            self.state = .script_data_double_escaped;
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.29 Script data double escaped dash dash state
    fn scriptDataDoubleEscapedDashDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            return Token{ .character = '-' };
        } else if (char.is('<')) {
            self.state = .script_data_double_escaped_less_than_sign;
            return Token{ .character = '<' };
        } else if (char.is('>')) {
            self.state = .script_data;
            return Token{ .character = '>' };
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            self.state = .script_data_double_escaped;
            return Token{ .character = 0xFFFD };
        } else if (char.isEof()) {
            self.reportError(.eof_in_script_html_comment_like_text);
            return Token.eof;
        } else {
            self.state = .script_data_double_escaped;
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.30 Script data double escaped less-than sign state
    fn scriptDataDoubleEscapedLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('/')) {
            self.temporary_buffer.clear();
            self.state = .script_data_double_escape_end;
            return Token{ .character = '/' };
        } else {
            self.reconsume = true;
            self.state = .script_data_double_escaped;
            return null;
        }
    }

    /// §13.2.5.31 Script data double escape end state
    fn scriptDataDoubleEscapeEndState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace() or char.is('/') or char.is('>')) {
            if (self.temporaryBufferEquals("script")) {
                self.state = .script_data_escaped;
            } else {
                self.state = .script_data_double_escaped;
            }
            return Token{ .character = char.getCodepoint().? };
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.temporary_buffer.append(lower);
            return Token{ .character = char.getCodepoint().? };
        } else if (char.isAsciiLowerAlpha()) {
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            return Token{ .character = char.getCodepoint().? };
        } else {
            self.reconsume = true;
            self.state = .script_data_double_escaped;
            return null;
        }
    }

    /// §13.2.5.32 Before attribute name state
    fn beforeAttributeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('/') or char.is('>') or char.isEof()) {
            self.reconsume = true;
            self.state = .after_attribute_name;
            return null;
        } else if (char.is('=')) {
            self.reportError(.unexpected_equals_sign_before_attribute_name);
            try self.startNewAttribute();
            try self.appendToCurrentAttributeName(@intCast(char.getCodepoint().?));
            self.state = .attribute_name;
            return null;
        } else {
            try self.startNewAttribute();
            self.reconsume = true;
            self.state = .attribute_name;
            return null;
        }
    }

    /// §13.2.5.33 Attribute name state
    fn attributeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace() or char.is('/') or char.is('>') or char.isEof()) {
            self.reconsume = true;
            self.state = .after_attribute_name;
            return null;
        } else if (char.is('=')) {
            self.state = .before_attribute_value;
            return null;
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentAttributeName(lower);
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentAttributeName(0xFFFD);
            return null;
        } else if (char.is('"') or char.is('\'') or char.is('<')) {
            self.reportError(.unexpected_character_in_attribute_name);
            try self.appendToCurrentAttributeName(@intCast(char.getCodepoint().?));
            return null;
        } else {
            const cp = char.getCodepoint().?;
            // As the tag name state: the plain run after it at once.
            if (cp < 0x80 and self.tag.hasCurrentAttribute()) {
                const run = self.plainNameRun(.attribute_name);
                try self.tag.appendToAttributeName(@intCast(cp));
                try self.tag.appendSliceToAttributeName(run);
                return null;
            }
            try self.appendToCurrentAttributeName(cp);
            return null;
        }
    }

    /// §13.2.5.34 After attribute name state
    fn afterAttributeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('/')) {
            self.state = .self_closing_start_tag;
            return null;
        } else if (char.is('=')) {
            self.state = .before_attribute_value;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentTag();
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            try self.startNewAttribute();
            self.reconsume = true;
            self.state = .attribute_name;
            return null;
        }
    }

    /// §13.2.5.35 Before attribute value state
    fn beforeAttributeValueState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('"')) {
            self.state = .attribute_value_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.state = .attribute_value_single_quoted;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_attribute_value);
            self.state = .data;
            return try self.emitCurrentTag();
        } else {
            self.reconsume = true;
            self.state = .attribute_value_unquoted;
            return null;
        }
    }

    /// §13.2.5.36 Attribute value (double-quoted) state
    fn attributeValueDoubleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('"')) {
            self.state = .after_attribute_value_quoted;
            return null;
        } else if (char.is('&')) {
            self.return_state = .attribute_value_double_quoted;
            self.state = .character_reference;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentAttributeValue(0xFFFD);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            // "Anything else: Append the current input character to the current attribute's
            // value" - and the plain characters after it at once (`attributeValueRun`).
            try self.appendToCurrentAttributeValue(char.getCodepoint().?);
            try self.attributeValueRun('"');
            return null;
        }
    }

    /// §13.2.5.37 Attribute value (single-quoted) state
    fn attributeValueSingleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('\'')) {
            self.state = .after_attribute_value_quoted;
            return null;
        } else if (char.is('&')) {
            self.return_state = .attribute_value_single_quoted;
            self.state = .character_reference;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentAttributeValue(0xFFFD);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            // "Anything else: Append the current input character to the current attribute's
            // value" - and the plain characters after it at once (`attributeValueRun`).
            try self.appendToCurrentAttributeValue(char.getCodepoint().?);
            try self.attributeValueRun('\'');
            return null;
        }
    }

    /// §13.2.5.38 Attribute value (unquoted) state
    fn attributeValueUnquotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_attribute_name;
            return null;
        } else if (char.is('&')) {
            self.return_state = .attribute_value_unquoted;
            self.state = .character_reference;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentTag();
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentAttributeValue(0xFFFD);
            return null;
        } else if (char.is('"') or char.is('\'') or char.is('<') or char.is('=') or char.is('`')) {
            self.reportError(.unexpected_character_in_unquoted_attribute_value);
            try self.appendToCurrentAttributeValue(char.getCodepoint().?);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            try self.appendToCurrentAttributeValue(char.getCodepoint().?);
            return null;
        }
    }

    /// §13.2.5.39 After attribute value (quoted) state
    fn afterAttributeValueQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_attribute_name;
            return null;
        } else if (char.is('/')) {
            self.state = .self_closing_start_tag;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentTag();
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            self.reportError(.missing_whitespace_between_attributes);
            self.reconsume = true;
            self.state = .before_attribute_name;
            return null;
        }
    }

    /// §13.2.5.40 Self-closing start tag state
    fn selfClosingStartTagState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('>')) {
            self.setSelfClosingFlag();
            self.state = .data;
            return try self.emitCurrentTag();
        } else if (char.isEof()) {
            self.reportError(.eof_in_tag);
            return Token.eof;
        } else {
            self.reportError(.unexpected_solidus_in_tag);
            self.reconsume = true;
            self.state = .before_attribute_name;
            return null;
        }
    }

    /// §13.2.5.41 Bogus comment state
    fn bogusCommentState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentComment();
        } else if (char.isEof()) {
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentCommentData(0xFFFD);
            return null;
        } else {
            try self.appendToCurrentCommentData(char.getCodepoint().?);
            return null;
        }
    }

    /// §13.2.5.42 Markup declaration open state
    ///
    /// Per HTML spec: This state is entered after consuming "<!".
    /// We need to check for "--", "DOCTYPE", or "[CDATA[" starting from the
    /// CURRENT character (which was consumed by the main loop).
    fn markupDeclarationOpenState(self: *Tokenizer) !?Token {
        // The current character is the first char after "<!".
        // We need to check if current_char + next chars form the patterns.

        // Check for "--" (comment start)
        if (self.current_char.is('-')) {
            // Check if next char is also '-'
            if (self.peekNextChar().is('-')) {
                _ = self.consumeNextChar(); // Consume the second '-'
                self.current_token = Token{ .comment = self.newComment() };
                self.state = .comment_start;
                return null;
            }
        }

        // Check for "DOCTYPE" (current_char is 'D' or 'd')
        if (self.current_char.isAsciiAlpha()) {
            const cp = self.current_char.getCodepoint().?;
            const lower_cp: u8 = if (cp >= 'A' and cp <= 'Z') @intCast(cp + 0x20) else @intCast(cp);
            if (lower_cp == 'd') {
                // Check remaining "OCTYPE"
                if (self.inputMatchesAsciiCaseInsensitive("OCTYPE")) {
                    self.inputConsumeN(6);
                    self.state = .doctype;
                    return null;
                }
            }
        }

        // Check for "[CDATA[" (current_char is '[') - a case-sensitive match.
        if (self.current_char.is('[')) {
            if (self.inputMatchesCaseSensitive("CDATA[")) {
                self.inputConsumeN(6);
                // "If there is an adjusted current node and it is not an
                // element in the HTML namespace, then switch to the CDATA
                // section state."
                if (self.allow_cdata) {
                    self.state = .cdata_section;
                    return null;
                }
                // "Otherwise, this is a cdata-in-html-content parse error.
                // Create a comment token whose data is the "[CDATA[" string.
                // Switch to the bogus comment state."
                self.reportError(.cdata_in_html_content);
                self.current_token = Token{ .comment = self.newComment() };
                // Append "[CDATA[" to comment
                for ("[CDATA[") |c| {
                    try self.appendToCurrentCommentData(c);
                }
                self.state = .bogus_comment;
                return null;
            }
        }

        // Anything else: parse error, bogus comment
        self.reportError(.incorrectly_opened_comment);
        self.current_token = Token{ .comment = self.newComment() };
        self.state = .bogus_comment;
        // Don't consume - reconsume current char
        self.reconsume = true;
        return null;
    }

    /// §13.2.5.43 Comment start state
    fn commentStartState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .comment_start_dash;
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_closing_of_empty_comment);
            self.state = .data;
            return try self.emitCurrentComment();
        } else {
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.44 Comment start dash state
    fn commentStartDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .comment_end;
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_closing_of_empty_comment);
            self.state = .data;
            return try self.emitCurrentComment();
        } else if (char.isEof()) {
            self.reportError(.eof_in_comment);
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else {
            try self.appendToCurrentCommentData('-');
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.45 Comment state
    fn commentState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('<')) {
            try self.appendToCurrentCommentData('<');
            self.state = .comment_less_than_sign;
            return null;
        } else if (char.is('-')) {
            self.state = .comment_end_dash;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendToCurrentCommentData(0xFFFD);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_comment);
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else {
            try self.appendToCurrentCommentData(char.getCodepoint().?);
            return null;
        }
    }

    /// §13.2.5.46 Comment less-than sign state
    fn commentLessThanSignState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('!')) {
            try self.appendToCurrentCommentData('!');
            self.state = .comment_less_than_sign_bang;
            return null;
        } else if (char.is('<')) {
            try self.appendToCurrentCommentData('<');
            return null;
        } else {
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.47 Comment less-than sign bang state
    fn commentLessThanSignBangState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .comment_less_than_sign_bang_dash;
            return null;
        } else {
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.48 Comment less-than sign bang dash state
    fn commentLessThanSignBangDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .comment_less_than_sign_bang_dash_dash;
            return null;
        } else {
            self.reconsume = true;
            self.state = .comment_end_dash;
            return null;
        }
    }

    /// §13.2.5.49 Comment less-than sign bang dash dash state
    fn commentLessThanSignBangDashDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('>') or char.isEof()) {
            self.reconsume = true;
            self.state = .comment_end;
            return null;
        } else {
            self.reportError(.nested_comment);
            self.reconsume = true;
            self.state = .comment_end;
            return null;
        }
    }

    /// §13.2.5.50 Comment end dash state
    fn commentEndDashState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            self.state = .comment_end;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_comment);
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else {
            try self.appendToCurrentCommentData('-');
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.51 Comment end state
    fn commentEndState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentComment();
        } else if (char.is('!')) {
            self.state = .comment_end_bang;
            return null;
        } else if (char.is('-')) {
            try self.appendToCurrentCommentData('-');
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_comment);
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else {
            try self.appendToCurrentCommentData('-');
            try self.appendToCurrentCommentData('-');
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.52 Comment end bang state
    fn commentEndBangState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('-')) {
            try self.appendToCurrentCommentData('-');
            try self.appendToCurrentCommentData('-');
            try self.appendToCurrentCommentData('!');
            self.state = .comment_end_dash;
            return null;
        } else if (char.is('>')) {
            self.reportError(.incorrectly_closed_comment);
            self.state = .data;
            return try self.emitCurrentComment();
        } else if (char.isEof()) {
            self.reportError(.eof_in_comment);
            const comment = try self.emitCurrentComment();
            try self.token_queue.append(Token.eof);
            return comment;
        } else {
            try self.appendToCurrentCommentData('-');
            try self.appendToCurrentCommentData('-');
            try self.appendToCurrentCommentData('!');
            self.reconsume = true;
            self.state = .comment;
            return null;
        }
    }

    /// §13.2.5.53 DOCTYPE state
    fn doctypeState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_doctype_name;
            return null;
        } else if (char.is('>')) {
            self.reconsume = true;
            self.state = .before_doctype_name;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            const doctype = self.newDoctype();
            doctype.force_quirks = true;
            try self.token_queue.append(Token.eof);
            return Token{ .doctype = doctype };
        } else {
            self.reportError(.missing_whitespace_before_doctype_name);
            self.reconsume = true;
            self.state = .before_doctype_name;
            return null;
        }
    }

    /// §13.2.5.54 Before DOCTYPE name state
    fn beforeDoctypeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.isAsciiUpperAlpha()) {
            const doctype = self.newDoctype();
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try doctype.appendToName(lower);
            self.current_token = Token{ .doctype = doctype };
            self.state = .doctype_name;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            const doctype = self.newDoctype();
            try doctype.appendCodepointToName(0xFFFD);
            self.current_token = Token{ .doctype = doctype };
            self.state = .doctype_name;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_doctype_name);
            const doctype = self.newDoctype();
            doctype.force_quirks = true;
            self.state = .data;
            return Token{ .doctype = doctype };
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            const doctype = self.newDoctype();
            doctype.force_quirks = true;
            try self.token_queue.append(Token.eof);
            return Token{ .doctype = doctype };
        } else {
            const doctype = self.newDoctype();
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try doctype.appendToName(@intCast(cp));
            }
            self.current_token = Token{ .doctype = doctype };
            self.state = .doctype_name;
            return null;
        }
    }

    /// §13.2.5.55 DOCTYPE name state
    fn doctypeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .after_doctype_name;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isAsciiUpperAlpha()) {
            const lower: u8 = @intCast(char.getCodepoint().? + 0x20);
            try self.appendToCurrentDoctypeName(lower);
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendCodepointToCurrentDoctypeName(0xFFFD);
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try self.appendToCurrentDoctypeName(@intCast(cp));
            }
            return null;
        }
    }

    /// §13.2.5.56 After DOCTYPE name state
    fn afterDoctypeNameState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            // "If the six characters starting from the current input character
            // are an ASCII case-insensitive match for the word "PUBLIC", then
            // consume those characters and switch to the after DOCTYPE public
            // keyword state." Likewise "SYSTEM". The current input character
            // has been consumed already, so it is matched on its own and the
            // other five in the input after it. (Matching all six in the input
            // after it failed every keyword, and every DOCTYPE with a public
            // or system identifier went to the bogus DOCTYPE state, in quirks
            // mode.)
            const cp = char.getCodepoint() orelse 0;
            const lower: u21 = if (cp >= 'A' and cp <= 'Z') cp + 0x20 else cp;
            if (lower == 'p' and self.inputConsumeAsciiCaseInsensitive("UBLIC")) {
                self.state = .after_doctype_public_keyword;
                return null;
            }
            if (lower == 's' and self.inputConsumeAsciiCaseInsensitive("YSTEM")) {
                self.state = .after_doctype_system_keyword;
                return null;
            }

            self.reportError(.invalid_character_sequence_after_doctype_name);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.57 After DOCTYPE public keyword state
    fn afterDoctypePublicKeywordState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_doctype_public_identifier;
            return null;
        } else if (char.is('"')) {
            self.reportError(.missing_whitespace_after_doctype_public_keyword);
            self.startDoctypePublicIdentifier();
            self.state = .doctype_public_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.reportError(.missing_whitespace_after_doctype_public_keyword);
            self.startDoctypePublicIdentifier();
            self.state = .doctype_public_identifier_single_quoted;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.58 Before DOCTYPE public identifier state
    fn beforeDoctypePublicIdentifierState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('"')) {
            self.startDoctypePublicIdentifier();
            self.state = .doctype_public_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.startDoctypePublicIdentifier();
            self.state = .doctype_public_identifier_single_quoted;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.59 DOCTYPE public identifier (double-quoted) state
    fn doctypePublicIdentifierDoubleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('"')) {
            self.state = .after_doctype_public_identifier;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendCodepointToCurrentDoctypePublicIdentifier(0xFFFD);
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try self.appendToCurrentDoctypePublicIdentifier(@intCast(cp));
            }
            return null;
        }
    }

    /// §13.2.5.60 DOCTYPE public identifier (single-quoted) state
    fn doctypePublicIdentifierSingleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('\'')) {
            self.state = .after_doctype_public_identifier;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendCodepointToCurrentDoctypePublicIdentifier(0xFFFD);
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_doctype_public_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try self.appendToCurrentDoctypePublicIdentifier(@intCast(cp));
            }
            return null;
        }
    }

    /// §13.2.5.61 After DOCTYPE public identifier state
    fn afterDoctypePublicIdentifierState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .between_doctype_public_and_system_identifiers;
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.is('"')) {
            self.reportError(.missing_whitespace_between_doctype_public_and_system_identifiers);
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.reportError(.missing_whitespace_between_doctype_public_and_system_identifiers);
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_single_quoted;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.62 Between DOCTYPE public and system identifiers state
    fn betweenDoctypePublicAndSystemIdentifiersState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.is('"')) {
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_single_quoted;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.63 After DOCTYPE system keyword state
    fn afterDoctypeSystemKeywordState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            self.state = .before_doctype_system_identifier;
            return null;
        } else if (char.is('"')) {
            self.reportError(.missing_whitespace_after_doctype_system_keyword);
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.reportError(.missing_whitespace_after_doctype_system_keyword);
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_single_quoted;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.64 Before DOCTYPE system identifier state
    fn beforeDoctypeSystemIdentifierState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('"')) {
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_double_quoted;
            return null;
        } else if (char.is('\'')) {
            self.startDoctypeSystemIdentifier();
            self.state = .doctype_system_identifier_single_quoted;
            return null;
        } else if (char.is('>')) {
            self.reportError(.missing_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.missing_quote_before_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.65 DOCTYPE system identifier (double-quoted) state
    fn doctypeSystemIdentifierDoubleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('"')) {
            self.state = .after_doctype_system_identifier;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendCodepointToCurrentDoctypeSystemIdentifier(0xFFFD);
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try self.appendToCurrentDoctypeSystemIdentifier(@intCast(cp));
            }
            return null;
        }
    }

    /// §13.2.5.66 DOCTYPE system identifier (single-quoted) state
    fn doctypeSystemIdentifierSingleQuotedState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('\'')) {
            self.state = .after_doctype_system_identifier;
            return null;
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            try self.appendCodepointToCurrentDoctypeSystemIdentifier(0xFFFD);
            return null;
        } else if (char.is('>')) {
            self.reportError(.abrupt_doctype_system_identifier);
            self.setDoctypeForceQuirks();
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            const cp = char.getCodepoint().?;
            if (cp <= 0xFF) {
                try self.appendToCurrentDoctypeSystemIdentifier(@intCast(cp));
            }
            return null;
        }
    }

    /// §13.2.5.67 After DOCTYPE system identifier state
    fn afterDoctypeSystemIdentifierState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isHtmlWhitespace()) {
            // Ignore
            return null;
        } else if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.isEof()) {
            self.reportError(.eof_in_doctype);
            self.setDoctypeForceQuirks();
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            self.reportError(.unexpected_character_after_doctype_system_identifier);
            self.reconsume = true;
            self.state = .bogus_doctype;
            return null;
        }
    }

    /// §13.2.5.68 Bogus DOCTYPE state
    fn bogusDoctypeState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is('>')) {
            self.state = .data;
            return try self.emitCurrentDoctype();
        } else if (char.is(0x00)) {
            self.reportError(.unexpected_null_character);
            // Ignore
            return null;
        } else if (char.isEof()) {
            const doctype = try self.emitCurrentDoctype();
            try self.token_queue.append(Token.eof);
            return doctype;
        } else {
            // Ignore
            return null;
        }
    }

    /// §13.2.5.69 CDATA section state
    fn cdataSectionState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is(']')) {
            self.state = .cdata_section_bracket;
            return null;
        } else if (char.isEof()) {
            self.reportError(.eof_in_cdata);
            return Token.eof;
        } else {
            return Token{ .character = char.getCodepoint().? };
        }
    }

    /// §13.2.5.70 CDATA section bracket state
    fn cdataSectionBracketState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is(']')) {
            self.state = .cdata_section_end;
            return null;
        } else {
            self.reconsume = true;
            self.state = .cdata_section;
            return Token{ .character = ']' };
        }
    }

    /// §13.2.5.71 CDATA section end state
    fn cdataSectionEndState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.is(']')) {
            return Token{ .character = ']' };
        } else if (char.is('>')) {
            self.state = .data;
            return null;
        } else {
            self.reconsume = true;
            self.state = .cdata_section;
            try self.token_queue.append(Token{ .character = ']' });
            return Token{ .character = ']' };
        }
    }

    /// §13.2.5.72 Processing instruction open state
    ///
    /// Reached from the tag open state's "?", with the temporary buffer
    /// empty. Every branch consumes; none emits a token but the end of file.
    fn processingInstructionOpenState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlpha() or char.is('_')) {
            // "Reconsume in the processing instruction target state."
            self.reconsume = true;
            self.state = .processing_instruction_target;
            return null;
        } else if (char.isEof()) {
            // "This is an eof-in-processing-instruction parse error. Emit an
            // end-of-file token." Nothing was emitted for "<?".
            self.reportError(.eof_in_processing_instruction);
            return Token.eof;
        } else {
            // "This is an invalid-first-character-of-processing-instruction-
            // target parse error. Convert the temporary buffer to a comment.
            // Reconsume in the bogus comment state."
            self.reportError(.invalid_first_character_of_processing_instruction_target);
            try self.convertTemporaryBufferToComment();
            self.reconsume = true;
            self.state = .bogus_comment;
            return null;
        }
    }

    /// §13.2.5.73 Processing instruction target state
    fn processingInstructionTargetState(self: *Tokenizer) !?Token {
        const char = self.current_char;
        const cp = char.getCodepoint() orelse {
            // EOF: "This is an eof-in-processing-instruction parse error.
            // Emit an end-of-file token."
            self.reportError(.eof_in_processing_instruction);
            return Token.eof;
        };

        switch (cp) {
            '\t', '\n', 0x0C, ' ', '?', '>' => {
                // "Let target be the concatenation of the code points in the
                // temporary buffer."
                const target = self.temporary_buffer.toSlice();
                // "If target is an ASCII case-insensitive match for "xml" or
                // "xml-stylesheet"": a disallowed-processing-instruction-target
                // parse error; convert the temporary buffer to a comment and
                // reconsume in the bogus comment state.
                if (std.ascii.eqlIgnoreCase(target, "xml") or std.ascii.eqlIgnoreCase(target, "xml-stylesheet")) {
                    self.reportError(.disallowed_processing_instruction_target);
                    try self.convertTemporaryBufferToComment();
                    self.reconsume = true;
                    self.state = .bogus_comment;
                    return null;
                }
                // "Otherwise: Create a processing instruction token whose
                // target is target and data is the empty string. Reconsume in
                // the after processing instruction target state."
                try self.processing_instruction.reset(target);
                self.current_token = Token{ .processing_instruction = &self.processing_instruction };
                self.reconsume = true;
                self.state = .after_processing_instruction_target;
                return null;
            },
            'a'...'z', 'A'...'Z', '0'...'9', '-', '_' => {
                // "Append the current input character to the temporary buffer."
                try self.temporary_buffer.append(@intCast(cp));
                return null;
            },
            else => {
                // "This is an invalid-processing-instruction-target parse
                // error. Convert the temporary buffer to a comment. Reconsume
                // in the bogus comment state."
                self.reportError(.invalid_processing_instruction_target);
                try self.convertTemporaryBufferToComment();
                self.reconsume = true;
                self.state = .bogus_comment;
                return null;
            },
        }
    }

    /// §13.2.5.74 After processing instruction target state
    fn afterProcessingInstructionTargetState(self: *Tokenizer) !?Token {
        // "U+0009 CHARACTER TABULATION (tab), U+000A LINE FEED (LF), U+000C
        // FORM FEED (FF), U+0020 SPACE: Ignore the character."
        if (self.current_char.isHtmlWhitespace()) return null;
        // "Anything else: Reconsume in the processing instruction data state"
        // - EOF included, which that state reports.
        self.reconsume = true;
        self.state = .processing_instruction_data;
        return null;
    }

    /// §13.2.5.75 Processing instruction data state
    fn processingInstructionDataState(self: *Tokenizer) !?Token {
        const char = self.current_char;
        const cp = char.getCodepoint() orelse return self.eofInProcessingInstruction();
        switch (cp) {
            '?' => {
                self.state = .processing_instruction_questionable;
                return null;
            },
            '>' => {
                // "Switch to the data state. Emit the current processing
                // instruction token."
                self.state = .data;
                return self.emitCurrentProcessingInstruction();
            },
            else => {
                // "Append the current input character to the current
                // processing instruction token's data."
                try self.appendToCurrentProcessingInstructionData(cp);
                return null;
            },
        }
    }

    /// §13.2.5.76 Processing instruction questionable state
    fn processingInstructionQuestionableState(self: *Tokenizer) !?Token {
        const char = self.current_char;
        if (char.is('>')) {
            // "Switch to the data state. Emit the current processing
            // instruction token."
            self.state = .data;
            return self.emitCurrentProcessingInstruction();
        }
        if (char.isEof()) return self.eofInProcessingInstruction();
        // "Append U+003F (?) to the current processing instruction token's
        // data. Reconsume in the processing instruction data state."
        try self.appendToCurrentProcessingInstructionData('?');
        self.reconsume = true;
        self.state = .processing_instruction_data;
        return null;
    }

    /// EOF in the processing instruction data and questionable states: "This
    /// is an eof-in-processing-instruction parse error. Emit an end-of-file
    /// token." The current processing instruction token is never emitted
    /// ("Such processing instructions are ignored").
    fn eofInProcessingInstruction(self: *Tokenizer) Token {
        self.reportError(.eof_in_processing_instruction);
        self.current_token = null;
        return Token.eof;
    }

    /// "Convert the temporary buffer to a comment": create a comment token
    /// whose data is "?" followed by the code points in the temporary buffer.
    /// The bogus comment state, which the caller reconsumes in, continues it.
    fn convertTemporaryBufferToComment(self: *Tokenizer) !void {
        self.comment.reset();
        try self.comment.data.append('?');
        try self.comment.data.appendSlice(self.temporary_buffer.toSlice());
        self.current_token = Token{ .comment = &self.comment };
    }

    fn appendToCurrentProcessingInstructionData(self: *Tokenizer, cp: u21) !void {
        if (self.current_token) |token| switch (token) {
            .processing_instruction => try self.processing_instruction.appendCodepointToData(cp),
            else => {},
        };
    }

    fn emitCurrentProcessingInstruction(self: *Tokenizer) ?Token {
        const token = self.current_token orelse return null;
        self.current_token = null;
        return token;
    }

    /// §13.2.5.77 Character reference state
    fn characterReferenceState(self: *Tokenizer) !?Token {
        self.temporary_buffer.clear();
        try self.temporary_buffer.append('&');

        const char = self.current_char;

        if (char.isAsciiAlphanumeric()) {
            self.reconsume = true;
            self.state = .named_character_reference;
            return null;
        } else if (char.is('#')) {
            try self.temporary_buffer.append('#');
            self.state = .numeric_character_reference;
            return null;
        } else {
            try self.flushCodePointsAsCharacterReference();
            self.reconsume = true;
            self.state = self.return_state;
            return null;
        }
    }

    /// §13.2.5.78 Named character reference state
    ///
    /// "Consume the maximum number of characters possible, where the consumed
    /// characters are one of the identifiers in the named character references
    /// table. Append each character to the temporary buffer when it's
    /// consumed."
    ///
    /// The input is read ahead as far as a name can go - ASCII alphanumerics,
    /// up to and including a ";" - and the longest identifier among the
    /// prefixes of that run is what this state consumes. What it read beyond
    /// that was never consumed: it is handed on to the state that would have
    /// read it (`handOnReadAhead`). Reading ahead used to CONSUME the whole
    /// run, and only an attribute value got back what the name did not use:
    /// in text "x &c y" read "x & y", "AT&T" read "AT&", "&notit;" read "¬".
    fn namedCharacterReferenceState(self: *Tokenizer) !?Token {
        // The run: the current input character (the character reference state
        // reconsumed it - an ASCII alphanumeric) and the name characters after
        // it. One more than the longest identifier is enough to know the rest
        // of a longer run is no part of any name.
        var run: [max_character_reference_name_len + 1]u8 = undefined;
        run[0] = @intCast(self.current_char.getCodepoint().?);
        var run_len: usize = 1;
        // Each is one ASCII byte the input stream passes on as it is (no CR, no LF, nothing it
        // reports): read straight from the input, as consuming them one by one would (lane
        // parse2 - a peek and a consume each cost about 1.6 k instructions per reference).
        const data = self.input.data;
        const start = self.input.position;
        var at = start;
        while (run_len < run.len and run[run_len - 1] != ';' and at < data.len) : (at += 1) {
            const next = data[at];
            if (!(std.ascii.isAlphanumeric(next) or next == ';')) break;
            run[run_len] = next;
            run_len += 1;
        }
        if (at > start) {
            self.input.position = at;
            self.input.column += @intCast(at - start);
            self.input.last_was_cr = false;
        }
        const read = run[0..run_len];

        const result = entities.lookup(read);
        const entity = result.entity orelse {
            // "Otherwise: Flush code points consumed as a character reference.
            // Switch to the ambiguous ampersand state." Nothing after the "&"
            // was consumed: the ambiguous ampersand state reads the run.
            try self.flushCodePointsAsCharacterReference();
            return try self.handOnReadAhead(.ambiguous_ampersand, read);
        };
        const name = read[0..result.consumed];
        const rest = read[result.consumed..];
        try self.temporary_buffer.appendSlice(name);
        const last_matched_is_semicolon = name[name.len - 1] == ';';

        // "If the character reference was consumed as part of an attribute,
        // and the last character matched is not a U+003B SEMICOLON character
        // (;), and the next input character is either a U+003D EQUALS SIGN
        // character (=) or an ASCII alphanumeric, then, for historical
        // reasons, flush code points consumed as a character reference and
        // switch to the return state." The next input character is the first
        // one read past the name, if any was.
        if (!last_matched_is_semicolon and self.isConsumedAsPartOfAttribute()) {
            const next_is_alphanumeric_or_equals = if (rest.len > 0)
                std.ascii.isAlphanumeric(rest[0])
            else blk: {
                const next = self.peekNextChar();
                break :blk next.is('=') or next.isAsciiAlphanumeric();
            };
            if (next_is_alphanumeric_or_equals) {
                try self.flushCodePointsAsCharacterReference();
                return try self.handOnReadAhead(self.return_state, rest);
            }
        }

        // "Otherwise: 1. If the last character matched is not a U+003B
        // SEMICOLON character (;), then this is a
        // missing-semicolon-after-character-reference parse error. 2. Set the
        // temporary buffer to the empty string. Append one or two characters
        // corresponding to the character reference name ... 3. Flush code
        // points consumed as a character reference. Switch to the return
        // state." Every code point: some references are two.
        if (!last_matched_is_semicolon) self.reportError(.missing_semicolon_after_character_reference);
        self.temporary_buffer.clear();
        for (entity.codepoints) |cp| {
            if (self.isConsumedAsPartOfAttribute()) {
                try self.appendToCurrentAttributeValue(cp);
            } else {
                try self.token_queue.append(Token{ .character = cp });
            }
        }
        return try self.handOnReadAhead(self.return_state, rest);
    }

    /// Hand `chars` - characters the named character reference state read
    /// ahead and did not consume: ASCII alphanumerics, at most a last ";" - to
    /// `state`, the ambiguous ampersand state or the return state, as that
    /// state would have consumed them: each one is a character of the text,
    /// or of the attribute value (a ";" the ambiguous ampersand state sees is
    /// an unknown-named-character-reference parse error first, and it
    /// reconsumes it in the return state). Then the tokenizer is in the state
    /// the next input character goes to.
    fn handOnReadAhead(self: *Tokenizer, state: State, chars: []const u8) !?Token {
        for (chars) |c| {
            if (c == ';' and state == .ambiguous_ampersand) self.reportError(.unknown_named_character_reference);
            if (self.isConsumedAsPartOfAttribute()) {
                try self.appendToCurrentAttributeValue(c);
            } else {
                try self.token_queue.append(Token{ .character = c });
            }
        }
        // The ambiguous ampersand state keeps reading alphanumerics; anything
        // else it reconsumes in the return state.
        const keeps_reading = state == .ambiguous_ampersand and
            (chars.len == 0 or chars[chars.len - 1] != ';') and
            self.peekNextChar().isAsciiAlphanumeric();
        self.state = if (keeps_reading) .ambiguous_ampersand else self.return_state;
        return null;
    }

    /// §13.2.5.79 Ambiguous ampersand state
    fn ambiguousAmpersandState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiAlphanumeric()) {
            if (self.isConsumedAsPartOfAttribute()) {
                try self.appendToCurrentAttributeValue(char.getCodepoint().?);
            } else {
                return Token{ .character = char.getCodepoint().? };
            }
            return null;
        } else if (char.is(';')) {
            self.reportError(.unknown_named_character_reference);
            self.reconsume = true;
            self.state = self.return_state;
            return null;
        } else {
            self.reconsume = true;
            self.state = self.return_state;
            return null;
        }
    }

    /// §13.2.5.80 Numeric character reference state
    fn numericCharacterReferenceState(self: *Tokenizer) !?Token {
        self.character_reference_code = 0;

        const char = self.current_char;

        if (char.is('x') or char.is('X')) {
            try self.temporary_buffer.append(@intCast(char.getCodepoint().?));
            self.state = .hexadecimal_character_reference_start;
            return null;
        } else {
            self.reconsume = true;
            self.state = .decimal_character_reference_start;
            return null;
        }
    }

    /// §13.2.5.81 Hexadecimal character reference start state
    fn hexadecimalCharacterReferenceStartState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiHexDigit()) {
            self.reconsume = true;
            self.state = .hexadecimal_character_reference;
            return null;
        } else {
            self.reportError(.absence_of_digits_in_numeric_character_reference);
            try self.flushCodePointsAsCharacterReference();
            self.reconsume = true;
            self.state = self.return_state;
            return null;
        }
    }

    /// Decimal character reference start state - Crane's own: the ASCII digit
    /// and "anything else" branches of the numeric character reference state
    /// (13.2.5.80).
    fn decimalCharacterReferenceStartState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiDigit()) {
            self.reconsume = true;
            self.state = .decimal_character_reference;
            return null;
        } else {
            self.reportError(.absence_of_digits_in_numeric_character_reference);
            try self.flushCodePointsAsCharacterReference();
            self.reconsume = true;
            self.state = self.return_state;
            return null;
        }
    }

    /// §13.2.5.82 Hexadecimal character reference state
    fn hexadecimalCharacterReferenceState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiDigit()) {
            self.character_reference_code *|= 16;
            self.character_reference_code +|= @intCast(char.getCodepoint().? - 0x30);
            return null;
        } else if (char.isAsciiUpperHexDigit()) {
            self.character_reference_code *|= 16;
            self.character_reference_code +|= @intCast(char.getCodepoint().? - 0x37);
            return null;
        } else if (char.isAsciiLowerHexDigit()) {
            self.character_reference_code *|= 16;
            self.character_reference_code +|= @intCast(char.getCodepoint().? - 0x57);
            return null;
        } else if (char.is(';')) {
            // "Switch to the numeric character reference end state" - which
            // consumes nothing, so its steps run now.
            return try self.numericCharacterReferenceEnd();
        } else {
            self.reportError(.missing_semicolon_after_character_reference);
            // "Reconsume in the numeric character reference end state": it
            // consumes nothing either, so the return state reconsumes this
            // character after it.
            self.reconsume = true;
            return try self.numericCharacterReferenceEnd();
        }
    }

    /// §13.2.5.83 Decimal character reference state
    fn decimalCharacterReferenceState(self: *Tokenizer) !?Token {
        const char = self.current_char;

        if (char.isAsciiDigit()) {
            self.character_reference_code *|= 10;
            self.character_reference_code +|= @intCast(char.getCodepoint().? - 0x30);
            return null;
        } else if (char.is(';')) {
            // "Switch to the numeric character reference end state" - which
            // consumes nothing, so its steps run now.
            return try self.numericCharacterReferenceEnd();
        } else {
            self.reportError(.missing_semicolon_after_character_reference);
            // "Reconsume in the numeric character reference end state": it
            // consumes nothing either, so the return state reconsumes this
            // character after it.
            self.reconsume = true;
            return try self.numericCharacterReferenceEnd();
        }
    }

    /// §13.2.5.84 Numeric character reference end state
    ///
    /// The state consumes no input character: the states that switch to it run
    /// its steps directly (`numericCharacterReferenceEnd`), so the character
    /// after the reference - the one after ";", or the one that ended the
    /// digits - is the return state's. Running it as an ordinary state
    /// consumed one character to run it and dropped it ("&#65;x" read "A").
    fn numericCharacterReferenceEndState(self: *Tokenizer) !?Token {
        self.reconsume = true;
        return self.numericCharacterReferenceEnd();
    }

    /// The numeric character reference end state's steps.
    fn numericCharacterReferenceEnd(self: *Tokenizer) !?Token {
        var code = self.character_reference_code;

        // Apply replacements per spec
        if (code == 0) {
            self.reportError(.null_character_reference);
            code = 0xFFFD;
        } else if (code > 0x10FFFF) {
            self.reportError(.character_reference_outside_unicode_range);
            code = 0xFFFD;
        } else if (code >= 0xD800 and code <= 0xDFFF) {
            self.reportError(.surrogate_character_reference);
            code = 0xFFFD;
        } else if ((code >= 0xFDD0 and code <= 0xFDEF) or
            (code & 0xFFFF == 0xFFFE) or (code & 0xFFFF == 0xFFFF))
        {
            self.reportError(.noncharacter_character_reference);
            // Keep the code
        } else if ((code >= 0x01 and code <= 0x08) or
            code == 0x0B or
            (code >= 0x0D and code <= 0x1F) or
            (code >= 0x7F and code <= 0x9F))
        {
            self.reportError(.control_character_reference);
            // Apply C1 control character replacements
            code = switch (code) {
                0x80 => 0x20AC, // EURO SIGN
                0x82 => 0x201A, // SINGLE LOW-9 QUOTATION MARK
                0x83 => 0x0192, // LATIN SMALL LETTER F WITH HOOK
                0x84 => 0x201E, // DOUBLE LOW-9 QUOTATION MARK
                0x85 => 0x2026, // HORIZONTAL ELLIPSIS
                0x86 => 0x2020, // DAGGER
                0x87 => 0x2021, // DOUBLE DAGGER
                0x88 => 0x02C6, // MODIFIER LETTER CIRCUMFLEX ACCENT
                0x89 => 0x2030, // PER MILLE SIGN
                0x8A => 0x0160, // LATIN CAPITAL LETTER S WITH CARON
                0x8B => 0x2039, // SINGLE LEFT-POINTING ANGLE QUOTATION MARK
                0x8C => 0x0152, // LATIN CAPITAL LIGATURE OE
                0x8E => 0x017D, // LATIN CAPITAL LETTER Z WITH CARON
                0x91 => 0x2018, // LEFT SINGLE QUOTATION MARK
                0x92 => 0x2019, // RIGHT SINGLE QUOTATION MARK
                0x93 => 0x201C, // LEFT DOUBLE QUOTATION MARK
                0x94 => 0x201D, // RIGHT DOUBLE QUOTATION MARK
                0x95 => 0x2022, // BULLET
                0x96 => 0x2013, // EN DASH
                0x97 => 0x2014, // EM DASH
                0x98 => 0x02DC, // SMALL TILDE
                0x99 => 0x2122, // TRADE MARK SIGN
                0x9A => 0x0161, // LATIN SMALL LETTER S WITH CARON
                0x9B => 0x203A, // SINGLE RIGHT-POINTING ANGLE QUOTATION MARK
                0x9C => 0x0153, // LATIN SMALL LIGATURE OE
                0x9E => 0x017E, // LATIN SMALL LETTER Z WITH CARON
                0x9F => 0x0178, // LATIN CAPITAL LETTER Y WITH DIAERESIS
                else => code,
            };
        }

        // Emit or append
        self.temporary_buffer.clear();
        // Encode as UTF-8 in temporary buffer conceptually, but we just emit directly
        if (self.isConsumedAsPartOfAttribute()) {
            try self.appendToCurrentAttributeValue(@intCast(code));
        } else {
            self.state = self.return_state;
            return Token{ .character = @intCast(code) };
        }

        self.state = self.return_state;
        return null;
    }

    // =========================================================================
    // Helper functions
    // =========================================================================

    /// Check if current end tag is appropriate.
    fn isAppropriateEndTag(self: *Tokenizer) bool {
        const id = self.last_start_tag_id orelse return false;
        const last_name = if (id != tag_name_intern.unknown_tag)
            tag_name_intern.tree_tag_names[id]
        else if (self.last_start_tag_name) |*name| name.toSlice() else return false;
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .end_tag => &self.tag,
                else => return false,
            };
            return std.mem.eql(u8, tag.getTagName(), last_name);
        }
        return false;
    }

    /// Check if character reference is consumed as part of an attribute.
    fn isConsumedAsPartOfAttribute(self: *Tokenizer) bool {
        return self.return_state == .attribute_value_double_quoted or
            self.return_state == .attribute_value_single_quoted or
            self.return_state == .attribute_value_unquoted;
    }

    /// Check if temporary buffer equals a string.
    fn temporaryBufferEquals(self: *Tokenizer, expected: []const u8) bool {
        return std.mem.eql(u8, self.temporary_buffer.toSlice(), expected);
    }

    /// Emit temporary buffer contents as character tokens.
    fn emitTemporaryBufferAsCharacters(self: *Tokenizer) !void {
        const slice = self.temporary_buffer.toSlice();
        for (slice) |c| {
            try self.token_queue.append(Token{ .character = c });
        }
    }

    /// Flush code points consumed as character reference.
    fn flushCodePointsAsCharacterReference(self: *Tokenizer) !void {
        const slice = self.temporary_buffer.toSlice();
        for (slice) |c| {
            if (self.isConsumedAsPartOfAttribute()) {
                try self.appendToCurrentAttributeValue(c);
            } else {
                try self.token_queue.append(Token{ .character = c });
            }
        }
    }

    /// Append to current tag name.
    fn appendToCurrentTagName(self: *Tokenizer, cp: u21) !void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            try tag.appendCodepointToTagName(cp);
        }
    }

    /// Start a new attribute in current tag.
    fn startNewAttribute(self: *Tokenizer) !void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            try tag.startNewAttribute();
        }
    }

    /// Append to current attribute name.
    fn appendToCurrentAttributeName(self: *Tokenizer, cp: u21) !void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            try tag.appendCodepointToAttributeName(cp);
        }
    }

    /// Append to current attribute value.
    fn appendToCurrentAttributeValue(self: *Tokenizer, cp: u21) !void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            try tag.appendCodepointToAttributeValue(cp);
        }
    }

    /// Batch append to current attribute value (more efficient for ASCII runs).
    fn appendSliceToCurrentAttributeValue(self: *Tokenizer, slice: []const u8) !void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            try tag.appendSliceToAttributeValue(slice);
        }
    }

    /// The plain characters after the one just appended to a quoted attribute value, appended
    /// at once (lane parse2 B1; "Bulk runs" at the end of this file): up to the quote, a "&",
    /// or a character the per-character path treats apart. Not after a CR: an LF next to it
    /// is that CR's (CRLF is one newline), for the input stream to drop.
    fn attributeValueRun(self: *Tokenizer, comptime quote: u8) !void {
        if (!self.fast_paths or self.input.last_was_cr) return;
        const start = self.input.position;
        const scan = scanRun(self.input.data, start, .{ .ampersand = true, .quote = quote });
        if (scan.end == start) return;
        try self.appendSliceToCurrentAttributeValue(self.input.data[start..scan.end]);
        self.takeRun(scan);
        if (count_fast_paths) self.fast_counts.attribute_value_bytes += scan.end - start;
    }

    /// Set self-closing flag on current tag.
    fn setSelfClosingFlag(self: *Tokenizer) void {
        if (self.current_token) |*token| {
            const tag = switch (token.*) {
                .start_tag, .end_tag => &self.tag,
                else => return,
            };
            tag.self_closing = true;
        }
    }

    /// Emit current tag token.
    fn emitCurrentTag(self: *Tokenizer) !Token {
        if (self.current_token) |token| {
            switch (token) {
                .start_tag, .end_tag => self.tag.id = tokenTagId(self.tag.tag_name.toSlice()),
                else => {},
            }
            // Finish any pending attribute
            switch (token) {
                .start_tag => {
                    try self.tag.finishCurrentAttribute();
                    try self.keepLastStartTag();
                },
                .end_tag => try self.tag.finishCurrentAttribute(),
                else => {},
            }
            self.current_token = null;
            return token;
        }
        return Token.eof;
    }

    /// Append to current comment data.
    fn appendToCurrentCommentData(self: *Tokenizer, cp: u21) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .comment => {
                    try self.comment.appendCodepointToData(cp);
                },
                else => {},
            }
        }
    }

    /// Emit current comment token.
    fn emitCurrentComment(self: *Tokenizer) !Token {
        if (self.current_token) |token| {
            self.current_token = null;
            return token;
        }
        return Token.eof;
    }

    /// Append to current DOCTYPE name.
    fn appendToCurrentDoctypeName(self: *Tokenizer, char: u8) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendToName(char),
                else => {},
            }
        }
    }

    /// Append a Unicode codepoint to current DOCTYPE name (UTF-8 encoded).
    fn appendCodepointToCurrentDoctypeName(self: *Tokenizer, codepoint: u21) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendCodepointToName(codepoint),
                else => {},
            }
        }
    }

    /// Set force-quirks on current DOCTYPE.
    fn setDoctypeForceQuirks(self: *Tokenizer) void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => self.doctype.force_quirks = true,
                else => {},
            }
        }
    }

    /// Start DOCTYPE public identifier.
    fn startDoctypePublicIdentifier(self: *Tokenizer) void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => self.doctype.startPublicIdentifier(),
                else => {},
            }
        }
    }

    /// Append to DOCTYPE public identifier.
    fn appendToCurrentDoctypePublicIdentifier(self: *Tokenizer, char: u8) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendToPublicIdentifier(char),
                else => {},
            }
        }
    }

    /// Append a Unicode codepoint to DOCTYPE public identifier (UTF-8 encoded).
    fn appendCodepointToCurrentDoctypePublicIdentifier(self: *Tokenizer, codepoint: u21) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendCodepointToPublicIdentifier(codepoint),
                else => {},
            }
        }
    }

    /// Start DOCTYPE system identifier.
    fn startDoctypeSystemIdentifier(self: *Tokenizer) void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => self.doctype.startSystemIdentifier(),
                else => {},
            }
        }
    }

    /// Append to DOCTYPE system identifier.
    fn appendToCurrentDoctypeSystemIdentifier(self: *Tokenizer, char: u8) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendToSystemIdentifier(char),
                else => {},
            }
        }
    }

    /// Append a Unicode codepoint to DOCTYPE system identifier (UTF-8 encoded).
    fn appendCodepointToCurrentDoctypeSystemIdentifier(self: *Tokenizer, codepoint: u21) !void {
        if (self.current_token) |*token| {
            switch (token.*) {
                .doctype => try self.doctype.appendCodepointToSystemIdentifier(codepoint),
                else => {},
            }
        }
    }

    /// Emit current DOCTYPE token.
    fn emitCurrentDoctype(self: *Tokenizer) !Token {
        if (self.current_token) |token| {
            self.current_token = null;
            return token;
        }
        // Return empty doctype if none
        return Token{ .doctype = self.newDoctype() };
    }
};

/// Where the tag fast path is in the input, with the line and column the characters it took
/// one at a time would leave.
const FastCursor = struct {
    at: usize,
    line: u32,
    column: u32,

    /// One character that is no LF.
    fn step(self: *FastCursor) void {
        self.at += 1;
        self.column += 1;
    }

    fn skipWhitespace(self: *FastCursor, data: []const u8) void {
        while (self.at < data.len) : (self.at += 1) switch (data[self.at]) {
            '\t', 0x0C, ' ' => self.column += 1,
            '\n' => {
                self.line += 1;
                self.column = 1;
            },
            else => return,
        };
    }

    /// The plain name bytes from here (`isPlainNameByte`), taken.
    fn takeName(self: *FastCursor, data: []const u8, comptime kind: NameKind) []const u8 {
        const start = self.at;
        while (self.at < data.len and isPlainNameByte(data[self.at], kind)) self.at += 1;
        self.column += @intCast(self.at - start);
        return data[start..self.at];
    }

    fn take(self: *FastCursor, scan: RunScan) void {
        self.at = scan.end;
        if (scan.lines == 0) {
            self.column += scan.tail;
        } else {
            self.line += scan.lines;
            self.column = 1 + scan.tail;
        }
    }
};

/// What a byte is to the whole-tag path, one load each (Tokenizer.tagWhole): whether it ends
/// a tag name, an attribute name or an unquoted value - it is one the state switches on or
/// reports, or the input stream treats apart (`isPlainNameByte`) - and whether a name state
/// lowers it.
const TagByte = struct {
    const ends_name: u8 = 1;
    const ends_attribute_name: u8 = 2;
    const ends_unquoted_value: u8 = 4;
    const upper: u8 = 8;
};

const tag_bytes: [256]u8 = blk: {
    @setEvalBranchQuota(10_000);
    var table: [256]u8 = @splat(0);
    for (&table, 0..) |*classes, byte| {
        if (!isPlainNameByte(byte, .tag_name)) classes.* |= TagByte.ends_name;
        if (!isPlainNameByte(byte, .attribute_name)) classes.* |= TagByte.ends_attribute_name;
        if (!isPlainNameByte(byte, .unquoted_value)) classes.* |= TagByte.ends_unquoted_value;
        if (std.ascii.isUpper(byte)) classes.* |= TagByte.upper;
    }
    break :blk table;
};

/// The whole-tag path's attribute limit: past it a token's duplicate check hashes names
/// (TagToken.hash_set_from).
const max_whole_attributes = 16;

fn lowerInPlace(name: []u8) void {
    for (name) |*byte| byte.* = std.ascii.toLower(byte.*);
}

const NameKind = enum { tag_name, attribute_name, unquoted_value };

/// A byte the tag name, attribute name or unquoted attribute value state appends with no
/// parse error and the input stream passes on as it is: printable ASCII but the characters
/// the state switches on or reports. An upper-case letter is one (the name states lower it).
fn isPlainNameByte(byte: u8, comptime kind: NameKind) bool {
    if (byte <= 0x20 or byte >= 0x7F) return false;
    return switch (kind) {
        .tag_name => byte != '/' and byte != '>',
        .attribute_name => switch (byte) {
            '/', '>', '=', '"', '\'', '<' => false,
            else => true,
        },
        .unquoted_value => switch (byte) {
            '>', '&', '"', '\'', '<', '=', '`' => false,
            else => true,
        },
    };
}

/// The element-name id of a tag token's (lower-case) name (lane parse2, B5): a name of at
/// most eight bytes is one little-endian word, looked up with one multiply in a table of the
/// short lower-case names - Gecko keys its element names by a hash of the length and a few
/// bytes (nsHtml5ElementName::bufToHash), Blink by the name's characters
/// (LookupHtmlTag); a longer name takes the names' perfect hash. In Debug builds every
/// answer is checked against the perfect hash's.
pub fn tokenTagId(name: []const u8) tag_name_intern.TagId {
    const id = shortTagId(name) orelse tag_name_intern.tagId(name);
    if (builtin.mode == .debug) invariant.assert(id == tag_name_intern.tagId(name), @src());
    return id;
}

const ShortTags = struct {
    const size = 1024;
    keys: [size]u64,
    ids: [size]tag_name_intern.TagId,

    fn slot(key: u64) usize {
        return @intCast((key *% 0x9E37_79B9_7F4A_7C15) >> (64 - 10));
    }

    fn pack(name: []const u8) u64 {
        var buffer: [8]u8 = @splat(0);
        @memcpy(buffer[0..name.len], name);
        return std.mem.readInt(u64, &buffer, .little);
    }
};

const short_tags: ShortTags = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: ShortTags = .{ .keys = @splat(0), .ids = @splat(tag_name_intern.unknown_tag) };
    for (tag_name_intern.tree_tag_names, 0..) |name, id| {
        if (name.len == 0 or name.len > 8) continue;
        // A token's name is lower case: a name with an upper-case letter (an SVG name the
        // tree builder adjusts to) is never one, exactly.
        var lower_case = true;
        for (name) |c| {
            if (c >= 'A' and c <= 'Z') lower_case = false;
        }
        if (!lower_case) continue;
        const key = ShortTags.pack(name);
        var at = ShortTags.slot(key);
        while (table.keys[at] != 0) at = (at + 1) & (ShortTags.size - 1);
        table.keys[at] = key;
        table.ids[at] = id;
    }
    break :blk table;
};

/// The id of a name of one to eight bytes (null for any other length): the table's word
/// for it, or unknown_tag when no short name is that word.
fn shortTagId(name: []const u8) ?tag_name_intern.TagId {
    if (name.len == 0 or name.len > 8) return null;
    const key = ShortTags.pack(name);
    var at = ShortTags.slot(key);
    while (true) : (at = (at + 1) & (ShortTags.size - 1)) {
        const stored = short_tags.keys[at];
        if (stored == key) return short_tags.ids[at];
        if (stored == 0) return tag_name_intern.unknown_tag;
    }
}

fn appendLowered(into: *tokens.SmallString, name: []const u8) !void {
    for (name) |byte| {
        if (byte >= 'A' and byte <= 'Z') break;
    } else return into.appendSlice(name);
    for (name) |byte| try into.append(std.ascii.toLower(byte));
}

/// `name` appended to the current attribute's name, ASCII upper case lowered (the attribute
/// name state).
fn appendLoweredAttributeName(tag: *TagToken, name: []const u8) !void {
    for (name) |byte| {
        if (byte >= 'A' and byte <= 'Z') break;
    } else return tag.appendSliceToAttributeName(name);
    for (name) |byte| try tag.appendToAttributeName(std.ascii.toLower(byte));
}

// =============================================================================
// Bulk runs (lane parse2, GitHub #651 B1, [rulings parse2-1, parse2-2])
// =============================================================================
//
// A state that takes plain characters one at a time - the data state's text, RCDATA,
// RAWTEXT, script data and PLAINTEXT, a quoted attribute value - takes a whole run of them
// at once: the bytes up to the first one the state switches on, or that the per-character
// path treats apart. Those are a NUL, a CR (newline normalization: CRLF is one LF), a
// control character or noncharacter the input stream reports as a parse error, and anything
// that is no valid UTF-8 (the per-character path makes it U+FFFD). An LF stays in the run;
// the run counts it into the input's line and column, as consuming it one character at a
// time would.
//
// The scan is SIMD, 16 bytes a step (@Vector; SSE2 on x86-64 baseline, NEON on aarch64):
// each byte classified by a few compares into one mask, the first stop found by counting
// trailing zeros - the technique of Lemire, "Scanning HTML at Tens of Gigabytes per Second
// on ARM Processors" (Software: Practice and Experience 55(7), 2025), which Gecko's
// tokenizer ships for its data and attribute-value states (parser/htmlaccel, nsHtml5
// Tokenizer accelerateAdvancementData), html5ever for its data state, and Blink's and
// WebKit's innerHTML fast paths for text (ScanTextVectorized; findSpecialCharacter). A
// multi-byte UTF-8 character stops the vector step and is taken whole when it is a valid,
// unreported character (`goodSequence`). A Debug build checks every scan against the
// scalar one.

/// The characters, besides the ones every run stops at, that end a run.
const RunStops = struct {
    /// "<": a tag in the data state and RCDATA, an end tag in RAWTEXT and script data.
    less_than: bool = false,
    /// "&": a character reference in the data state, RCDATA and attribute values.
    ampersand: bool = false,
    /// The quote that ends a quoted attribute value.
    quote: ?u8 = null,
};

/// What a run's scan took: up to `end` (the first byte not taken), with `lines` LFs among
/// them and `tail` code points after the last one (all of them, when there is none).
const RunScan = struct {
    end: usize,
    lines: u32 = 0,
    tail: u32 = 0,
};

const Block = @Vector(16, u8);

inline fn blockEquals(block: Block, byte: u8) u16 {
    return @bitCast(block == @as(Block, @splat(byte)));
}

/// The bytes of `block` a run stops at, as a mask: every control character but TAB, LF and
/// FF (NUL and CR among them), DEL and every non-ASCII byte, and `stops`'s own.
inline fn stopMask(block: Block, comptime stops: RunStops) u16 {
    const below_space: u16 = @bitCast(block < @as(Block, @splat(0x20)));
    const kept_controls = blockEquals(block, '\t') | blockEquals(block, '\n') | blockEquals(block, 0x0C);
    const high: u16 = @bitCast(block >= @as(Block, @splat(0x7F)));
    var mask = (below_space & ~kept_controls) | high;
    if (stops.less_than) mask |= blockEquals(block, '<');
    if (stops.ampersand) mask |= blockEquals(block, '&');
    if (stops.quote) |quote| mask |= blockEquals(block, quote);
    return mask;
}

inline fn stopsRun(byte: u8, comptime stops: RunStops) bool {
    if (byte < 0x20) return !(byte == '\t' or byte == '\n' or byte == 0x0C);
    if (byte >= 0x7F) return true;
    if (stops.less_than and byte == '<') return true;
    if (stops.ampersand and byte == '&') return true;
    if (stops.quote) |quote| if (byte == quote) return true;
    return false;
}

/// The length of the UTF-8 character at `data[at]` (a byte 0x80 or above) when the input
/// stream would decode it as it is and report nothing about it: a valid sequence (no
/// overlong form, nothing past U+10FFFF), neither a surrogate nor a noncharacter nor a C1
/// control (InputStream.decodeUtf8, checkInputStreamErrors); else 0.
fn goodSequence(data: []const u8, at: usize) usize {
    const first = data[at];
    const len: usize = if (first & 0xE0 == 0xC0) 2 else if (first & 0xF0 == 0xE0) 3 else if (first & 0xF8 == 0xF0) 4 else return 0;
    if (at + len > data.len) return 0;
    var cp: u21 = switch (len) {
        2 => first & 0x1F,
        3 => first & 0x0F,
        else => first & 0x07,
    };
    for (data[at + 1 .. at + len]) |byte| {
        if (byte & 0xC0 != 0x80) return 0;
        cp = (cp << 6) | (byte & 0x3F);
    }
    const min: u21 = switch (len) {
        2 => 0x80,
        3 => 0x800,
        else => 0x10000,
    };
    if (cp < min or cp > 0x10FFFF) return 0;
    if (cp <= 0x9F) return 0; // C1 controls
    if (cp >= 0xD800 and cp <= 0xDFFF) return 0;
    if ((cp >= 0xFDD0 and cp <= 0xFDEF) or (cp & 0xFFFE) == 0xFFFE) return 0;
    return len;
}

/// The run from `data[start]` (see RunScan), by 16-byte vector steps.
pub fn scanRun(data: []const u8, start: usize, comptime stops: RunStops) RunScan {
    const scan = scanRunVector(data, start, stops);
    if (builtin.mode == .debug) {
        const scalar = scanRunScalar(data, start, stops);
        invariant.assert(scan.end == scalar.end and scan.lines == scalar.lines and scan.tail == scalar.tail, @src());
    }
    return scan;
}

fn scanRunVector(data: []const u8, start: usize, comptime stops: RunStops) RunScan {
    var scan: RunScan = .{ .end = start };
    var at = start;
    while (true) {
        var stopped = false;
        while (at + 16 <= data.len) {
            const block: Block = data[at..][0..16].*;
            const stop = stopMask(block, stops);
            const take: u32 = if (stop == 0) 16 else @ctz(stop);
            const taken: u16 = if (take == 16) 0xFFFF else @intCast((@as(u32, 1) << @intCast(take)) - 1);
            const newlines = blockEquals(block, '\n') & taken;
            if (newlines != 0) {
                scan.lines += @popCount(newlines);
                // The last LF's index, from the top.
                const last: u32 = 15 - @as(u32, @clz(newlines));
                scan.tail = take - last - 1;
            } else {
                scan.tail += take;
            }
            at += take;
            if (stop != 0) {
                stopped = true;
                break;
            }
        }
        if (!stopped) {
            while (at < data.len and !stopsRun(data[at], stops)) : (at += 1) {
                if (data[at] == '\n') {
                    scan.lines += 1;
                    scan.tail = 0;
                } else {
                    scan.tail += 1;
                }
            }
        }
        if (at < data.len and data[at] >= 0x80) {
            const len = goodSequence(data, at);
            if (len != 0) {
                at += len;
                scan.tail += 1;
                continue;
            }
        }
        break;
    }
    scan.end = at;
    return scan;
}

/// The same run, a byte at a time: the Debug build's check of the vector scan (every test
/// that tokenizes runs it; tests/html/parse2_tokenizer_bulk_test.zig puts each stop at
/// every offset of a block).
fn scanRunScalar(data: []const u8, start: usize, comptime stops: RunStops) RunScan {
    var scan: RunScan = .{ .end = start };
    var at = start;
    while (at < data.len) {
        const byte = data[at];
        if (stopsRun(byte, stops)) {
            if (byte < 0x80) break;
            const len = goodSequence(data, at);
            if (len == 0) break;
            at += len;
            scan.tail += 1;
            continue;
        }
        if (byte == '\n') {
            scan.lines += 1;
            scan.tail = 0;
        } else {
            scan.tail += 1;
        }
        at += 1;
    }
    scan.end = at;
    return scan;
}
